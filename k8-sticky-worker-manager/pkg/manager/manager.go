package manager

import (
	"context"
	"fmt"
	"math"
	"sort"
	"time"

	"github.com/nagaaravindb/k8-sticky-worker-manager/pkg/config"
	"github.com/nagaaravindb/k8-sticky-worker-manager/pkg/dynamodb"
	"github.com/nagaaravindb/k8-sticky-worker-manager/pkg/kinesis"
	"github.com/nagaaravindb/k8-sticky-worker-manager/pkg/kubernetes"
	log "github.com/sirupsen/logrus"
)

// Manager orchestrates shard assignment and rebalancing
type Manager struct {
	cfg       *config.Config
	k8sClient *kubernetes.Client
	kdsClient *kinesis.Client
	ddbClient *dynamodb.Client
}

// NewManager creates a new Manager instance
func NewManager(cfg *config.Config) (*Manager, error) {
	var k8sClient *kubernetes.Client
	var err error

	// Create Kubernetes client only if not in local mode
	if !cfg.LocalMode.Enabled {
		k8sClient, err = kubernetes.NewClient(cfg.Kubernetes.Namespace, cfg.Kubernetes.InCluster)
		if err != nil {
			return nil, fmt.Errorf("failed to create k8s client: %w", err)
		}
	} else {
		log.Info("Local mode enabled - skipping Kubernetes client creation")
	}

	// Create Kinesis client
	kdsClient, err := kinesis.NewClient(
		cfg.Kinesis.Region,
		cfg.AWS.Profile,
		cfg.AWS.AccessKeyID,
		cfg.AWS.SecretAccessKey,
		cfg.Kinesis.StreamName,
	)
	if err != nil {
		return nil, fmt.Errorf("failed to create kinesis client: %w", err)
	}

	// Create DynamoDB client
	ddbClient, err := dynamodb.NewClient(
		cfg.DynamoDB.Region,
		cfg.AWS.Profile,
		cfg.AWS.AccessKeyID,
		cfg.AWS.SecretAccessKey,
		cfg.DynamoDB.CheckpointTableName,
		cfg.DynamoDB.AssignmentTableName,
	)
	if err != nil {
		return nil, fmt.Errorf("failed to create dynamodb client: %w", err)
	}

	return &Manager{
		cfg:       cfg,
		k8sClient: k8sClient,
		kdsClient: kdsClient,
		ddbClient: ddbClient,
	}, nil
}

// Reconcile performs the main reconciliation logic
func (m *Manager) Reconcile(ctx context.Context) error {
	log.Info("Starting reconciliation")

	// Ensure assignment table exists
	if err := m.ddbClient.EnsureAssignmentTableExists(ctx); err != nil {
		return fmt.Errorf("failed to ensure assignment table exists: %w", err)
	}

	// 1. Get worker information (from K8s or local config)
	var workers []kubernetes.WorkerInfo
	if m.cfg.LocalMode.Enabled {
		// Use simulated workers from local config
		workers = make([]kubernetes.WorkerInfo, 0, len(m.cfg.LocalMode.WorkerNames))
		for _, workerName := range m.cfg.LocalMode.WorkerNames {
			workers = append(workers, kubernetes.WorkerInfo{
				Name:  workerName,
				Ready: true,
			})
		}
		log.WithField("simulated_workers", len(workers)).Info("Using simulated workers from config")
	} else {
		// Get from Kubernetes
		var err error
		workers, err = m.k8sClient.GetStatefulSetWorkers(ctx, m.cfg.Kubernetes.StatefulSetName)
		if err != nil {
			return fmt.Errorf("failed to get workers: %w", err)
		}
	}

	readyWorkers := filterReadyWorkers(workers)
	if len(readyWorkers) == 0 {
		return fmt.Errorf("no ready workers found")
	}

	log.WithField("ready_workers", len(readyWorkers)).Info("Found ready workers")

	// 2. Get active shards from Kinesis
	shards, err := m.kdsClient.GetActiveShards(ctx)
	if err != nil {
		return fmt.Errorf("failed to get shards: %w", err)
	}

	log.WithField("active_shards", len(shards)).Info("Found active shards")

	// 3. Check capacity constraints
	if err := m.checkCapacity(len(shards), len(readyWorkers)); err != nil {
		return err
	}

	// 4. Get current assignments
	currentAssignments, err := m.ddbClient.GetCurrentAssignments(ctx)
	if err != nil {
		return fmt.Errorf("failed to get current assignments: %w", err)
	}

	// 5. Get lease information from checkpoint table
	leaseInfo, err := m.ddbClient.GetLeaseInfo(ctx)
	if err != nil {
		log.WithError(err).Warn("Failed to get lease info, proceeding without it")
		leaseInfo = make(map[string]dynamodb.LeaseInfo)
	}

	// 6. Calculate desired assignments
	desiredAssignments := m.calculateAssignments(shards, readyWorkers, currentAssignments, leaseInfo)

	// 7. Check if rebalancing is needed
	needsRebalance := m.needsRebalance(currentAssignments, desiredAssignments, readyWorkers)

	if !needsRebalance {
		log.Info("No rebalancing needed, assignments are balanced")
		return nil
	}

	log.Info("Rebalancing is needed")

	// 8. Apply assignments
	if m.cfg.Manager.DryRun {
		log.Warn("DRY RUN MODE: Would apply the following assignments")
		m.logAssignmentPlan(desiredAssignments, readyWorkers)
		return nil
	}

	// Save assignments to assignment table
	if err := m.ddbClient.SaveAssignments(ctx, desiredAssignments); err != nil {
		return fmt.Errorf("failed to save assignments: %w", err)
	}

	// Update sticky assignments in checkpoint table
	for _, assignment := range desiredAssignments {
		if err := m.ddbClient.UpdateStickyAssignment(ctx, assignment.ShardID, assignment.WorkerID); err != nil {
			log.WithError(err).WithFields(log.Fields{
				"shard":  assignment.ShardID,
				"worker": assignment.WorkerID,
			}).Error("Failed to update sticky assignment")
		}
	}

	log.Info("Successfully applied assignments")
	m.logAssignmentPlan(desiredAssignments, readyWorkers)

	return nil
}

