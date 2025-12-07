package kubernetes

import (
	"context"
	"fmt"

	log "github.com/sirupsen/logrus"
	corev1 "k8s.io/api/core/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/client-go/kubernetes"
	"k8s.io/client-go/rest"
	"k8s.io/client-go/tools/clientcmd"
)

// Client wraps Kubernetes client operations
type Client struct {
	clientset *kubernetes.Clientset
	namespace string
}

// WorkerInfo represents information about a worker pod
type WorkerInfo struct {
	Name  string
	Ready bool
}

// NewClient creates a new Kubernetes client
func NewClient(namespace string, inCluster bool) (*Client, error) {
	var config *rest.Config
	var err error

	if inCluster {
		config, err = rest.InClusterConfig()
	} else {
		kubeconfig := clientcmd.NewDefaultClientConfigLoadingRules().GetDefaultFilename()
		config, err = clientcmd.BuildConfigFromFlags("", kubeconfig)
	}

	if err != nil {
		return nil, fmt.Errorf("failed to create k8s config: %w", err)
	}

	clientset, err := kubernetes.NewForConfig(config)
	if err != nil {
		return nil, fmt.Errorf("failed to create k8s clientset: %w", err)
	}

	return &Client{
		clientset: clientset,
		namespace: namespace,
	}, nil
}

// GetStatefulSetWorkers retrieves information about workers in a StatefulSet
func (c *Client) GetStatefulSetWorkers(ctx context.Context, statefulSetName string) ([]WorkerInfo, error) {
	sts, err := c.clientset.AppsV1().StatefulSets(c.namespace).Get(ctx, statefulSetName, metav1.GetOptions{})
	if err != nil {
		return nil, fmt.Errorf("failed to get statefulset: %w", err)
	}

	if sts.Spec.Replicas == nil {
		return nil, fmt.Errorf("statefulset has no replicas defined")
	}

	replicas := int(*sts.Spec.Replicas)
	workers := make([]WorkerInfo, 0, replicas)

	// Get pod status
	pods, err := c.clientset.CoreV1().Pods(c.namespace).List(ctx, metav1.ListOptions{
		LabelSelector: metav1.FormatLabelSelector(sts.Spec.Selector),
	})
	if err != nil {
		return nil, fmt.Errorf("failed to list pods: %w", err)
	}

	podStatus := make(map[string]bool)
	for _, pod := range pods.Items {
		ready := isPodReady(&pod)
		podStatus[pod.Name] = ready
	}

	// Generate worker names based on StatefulSet naming convention
	for i := 0; i < replicas; i++ {
		workerName := fmt.Sprintf("%s-%d", statefulSetName, i)
		ready := podStatus[workerName]
		workers = append(workers, WorkerInfo{
			Name:  workerName,
			Ready: ready,
		})
	}

	log.WithFields(log.Fields{
		"statefulset": statefulSetName,
		"workers":     len(workers),
		"ready":       countReadyWorkers(workers),
	}).Info("Retrieved StatefulSet workers")

	return workers, nil
}

// isPodReady checks if a pod is ready
func isPodReady(pod *corev1.Pod) bool {
	for _, condition := range pod.Status.Conditions {
		if condition.Type == corev1.PodReady && condition.Status == corev1.ConditionTrue {
			return true
		}
	}
	return false
}

// countReadyWorkers counts the number of ready workers
func countReadyWorkers(workers []WorkerInfo) int {
	count := 0
	for _, w := range workers {
		if w.Ready {
			count++
		}
	}
	return count
}

