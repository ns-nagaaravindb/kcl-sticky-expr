package config

import (
	"os"

	"gopkg.in/yaml.v3"
)

// Config represents the application configuration
type Config struct {
	Kubernetes KubernetesConfig `yaml:"kubernetes"`
	Kinesis    KinesisConfig    `yaml:"kinesis"`
	DynamoDB   DynamoDBConfig   `yaml:"dynamodb"`
	Manager    ManagerConfig    `yaml:"manager"`
	AWS        AWSConfig        `yaml:"aws"`
	LocalMode  LocalModeConfig  `yaml:"localMode"`
}

// KubernetesConfig holds Kubernetes-related configuration
type KubernetesConfig struct {
	Namespace       string `yaml:"namespace"`
	StatefulSetName string `yaml:"statefulSetName"`
	InCluster       bool   `yaml:"inCluster"`
}

// KinesisConfig holds Kinesis stream configuration
type KinesisConfig struct {
	StreamName string `yaml:"streamName"`
	Region     string `yaml:"region"`
}

// DynamoDBConfig holds DynamoDB configuration
type DynamoDBConfig struct {
	CheckpointTableName string `yaml:"checkpointTableName"`
	AssignmentTableName string `yaml:"assignmentTableName"`
	Region              string `yaml:"region"`
}

// ManagerConfig holds manager-specific configuration
type ManagerConfig struct {
	MaxLeasesPerWorker int     `yaml:"maxLeasesPerWorker"`
	RebalanceThreshold float64 `yaml:"rebalanceThreshold"` // percentage difference to trigger rebalance
	DryRun             bool    `yaml:"dryRun"`
}

// AWSConfig holds AWS credentials configuration
type AWSConfig struct {
	Region          string `yaml:"region"`
	Profile         string `yaml:"profile"`
	AccessKeyID     string `yaml:"accessKeyId"`
	SecretAccessKey string `yaml:"secretAccessKey"`
}

// LocalModeConfig holds configuration for running locally without Kubernetes
type LocalModeConfig struct {
	Enabled         bool     `yaml:"enabled"`
	WorkerNames     []string `yaml:"workerNames"`
	ApplicationName string   `yaml:"applicationName"`
}

// LoadConfig loads configuration from a YAML file
func LoadConfig(path string) (*Config, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}

	var cfg Config
	if err := yaml.Unmarshal(data, &cfg); err != nil {
		return nil, err
	}

	// Set defaults
	if cfg.Manager.RebalanceThreshold == 0 {
		cfg.Manager.RebalanceThreshold = 0.2 // 20% difference
	}
	if cfg.Manager.MaxLeasesPerWorker == 0 {
		cfg.Manager.MaxLeasesPerWorker = 10
	}
	if cfg.Kubernetes.InCluster {
		cfg.Kubernetes.InCluster = true
	}

	// Override from environment variables if present
	if region := os.Getenv("AWS_REGION"); region != "" {
		cfg.AWS.Region = region
	}
	if profile := os.Getenv("AWS_PROFILE"); profile != "" {
		cfg.AWS.Profile = profile
	}
	if accessKey := os.Getenv("AWS_ACCESS_KEY_ID"); accessKey != "" {
		cfg.AWS.AccessKeyID = accessKey
	}
	if secretKey := os.Getenv("AWS_SECRET_ACCESS_KEY"); secretKey != "" {
		cfg.AWS.SecretAccessKey = secretKey
	}
	if appName := os.Getenv("APPLICATION_NAME"); appName != "" {
		cfg.LocalMode.ApplicationName = appName
	}

	// Auto-detect local mode based on environment or explicit config
	if os.Getenv("LOCAL_MODE") == "true" {
		cfg.LocalMode.Enabled = true
	}

	return &cfg, nil
}