// checkCapacity checks if there are enough workers to handle all shards
func (m *Manager) checkCapacity(numShards, numWorkers int) error {
	maxCapacity := numWorkers * m.cfg.Manager.MaxLeasesPerWorker

	if numShards > maxCapacity {
		err := fmt.Errorf("insufficient capacity: %d shards require %d workers with max %d leases per worker, but only %d workers available",
			numShards,
			int(math.Ceil(float64(numShards)/float64(m.cfg.Manager.MaxLeasesPerWorker))),
			m.cfg.Manager.MaxLeasesPerWorker,
			numWorkers,
		)
		log.WithError(err).Error("CAPACITY ALERT")
		return err
	}

	utilizationPct := float64(numShards) / float64(maxCapacity) * 100
	log.WithFields(log.Fields{
		"shards":       numShards,
		"workers":      numWorkers,
		"max_capacity": maxCapacity,
		"utilization":  fmt.Sprintf("%.2f%%", utilizationPct),
	}).Info("Capacity check passed")

	return nil
}

// calculateAssignments determines the optimal shard-to-worker assignments
func (m *Manager) calculateAssignments(
	shards []kinesis.ShardInfo,
	workers []kubernetes.WorkerInfo,
	currentAssignments map[string]dynamodb.ShardAssignment,
	leaseInfo map[string]dynamodb.LeaseInfo,
) []dynamodb.ShardAssignment {

	numWorkers := len(workers)
	numShards := len(shards)

	// Calculate target distribution
	shardsPerWorker := numShards / numWorkers
	remainder := numShards % numWorkers

	// Create worker load map
	workerLoads := make(map[string]int)
	for _, worker := range workers {
		workerLoads[worker.Name] = 0
	}

	// Track which shards are already assigned to their current workers
	newAssignments := make([]dynamodb.ShardAssignment, 0, numShards)
	unassignedShards := make([]kinesis.ShardInfo, 0)

	// First pass: keep existing assignments if they don't violate balance
	for _, shard := range shards {
		if existing, exists := currentAssignments[shard.ShardID]; exists {
			// Check if the worker still exists and is ready
			workerExists := false
			for _, w := range workers {
				if w.Name == existing.WorkerID {
					workerExists = true
					break
				}
			}

			if workerExists {
				currentLoad := workerLoads[existing.WorkerID]
				targetLoad := shardsPerWorker
				if remainder > 0 {
					targetLoad++
				}

				// Keep assignment if it doesn't exceed target
				if currentLoad < targetLoad {
					workerLoads[existing.WorkerID]++
					newAssignments = append(newAssignments, dynamodb.ShardAssignment{
						ShardID:    shard.ShardID,
						WorkerID:   existing.WorkerID,
						AssignedAt: existing.AssignedAt,
					})
					continue
				}
			}
		}
		unassignedShards = append(unassignedShards, shard)
	}

	// Sort workers by current load (ascending) for even distribution
	type workerLoad struct {
		name string
		load int
	}
	sortedWorkers := make([]workerLoad, 0, len(workers))
	for _, worker := range workers {
		sortedWorkers = append(sortedWorkers, workerLoad{
			name: worker.Name,
			load: workerLoads[worker.Name],
		})
	}
	sort.Slice(sortedWorkers, func(i, j int) bool {
		return sortedWorkers[i].load < sortedWorkers[j].load
	})

	// Second pass: assign unassigned shards to workers with least load
	workerIdx := 0
	for _, shard := range unassignedShards {
		// Find worker with minimum load
		for workerLoads[sortedWorkers[workerIdx].name] >= shardsPerWorker+1 {
			workerIdx = (workerIdx + 1) % len(sortedWorkers)
		}

		workerName := sortedWorkers[workerIdx].name
		workerLoads[workerName]++

		assignedAt := time.Now()
		if existing, exists := currentAssignments[shard.ShardID]; exists {
			assignedAt = existing.AssignedAt
		}

		newAssignments = append(newAssignments, dynamodb.ShardAssignment{
			ShardID:    shard.ShardID,
			WorkerID:   workerName,
			AssignedAt: assignedAt,
		})

		// Update sorted workers
		for i := range sortedWorkers {
			if sortedWorkers[i].name == workerName {
				sortedWorkers[i].load++
				break
			}
		}
		sort.Slice(sortedWorkers, func(i, j int) bool {
			return sortedWorkers[i].load < sortedWorkers[j].load
		})
	}

	return newAssignments
}

