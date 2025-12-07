# K8s Sticky Worker Manager

A Kubernetes CronJob-based manager that automatically assigns and rebalances Kinesis Data Stream shards across worker pods in a StatefulSet, ensuring even distribution and minimal disruption.

## Overview

This manager implements the following functionality:
- Retrieves worker information from a Kubernetes StatefulSet
- Gets shard information from AWS Kinesis Data Streams
- Calculates optimal shard-to-worker assignments
- Maintains assignment state in DynamoDB
- Only triggers rebalancing when necessary to minimize disruptions
- Monitors worker capacity (max_lease_per_worker) and alerts when resources are insufficient

## Features

### Phase 1 Implementation

1. **K8s CronJob with Configurable Interval**
   - Runs on a configurable schedule via Kubernetes CronJob
   - Configuration managed through ConfigMap

2. **StatefulSet and Shard Discovery**
   - Retrieves worker count from StatefulSet
   - Gets active shard information from Kinesis Data Stream
   - All parameters configurable via ConfigMap

3. **Intelligent Shard Assignment**
   - Distributes shards evenly across workers
   - Respects `maxLeasesPerWorker` configuration
   - Raises alerts when capacity is insufficient

4. **DynamoDB State Management**
   - Maintains assignment state in a separate DynamoDB table
   - Only rebalances when distribution is uneven
   - Minimizes disruption to existing assignments

5. **Go Implementation**
   - Written in Go for performance and Kubernetes compatibility
   - Uses official AWS and Kubernetes client libraries

## Architecture

```
┌─────────────────┐
│  K8s CronJob    │
│   (Scheduler)   │
└────────┬────────┘
         │
         ▼
┌─────────────────┐     ┌──────────────────┐
│   Manager       │────▶│  Kubernetes API  │
│                 │     │  (StatefulSet)   │
└────────┬────────┘     └──────────────────┘
         │
         ├──────────────▶┌──────────────────┐
         │               │  Kinesis API     │
         │               │  (Shards)        │
         │               └──────────────────┘
         │
         └──────────────▶┌──────────────────┐
                         │  DynamoDB        │
                         │  (State)         │
                         └──────────────────┘
```

## Configuration

### ConfigMap (`k8s/configmap.yaml`)

```yaml
kubernetes:
  namespace: default
  statefulSetName: kinesis-consumer

kinesis:
  streamName: my-kinesis-stream
  region: us-east-1

dynamodb:
  checkpointTableName: KinesisCheckpoint
  assignmentTableName: KinesisStickyAssignments
  region: us-east-1

manager:
  maxLeasesPerWorker: 10
  rebalanceThreshold: 0.2  # 20% imbalance triggers rebalance
  dryRun: false
```

### CronJob Schedule

Edit `k8s/cronjob.yaml` to change the schedule:

```yaml
spec:
  schedule: "*/5 * * * *"  # Every 5 minutes
```

## Deployment

### Prerequisites

- Kubernetes cluster with RBAC enabled
- AWS credentials (via IAM role or secrets)
- DynamoDB tables created
- Kinesis Data Stream configured

### Quick Start

1. **Build the Docker image**:
   ```bash
   make docker-build IMAGE_TAG=v1.0.0
   ```

2. **Push to registry** (optional):
   ```bash
   make docker-push REGISTRY=your-registry.example.com IMAGE_TAG=v1.0.0
   ```

3. **Update configuration**:
   Edit `k8s/configmap.yaml` with your settings

4. **Deploy to Kubernetes**:
   ```bash
   make deploy NAMESPACE=your-namespace
   ```

### AWS Credentials

**Option 1: IAM Role (Recommended for EKS)**
- Use IRSA (IAM Roles for Service Accounts)
- No secrets needed

**Option 2: AWS Secrets**
- Create secret: `kubectl create secret generic aws-credentials --from-literal=access-key-id=YOUR_KEY --from-literal=secret-access-key=YOUR_SECRET`
- Uncomment env vars in `k8s/cronjob.yaml`

## Usage

### Manual Trigger

Trigger a job manually:
```bash
make trigger-job NAMESPACE=your-namespace
```

### View Logs

```bash
make logs NAMESPACE=your-namespace
```

### Dry Run Mode

Enable dry run to see assignment plans without applying them:
```yaml
manager:
  dryRun: true
```

## Algorithm

### Shard Assignment

1. **Calculate Target Distribution**: `shardsPerWorker = totalShards / numWorkers`
2. **Preserve Existing Assignments**: Keep current assignments that don't violate balance
3. **Assign Unassigned Shards**: Distribute to workers with least load
4. **Check Imbalance**: Compare current vs desired distribution
5. **Apply if Needed**: Only rebalance if imbalance exceeds threshold

### Capacity Check

The manager ensures:
```
totalShards <= numWorkers × maxLeasesPerWorker
```

If violated, an error is logged and the job fails, alerting operators.

## Monitoring

### Alerts

The manager logs errors for:
- **Capacity Issues**: Insufficient workers for shards
- **API Failures**: Kubernetes, Kinesis, or DynamoDB errors
- **Configuration Issues**: Invalid settings

### Metrics

Check job status:
```bash
kubectl get cronjobs -n your-namespace
kubectl get jobs -n your-namespace
```

## Development

### Local Development

1. **Install dependencies**:
   ```bash
   go mod download
   ```

2. **Create local config**:
   ```yaml
   # config/local-config.yaml
   kubernetes:
     inCluster: false
     namespace: default
     statefulSetName: kinesis-consumer
   # ... other settings
   ```

3. **Run locally**:
   ```bash
   make run-local
   ```

### Testing

```bash
make test
```

### Linting

```bash
make lint
```

## Project Structure

```
k8-sticky-worker-manager/
├── main.go                 # Application entry point
├── pkg/
│   ├── config/            # Configuration management
│   ├── dynamodb/          # DynamoDB client
│   ├── kinesis/           # Kinesis client
│   ├── kubernetes/        # Kubernetes client
│   └── manager/           # Core assignment logic
├── k8s/                   # Kubernetes manifests
│   ├── configmap.yaml
│   ├── cronjob.yaml
│   ├── rbac.yaml
│   └── secret.yaml
├── Dockerfile
├── Makefile
└── go.mod
```

## Troubleshooting

### Job Fails with "no ready workers found"

- Check StatefulSet pods are running: `kubectl get pods -l app=your-statefulset`
- Verify ServiceAccount has proper RBAC permissions

### "insufficient capacity" error

- Increase StatefulSet replicas, OR
- Increase `maxLeasesPerWorker` in ConfigMap

### DynamoDB errors

- Verify AWS credentials
- Check DynamoDB table exists
- Ensure IAM permissions for DynamoDB operations

### No rebalancing happens

- Check `rebalanceThreshold` setting
- Enable dry run mode to see assignment plans
- Check logs for imbalance calculations

## License

See LICENSE file.

## Contributing

Contributions are welcome! Please submit PRs or issues.

