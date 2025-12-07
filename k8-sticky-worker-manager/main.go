package main

import (
	"context"
	"flag"
	"os"
	"time"

	"github.com/nagaaravindb/k8-sticky-worker-manager/pkg/config"
	"github.com/nagaaravindb/k8-sticky-worker-manager/pkg/manager"
	log "github.com/sirupsen/logrus"
)

func main() {
	configPath := flag.String("config", "/etc/config/config.yaml", "Path to configuration file")
	localMode := flag.Bool("local", false, "Run in local mode without Kubernetes")
	flag.Parse()

	// Setup logging
	log.SetOutput(os.Stdout)
	log.SetLevel(log.InfoLevel)
	log.SetFormatter(&log.JSONFormatter{})

	log.Info("Starting K8s Sticky Worker Manager")

	// Load configuration
	cfg, err := config.LoadConfig(*configPath)
	if err != nil {
		log.WithError(err).Fatal("Failed to load configuration")
	}

	// Override local mode if flag is set
	if *localMode {
		cfg.LocalMode.Enabled = true
	}

	if cfg.LocalMode.Enabled {
		log.Info("Running in LOCAL MODE (without Kubernetes)")
		log.WithFields(log.Fields{
			"stream":           cfg.Kinesis.StreamName,
			"assignment_table": cfg.DynamoDB.AssignmentTableName,
			"checkpoint_table": cfg.DynamoDB.CheckpointTableName,
			"workers":          cfg.LocalMode.WorkerNames,
			"aws_profile":      cfg.AWS.Profile,
			"application_name": cfg.LocalMode.ApplicationName,
		}).Info("Configuration loaded")
	} else {
		log.WithFields(log.Fields{
			"namespace":        cfg.Kubernetes.Namespace,
			"statefulset":      cfg.Kubernetes.StatefulSetName,
			"stream":           cfg.Kinesis.StreamName,
			"assignment_table": cfg.DynamoDB.AssignmentTableName,
		}).Info("Configuration loaded")
	}

	// Create manager
	mgr, err := manager.NewManager(cfg)
	if err != nil {
		log.WithError(err).Fatal("Failed to create manager")
	}

	// Run reconciliation
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Minute)
	defer cancel()

	if err := mgr.Reconcile(ctx); err != nil {
		log.WithError(err).Fatal("Reconciliation failed")
	}

	log.Info("Reconciliation completed successfully")
}