// needsRebalance determines if rebalancing is necessary based on distribution
func (m *Manager) needsRebalance(
	current map[string]dynamodb.ShardAssignment,
	desired []dynamodb.ShardAssignment,
	workers []kubernetes.WorkerInfo,
) bool {
	// If no current assignments, rebalancing is needed
	if len(current) == 0 {
		return true
	}

	// Count current distribution
	currentDist := make(map[string]int)
	for _, worker := range workers {
		currentDist[worker.Name] = 0
	}
	for _, assignment := range current {
		currentDist[assignment.WorkerID]++
	}

	// Count desired distribution
	desiredDist := make(map[string]int)
	for _, worker := range workers {
		desiredDist[worker.Name] = 0
	}
	for _, assignment := range desired {
		desiredDist[assignment.WorkerID]++
	}

	// Calculate imbalance
	currentMax, currentMin := getMinMax(currentDist)
	desiredMax, desiredMin := getMinMax(desiredDist)

	currentImbalance := float64(currentMax-currentMin) / float64(len(workers))
	desiredImbalance := float64(desiredMax-desiredMin) / float64(len(workers))

	log.WithFields(log.Fields{
		"current_imbalance": currentImbalance,
		"desired_imbalance": desiredImbalance,
		"threshold":         m.cfg.Manager.RebalanceThreshold,
	}).Info("Checking rebalance necessity")

	// Rebalance if current imbalance exceeds threshold
	return currentImbalance > m.cfg.Manager.RebalanceThreshold
}

// getMinMax returns the minimum and maximum values from a map
func getMinMax(dist map[string]int) (int, int) {
	if len(dist) == 0 {
		return 0, 0
	}

	min := math.MaxInt32
	max := 0
	for _, count := range dist {
		if count < min {
			min = count
		}
		if count > max {
			max = count
		}
	}
	return max, min
}

// filterReadyWorkers filters out non-ready workers
func filterReadyWorkers(workers []kubernetes.WorkerInfo) []kubernetes.WorkerInfo {
	ready := make([]kubernetes.WorkerInfo, 0)
	for _, w := range workers {
		if w.Ready {
			ready = append(ready, w)
		}
	}
	return ready
}

// logAssignmentPlan logs the assignment plan for visibility
func (m *Manager) logAssignmentPlan(assignments []dynamodb.ShardAssignment, workers []kubernetes.WorkerInfo) {
	workerDist := make(map[string][]string)
	for _, worker := range workers {
		workerDist[worker.Name] = make([]string, 0)
	}

	for _, assignment := range assignments {
		workerDist[assignment.WorkerID] = append(workerDist[assignment.WorkerID], assignment.ShardID)
	}

	log.Info("=== Assignment Plan ===")
	for _, worker := range workers {
		shards := workerDist[worker.Name]
		log.WithFields(log.Fields{
			"worker":      worker.Name,
			"shard_count": len(shards),
			"shards":      shards,
		}).Info("Worker assignment")
	}
}

