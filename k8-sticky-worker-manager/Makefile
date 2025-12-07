.PHONY: help build docker-build docker-push deploy clean test lint

# Variables
IMAGE_NAME ?= sticky-worker-manager
IMAGE_TAG ?= latest
REGISTRY ?= your-registry.example.com
NAMESPACE ?= default

help: ## Display this help message
	@echo "Available targets:"
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) | sort | awk 'BEGIN {FS = ":.*?## "}; {printf "  %-20s %s\n", $$1, $$2}'

build: ## Build the Go binary
	@echo "Building Go binary..."
	go build -o bin/sticky-worker-manager .

test: ## Run tests
	@echo "Running tests..."
	go test -v -race -coverprofile=coverage.out ./...

lint: ## Run linter
	@echo "Running linter..."
	go vet ./...
	go fmt ./...

docker-build: ## Build Docker image
	@echo "Building Docker image..."
	docker build -t $(IMAGE_NAME):$(IMAGE_TAG) .

docker-push: docker-build ## Push Docker image to registry
	@echo "Pushing Docker image to registry..."
	docker tag $(IMAGE_NAME):$(IMAGE_TAG) $(REGISTRY)/$(IMAGE_NAME):$(IMAGE_TAG)
	docker push $(REGISTRY)/$(IMAGE_NAME):$(IMAGE_TAG)

deploy: ## Deploy to Kubernetes
	@echo "Deploying to Kubernetes namespace: $(NAMESPACE)..."
	kubectl apply -f k8s/rbac.yaml -n $(NAMESPACE)
	kubectl apply -f k8s/configmap.yaml -n $(NAMESPACE)
	kubectl apply -f k8s/cronjob.yaml -n $(NAMESPACE)

deploy-with-secrets: ## Deploy with secrets
	@echo "Deploying with secrets to Kubernetes namespace: $(NAMESPACE)..."
	kubectl apply -f k8s/rbac.yaml -n $(NAMESPACE)
	kubectl apply -f k8s/secret.yaml -n $(NAMESPACE)
	kubectl apply -f k8s/configmap.yaml -n $(NAMESPACE)
	kubectl apply -f k8s/cronjob.yaml -n $(NAMESPACE)

undeploy: ## Remove from Kubernetes
	@echo "Removing from Kubernetes namespace: $(NAMESPACE)..."
	kubectl delete -f k8s/cronjob.yaml -n $(NAMESPACE) --ignore-not-found
	kubectl delete -f k8s/configmap.yaml -n $(NAMESPACE) --ignore-not-found
	kubectl delete -f k8s/secret.yaml -n $(NAMESPACE) --ignore-not-found
	kubectl delete -f k8s/rbac.yaml -n $(NAMESPACE) --ignore-not-found

run-local: build ## Run locally with Kubernetes (requires kubeconfig)
	@echo "Running locally with Kubernetes..."
	./bin/sticky-worker-manager --config=config/local-config.yaml

run-local-mode: build ## Run in local mode without Kubernetes (Phase 2)
	@echo "Running in local mode without Kubernetes..."
	@echo "Using AWS profile and simulated workers from config..."
	./bin/sticky-worker-manager --config=config/local-config.yaml --local

run-local-mode-env: build ## Run in local mode with environment variables (similar to list-sticky-shards-qa.sh)
	@echo "Running in local mode with environment variables..."
	LOCAL_MODE=true \
	AWS_PROFILE=qa \
	AWS_REGION=us-west-2 \
	APPLICATION_NAME=qa01-mp-npe \
	./bin/sticky-worker-manager --config=config/local-config.yaml

trigger-job: ## Manually trigger the CronJob
	@echo "Triggering CronJob..."
	kubectl create job --from=cronjob/sticky-worker-manager manual-run-$(shell date +%s) -n $(NAMESPACE)

logs: ## View logs from the latest job
	@echo "Fetching logs from latest job..."
	@POD=$$(kubectl get pods -n $(NAMESPACE) -l app=sticky-worker-manager --sort-by=.metadata.creationTimestamp -o jsonpath='{.items[-1].metadata.name}' 2>/dev/null); \
	if [ -z "$$POD" ]; then \
		echo "No pods found"; \
	else \
		kubectl logs -n $(NAMESPACE) $$POD; \
	fi

clean: ## Clean build artifacts
	@echo "Cleaning..."
	rm -rf bin/
	rm -f coverage.out

.DEFAULT_GOAL := help


