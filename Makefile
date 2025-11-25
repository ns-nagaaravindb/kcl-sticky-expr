.PHONY: help build clean setup test producer consumer-1 consumer-2 consumer-3 monitor list-shards set-sticky verify all

# Default configuration
AWS_PROFILE ?= qa
AWS_REGION ?= us-west-2
STREAM_NAME ?= sticky-experiment-stream
APPLICATION_NAME ?= sticky-kcl-consumer
SHARD_COUNT ?= 10

# Colors for output
BLUE=\033[0;34m
GREEN=\033[0;32m
YELLOW=\033[1;33m
NC=\033[0m # No Color

help: ## Display this help message
	@echo "$(BLUE)Sticky Shard Assignment - Makefile$(NC)"
	@echo ""
	@echo "$(GREEN)Usage:$(NC)"
	@echo "  make <target>"
	@echo ""
	@echo "$(GREEN)Available targets:$(NC)"
	@awk 'BEGIN {FS = ":.*?## "} /^[a-zA-Z_-]+:.*?## / {printf "  $(YELLOW)%-20s$(NC) %s\n", $$1, $$2}' $(MAKEFILE_LIST)

build: ## Build producer and consumers
	@echo "$(BLUE)🔨 Building binaries...$(NC)"
	@cd producer && go build -o ../bin/producer producer.go
	@cd consumer && go build -o ../bin/consumer consumer.go
	@cp bin/consumer bin/consumer-1
	@cp bin/consumer bin/consumer-2
	@cp bin/consumer bin/consumer-3
	@echo "$(GREEN)✅ Build complete!$(NC)"

build-producer: ## Build only producer
	@echo "$(BLUE)🔨 Building producer...$(NC)"
	@cd producer && go build -o ../bin/producer producer.go
	@echo "$(GREEN)✅ Producer built!$(NC)"

build-consumer: ## Build only consumer
	@echo "$(BLUE)🔨 Building consumer...$(NC)"
	@cd consumer && go build -o ../bin/consumer consumer.go
	@cp bin/consumer bin/consumer-1
	@cp bin/consumer bin/consumer-2
	@cp bin/consumer bin/consumer-3
	@echo "$(GREEN)✅ Consumer built!$(NC)"

clean: ## Clean built binaries
	@echo "$(BLUE)🧹 Cleaning...$(NC)"
	@rm -f bin/producer bin/consumer bin/consumer-1 bin/consumer-2 bin/consumer-3
	@echo "$(GREEN)✅ Clean complete!$(NC)"

producer: build-producer ## Run producer
	@echo "$(BLUE)🚀 Starting producer...$(NC)"
	@export CONFIG_FILE=config/config-producer.yaml && ./bin/producer

consumer-1: build-consumer ## Run consumer-1
	@echo "$(BLUE)🚀 Starting consumer-1...$(NC)"
	@export CONFIG_FILE=config/config-consumer-1.yaml && ./bin/consumer-1

consumer-2: build-consumer ## Run consumer-2
	@echo "$(BLUE)🚀 Starting consumer-2...$(NC)"
	@export CONFIG_FILE=config/config-consumer-2.yaml && ./bin/consumer-2

consumer-3: build-consumer ## Run consumer-3
	@echo "$(BLUE)🚀 Starting consumer-3...$(NC)"
	@export CONFIG_FILE=config/config-consumer-3.yaml && ./bin/consumer-3

monitor: ## Monitor sticky shard assignments (refreshes every 5 seconds)
	@echo "$(BLUE)📊 Monitoring sticky shards...$(NC)"
	@./scripts/monitor-sticky.sh

list-shards: ## List all shards and their sticky status
	@echo "$(BLUE)📋 Listing shards...$(NC)"
	@./scripts/list-sticky-shards.sh

# Sticky shard manipulation targets
set-sticky-10: ## Set shard to sticky=10 (pin). Usage: make set-sticky-10 <shard_id>
	@SHARD_ID="$(filter-out $@,$(MAKECMDGOALS))"; \
	if [ -z "$$SHARD_ID" ]; then \
		echo "$(YELLOW)⚠️  Usage: make set-sticky-10 <shard_id>$(NC)"; \
		exit 1; \
	fi; \
	echo "$(BLUE)🔒 Setting shard $$SHARD_ID to sticky=10 (pinned)...$(NC)"; \
	./scripts/set-sticky.sh $$SHARD_ID 10

set-sticky-20: ## Set shard to sticky=20 (release). Usage: make set-sticky-20 <shard_id>
	@SHARD_ID="$(filter-out $@,$(MAKECMDGOALS))"; \
	if [ -z "$$SHARD_ID" ]; then \
		echo "$(YELLOW)⚠️  Usage: make set-sticky-20 <shard_id>$(NC)"; \
		exit 1; \
	fi; \
	echo "$(BLUE)🔓 Setting shard $$SHARD_ID to sticky=20 (release)...$(NC)"; \
	./scripts/set-sticky.sh $$SHARD_ID 20

set-sticky-normal: ## Set shard to normal (sticky=0). Usage: make set-sticky-normal <shard_id>
	@SHARD_ID="$(filter-out $@,$(MAKECMDGOALS))"; \
	if [ -z "$$SHARD_ID" ]; then \
		echo "$(YELLOW)⚠️  Usage: make set-sticky-normal <shard_id>$(NC)"; \
		exit 1; \
	fi; \
	echo "$(BLUE)🔄 Setting shard $$SHARD_ID to sticky=0 (normal)...$(NC)"; \
	./scripts/set-sticky.sh $$SHARD_ID 0

# Catch-all target to prevent make from complaining about unknown targets (shard IDs)
%:
	@:

# Stream management
create-stream: ## Create Kinesis stream
	@echo "$(BLUE)📡 Creating Kinesis stream: $(STREAM_NAME)$(NC)"
	@aws kinesis create-stream \
		--stream-name $(STREAM_NAME) \
		--shard-count $(SHARD_COUNT) \
		--region $(AWS_REGION) \
		--profile $(AWS_PROFILE)
	@echo "$(GREEN)✅ Stream creation initiated. Waiting for ACTIVE status...$(NC)"
	@aws kinesis wait stream-exists \
		--stream-name $(STREAM_NAME) \
		--region $(AWS_REGION) \
		--profile $(AWS_PROFILE)
	@echo "$(GREEN)✅ Stream is ACTIVE!$(NC)"

describe-stream: ## Describe Kinesis stream
	@aws kinesis describe-stream \
		--stream-name $(STREAM_NAME) \
		--region $(AWS_REGION) \
		--profile $(AWS_PROFILE)

delete-stream: ## Delete Kinesis stream
	@echo "$(YELLOW)⚠️  Deleting stream: $(STREAM_NAME)$(NC)"
	@aws kinesis delete-stream \
		--stream-name $(STREAM_NAME) \
		--region $(AWS_REGION) \
		--profile $(AWS_PROFILE)
	@echo "$(GREEN)✅ Stream deletion initiated$(NC)"

# DynamoDB lease table management
describe-table: ## Describe DynamoDB lease table
	@aws dynamodb describe-table \
		--table-name $(APPLICATION_NAME) \
		--region $(AWS_REGION) \
		--profile $(AWS_PROFILE)

delete-table: ## Delete DynamoDB lease table
	@echo "$(YELLOW)⚠️  Deleting table: $(APPLICATION_NAME)$(NC)"
	@aws dynamodb delete-table \
		--table-name $(APPLICATION_NAME) \
		--region $(AWS_REGION) \
		--profile $(AWS_PROFILE)
	@echo "$(GREEN)✅ Table deletion initiated$(NC)"

export-leases: ## Export lease data from DynamoDB
	@echo "$(BLUE)💾 Exporting lease data...$(NC)"
	@./scripts/export-lease-data-aws.sh

# Test scenarios
test-scenario-1: ## Test Scenario 1: Pin shard to prevent rebalancing
	@echo "$(BLUE)🧪 Test Scenario 1: Pin shard to prevent rebalancing$(NC)"
	@echo ""
	@echo "1. Starting all consumers..."
	@echo "   $(YELLOW)Run 'make consumer-1', 'make consumer-2', 'make consumer-3' in separate terminals$(NC)"
	@echo ""
	@echo "2. Wait 30 seconds for initial shard distribution..."
	@echo ""
	@echo "3. List shards:"
	@make list-shards
	@echo ""
	@echo "4. Pick a shard and pin it with:"
	@echo "   $(YELLOW)make set-sticky-10 SHARD_ID=<shard_id>$(NC)"
	@echo ""
	@echo "5. Monitor that it stays pinned:"
	@echo "   $(YELLOW)make monitor$(NC)"

test-scenario-2: ## Test Scenario 2: Graceful shard release
	@echo "$(BLUE)🧪 Test Scenario 2: Graceful shard release$(NC)"
	@echo ""
	@echo "1. Find an assigned shard:"
	@make list-shards
	@echo ""
	@echo "2. Set shard to release mode:"
	@echo "   $(YELLOW)make set-sticky-20 SHARD_ID=<shard_id>$(NC)"
	@echo ""
	@echo "3. Monitor the release:"
	@echo "   $(YELLOW)make monitor$(NC)"
	@echo ""
	@echo "4. Set back to normal:"
	@echo "   $(YELLOW)make set-sticky-normal SHARD_ID=<shard_id>$(NC)"

test-scenario-3: ## Test Scenario 3: Rebalancing with mixed sticky/normal shards
	@echo "$(BLUE)🧪 Test Scenario 3: Rebalancing with mixed sticky/normal shards$(NC)"
	@echo ""
	@echo "1. Start with 2 consumers"
	@echo "2. Pin half the shards to consumer-1"
	@echo "3. Start consumer-3"
	@echo "4. Observe that only non-sticky shards rebalance"
	@echo ""
	@echo "Use: $(YELLOW)make monitor$(NC) to watch the rebalancing"

# Quick start commands
quickstart: ## Quick start guide
	@echo "$(BLUE)🚀 Quick Start Guide$(NC)"
	@echo ""
	@echo "$(GREEN)1. Setup and build:$(NC)"
	@echo "   make all"
	@echo ""
	@echo "$(GREEN)2. Start producer (Terminal 1):$(NC)"
	@echo "   make producer"
	@echo ""
	@echo "$(GREEN)3. Start consumers (Terminals 2-4):$(NC)"
	@echo "   make consumer-1"
	@echo "   make consumer-2"
	@echo "   make consumer-3"
	@echo ""
	@echo "$(GREEN)4. Monitor shards (Terminal 5):$(NC)"
	@echo "   make monitor"
	@echo ""
	@echo "$(GREEN)5. Experiment with sticky shards:$(NC)"
	@echo "   make set-sticky-10 SHARD_ID=<shard_id>    # Pin shard"
	@echo "   make set-sticky-20 SHARD_ID=<shard_id>    # Release shard"
	@echo "   make set-sticky-normal SHARD_ID=<shard_id> # Back to normal"
	@echo ""

# Development helpers
fmt: ## Format Go code
	@echo "$(BLUE)📝 Formatting Go code...$(NC)"
	@cd producer && go fmt ./...
	@cd consumer && go fmt ./...
	@echo "$(GREEN)✅ Format complete!$(NC)"

tidy: ## Tidy Go modules
	@echo "$(BLUE)📦 Tidying Go modules...$(NC)"
	@cd producer && go mod tidy
	@cd consumer && go mod tidy
	@echo "$(GREEN)✅ Tidy complete!$(NC)"

deps: ## Download dependencies
	@echo "$(BLUE)📥 Downloading dependencies...$(NC)"
	@cd producer && go mod download
	@cd consumer && go mod download
	@echo "$(GREEN)✅ Dependencies downloaded!$(NC)"

