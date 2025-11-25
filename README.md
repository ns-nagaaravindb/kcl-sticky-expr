# Sticky Shard Assignment for AWS Kinesis

A proof-of-concept implementation demonstrating sticky shard assignment in AWS Kinesis, allowing you to pin specific shards to workers and control shard distribution dynamically.

## Table of Contents

- [Overview](#overview)
- [Quick Start](#quick-start)
- [Prerequisites](#prerequisites)
- [Installation](#installation)
- [Usage](#usage)
- [Sticky Shard Feature](#sticky-shard-feature)
- [Test Scenarios](#test-scenarios)
- [Makefile Commands](#makefile-commands)
- [Configuration](#configuration)
- [Troubleshooting](#troubleshooting)

---

## Overview

The Sticky Shard Assignment feature allows you to pin specific shards to their assigned workers, preventing automatic rebalancing or stealing of those shards. This is controlled via an optional `Sticky` column in the DynamoDB lease table.

### Key Features

- **Shard Pinning**: Pin shards to specific workers (sticky=10)
- **Graceful Release**: Signal workers to gracefully release shards (sticky=20)
- **Normal Rebalancing**: Allow standard KCL rebalancing (sticky=0 or -1)
- **External Control**: Manage sticky values via scripts or AWS CLI
- **No Code Changes**: Workers only read the sticky column, never write it

### Sticky Column Values

| Value | Behavior | Description |
|-------|----------|-------------|
| -1 or < 0 | Normal | Shard can be reassigned via normal rebalancing |
| 0 | Normal | Explicitly use normal rebalancing behavior |
| 10 | Sticky | Shard is pinned to its assigned worker |
| 20 | Release | Worker must gracefully release shard and clear assignment |
| Missing/blank | Normal | Defaults to -1, normal rebalancing applies |

---

## Quick Start

### 1. Setup and Build

```bash
# Clone or navigate to the project
cd sticky_expr

# Setup environment and build binaries
make all
```

### 2. Start the Services

**Terminal 1 - Producer:**
```bash
make producer
```

**Terminal 2 - Consumer 1:**
```bash
make consumer-1
```

**Terminal 3 - Consumer 2:**
```bash
make consumer-2
```

**Terminal 4 - Consumer 3:**
```bash
make consumer-3
```

**Terminal 5 - Monitor:**
```bash
make monitor
```

### 3. Experiment with Sticky Shards

```bash
# List all shards
make list-shards

# Pin a shard to its current worker
make set-sticky-10 SHARD_ID=shardId-000000000000

# Signal worker to release a shard
make set-sticky-20 SHARD_ID=shardId-000000000001

# Set back to normal (allow rebalancing)
make set-sticky-normal SHARD_ID=shardId-000000000002
```

---

## Prerequisites

### Required Tools

- **AWS CLI** (configured with credentials)
- **jq** (for JSON parsing)
- **Go 1.19+** (for building binaries)

Install on macOS:
```bash
brew install awscli jq go
```

### AWS Configuration

1. **AWS Credentials**: Configure via `~/.aws/credentials` or environment variables
2. **AWS Profile**: Default is `qa`, or set `AWS_PROFILE` environment variable
3. **AWS Region**: Default is `us-west-2`, or set `AWS_REGION` environment variable

### AWS Resources

- **Kinesis Stream**: Will be created automatically or use existing
  - Default name: `sticky-experiment-stream`
  - Recommended: 10 shards
- **DynamoDB Table**: Created automatically by KCL
  - Table name matches application name: `sticky-kcl-consumer`

---

## Installation

### Option 1: Using Makefile (Recommended)

```bash
# Complete setup (verifies prerequisites, creates stream, builds binaries)
make all

# Or step by step:
make setup    # Verify prerequisites and create stream
make build    # Build producer and consumers
make verify   # Verify everything is ready
```

### Option 2: Manual Setup

```bash
# 1. Create Kinesis stream
make create-stream

# 2. Build binaries
make build

# 3. Make scripts executable
chmod +x scripts/*.sh

# 4. Verify setup
make verify
```

---

## Usage

### Starting Services

**Producer:**
```bash
make producer
```

**Consumers:**
```bash
# Start each in a separate terminal
make consumer-1
make consumer-2
make consumer-3
```

### Monitoring

**Continuous Monitoring:**
```bash
make monitor  # Refreshes every 5 seconds
```

**One-time List:**
```bash
make list-shards
```

### Managing Sticky Shards

**Pin a Shard (sticky=10):**
```bash
make set-sticky-10 SHARD_ID=shardId-000000000000
```

**Release a Shard (sticky=20):**
```bash
make set-sticky-20 SHARD_ID=shardId-000000000001
```

**Set to Normal (sticky=0):**
```bash
make set-sticky-normal SHARD_ID=shardId-000000000002
```

**Using Scripts Directly:**
```bash
# Set sticky value
./scripts/set-sticky.sh <shard_id> <sticky_value>

# Batch set multiple shards
./scripts/batch-set-sticky.sh 10 shardId-000000000000 shardId-000000000001

# List shards
./scripts/list-sticky-shards.sh

# Monitor continuously
./scripts/monitor-sticky.sh [refresh_interval_seconds]
```

---

## Sticky Shard Feature

### How It Works

During the worker's event loop:

1. **Read Sticky Value**: Worker reads the `Sticky` column from DynamoDB
2. **Check Eligibility**: Based on the value, determines if shard can be acquired
3. **Respect Sticky Rules**:
   - **sticky=10**: Skip if assigned to another worker (current worker can renew)
   - **sticky=20**: Skip acquisition, gracefully release if assigned
   - **sticky < 10**: Normal rebalancing applies

### Behavior in Different Scenarios

#### Shard Assignment (Event Loop)

| Scenario | Sticky Value | Assigned To | Current Worker | Result |
|----------|--------------|-------------|----------------|--------|
| Pinned to another | 10 | worker-2 | worker-1 | Skip (cannot acquire) |
| Pinned to self | 10 | worker-1 | worker-1 | Allow (lease renewal) |
| Pinned but unassigned | 10 | (none) | worker-1 | Allow (first assignment) |
| Release signal | 20 | any | any | Skip (no acquisition) |
| Normal | 0 or -1 | any | any | Normal rebalancing |

#### Lease Renewal

- **sticky=10**: Worker CAN renew its own leases
- **sticky=20**: Worker detects signal and gracefully releases shard

#### Rebalancing (Lease Stealing)

- **sticky=10**: Excluded from stealing candidates
- **sticky=20**: Excluded from stealing candidates
- **sticky < 10**: Eligible for stealing

### Graceful Release (sticky=20)

When a shard is set to `sticky=20`:

1. **Detection**: Worker detects change during next lease renewal (~5-10 seconds)
2. **Completion**: Worker finishes processing current batch
3. **Checkpoint**: Worker saves progress
4. **Release**: Worker clears `AssignedTo` field in DynamoDB
5. **Exit**: Worker exits the shard processing loop

**Important**: After release, shard remains unassigned until sticky value is changed to allow reassignment.

### Read-Only Column

The `Sticky` column is **READ-ONLY** from the worker's perspective:
- Workers only read the value from DynamoDB
- Workers never write or update the sticky value
- Must be managed externally (scripts, AWS CLI, automation)

---

## Test Scenarios

### Scenario 1: Pin Shard to Prevent Rebalancing

**Objective**: Verify that pinned shards (sticky=10) stay with their assigned worker.

```bash
# 1. Start all consumers and producer
make producer     # Terminal 1
make consumer-1   # Terminal 2
make consumer-2   # Terminal 3
make consumer-3   # Terminal 4

# 2. Wait 30-60 seconds for initial distribution
# 3. List shards and identify one assigned to consumer-1
make list-shards

# 4. Pin that shard
make set-sticky-10 SHARD_ID=<shard_id>

# 5. Monitor that it stays pinned even during rebalancing
make monitor

# 6. Verify: Start/stop other consumers, the pinned shard should stay with consumer-1
```

**Expected Result**: The pinned shard remains assigned to consumer-1 regardless of rebalancing attempts.

### Scenario 2: Graceful Shard Release

**Objective**: Verify that workers gracefully release shards when sticky=20 is set.

```bash
# 1. Find an assigned shard
make list-shards

# 2. Set to release mode
make set-sticky-20 SHARD_ID=<shard_id>

# 3. Monitor the release (should happen within 5-10 seconds)
make monitor

# 4. Verify shard is unassigned
make list-shards

# 5. Set back to normal to allow reassignment
make set-sticky-normal SHARD_ID=<shard_id>

# 6. Watch another worker acquire it
make monitor
```

**Expected Result**: Worker releases shard within 5-10 seconds, shard becomes unassigned, then gets reassigned when set to normal.

### Scenario 3: Rebalancing with Mixed Sticky/Normal Shards

**Objective**: Verify that only non-sticky shards participate in rebalancing.

```bash
# 1. Start with 2 consumers
make consumer-1   # Terminal 1
make consumer-2   # Terminal 2

# 2. Wait for initial distribution
# 3. Pin half the shards assigned to consumer-1
make list-shards
# Pin several shards to consumer-1

# 4. Start a third consumer
make consumer-3   # Terminal 3

# 5. Monitor rebalancing
make monitor

# Expected: Only non-sticky shards move to consumer-3
# Sticky shards stay with consumer-1
```

**Expected Result**: Pinned shards remain with consumer-1, only non-sticky shards rebalance to consumer-3.

### Running Test Scenarios via Makefile

```bash
# Get instructions for each scenario
make test-scenario-1
make test-scenario-2
make test-scenario-3
```

---

## Makefile Commands

### Essential Commands

```bash
make help          # Display all available commands
make all           # Setup and build everything
make quickstart    # Show quick start guide
```

### Build Commands

```bash
make build         # Build producer and all consumers
make build-producer # Build only producer
make build-consumer # Build only consumer
make clean         # Clean built binaries
```

### Run Commands

```bash
make producer      # Run producer
make consumer-1    # Run consumer-1
make consumer-2    # Run consumer-2
make consumer-3    # Run consumer-3
```

### Monitoring Commands

```bash
make monitor       # Monitor sticky shard assignments (auto-refresh)
make list-shards   # List all shards and their status (one-time)
```

### Sticky Shard Commands

```bash
make set-sticky-10 SHARD_ID=<id>      # Pin shard
make set-sticky-20 SHARD_ID=<id>      # Release shard
make set-sticky-normal SHARD_ID=<id>  # Set to normal
```

### AWS Resource Commands

```bash
make create-stream      # Create Kinesis stream
make describe-stream    # Describe Kinesis stream
make delete-stream      # Delete Kinesis stream
make describe-table     # Describe DynamoDB lease table
make delete-table       # Delete DynamoDB lease table
make export-leases      # Export lease data from DynamoDB
```

### Development Commands

```bash
make setup         # Setup environment
make verify        # Verify setup
make deps          # Download Go dependencies
make tidy          # Tidy Go modules
make fmt           # Format Go code
```

### Test Scenario Commands

```bash
make test-scenario-1   # Test: Pin shard to prevent rebalancing
make test-scenario-2   # Test: Graceful shard release
make test-scenario-3   # Test: Rebalancing with mixed sticky/normal shards
```

---

## Configuration

### Environment Variables

```bash
export AWS_PROFILE=qa                    # AWS profile (default: qa)
export AWS_REGION=us-west-2              # AWS region (default: us-west-2)
export STREAM_NAME=sticky-experiment-stream  # Kinesis stream name
export APPLICATION_NAME=sticky-kcl-consumer  # DynamoDB table name
export SHARD_COUNT=10                    # Number of shards (for creation)
```

### Configuration Files

Configuration files are located in the `config/` directory:

- `config-producer.yaml`: Producer configuration
- `config-consumer-1.yaml`: Consumer 1 configuration
- `config-consumer-2.yaml`: Consumer 2 configuration
- `config-consumer-3.yaml`: Consumer 3 configuration

### Consumer Configuration

Key settings in consumer config files:

```yaml
consumer:
  application_name: sticky-kcl-consumer
  worker_id: consumer-1  # Unique for each consumer
  
  # Lease stealing settings
  enable_lease_stealing: true
  max_leases_for_worker: 5
  max_leases_to_steal_at_one_time: 1
  shard_sync_interval_millis: 10000
  lease_stealing_interval_millis: 30000
  failover_time_millis: 30000
```

### Producer Configuration

Key settings in producer config file:

```yaml
producer:
  batch_size: 10         # Records per batch
  batch_delay_ms: 1000   # Delay between batches
  total_messages: 0      # 0 = infinite
  num_shards: 10         # Expected shard count
```

---

## Troubleshooting

### Consumers Not Starting

**Issue**: Consumer fails to start

**Solutions**:
```bash
# Check AWS credentials
aws sts get-caller-identity --profile qa

# Verify stream exists
make describe-stream

# Check configuration files
ls -l config/

# Verify binaries are built
ls -l bin/
```

### Sticky Values Not Working

**Issue**: Shards not respecting sticky values

**Note**: The consumer code (`consumer.go`) may not have sticky shard logic implemented yet. The scripts can set and read sticky values, but the consumer needs to be updated to respect them.

**Verify sticky values are being set**:
```bash
# Set a sticky value
make set-sticky-10 SHARD_ID=shardId-000000000002

# Verify it was set
make list-shards | grep shardId-000000000002
```

### Shards Not Rebalancing

**Issue**: Shards aren't being stolen/rebalanced

**Possible Causes**:
1. Shards are set to sticky=10 (by design)
2. Lease stealing is disabled in config
3. Lease stealing interval is too long

**Solutions**:
```bash
# Check if shards are sticky
make list-shards

# Unpin shards if needed
make set-sticky-normal SHARD_ID=<shard_id>

# Check consumer configuration
cat config/config-consumer-1.yaml | grep enable_lease_stealing
```

### Shard Stuck on Dead Worker

**Issue**: Shard is pinned (sticky=10) to a worker that's not running

**Solutions**:

**Option 1: Restart the assigned worker**
```bash
# If shard is assigned to consumer-2, restart it
make consumer-2
```

**Option 2: Unpin the shard**
```bash
# Allow rebalancing
make set-sticky-normal SHARD_ID=<stuck_shard_id>

# Or force release
make set-sticky-20 SHARD_ID=<stuck_shard_id>
# Wait for release, then set to normal
make set-sticky-normal SHARD_ID=<stuck_shard_id>
```

### Stream or Table Not Found

**Issue**: AWS resources don't exist

**Solutions**:
```bash
# Create stream
make create-stream

# DynamoDB table is created automatically by KCL on first consumer start
# Wait 30-60 seconds after starting first consumer

# Verify table exists
make describe-table
```

### Too Many Sticky Shards

**Issue**: All shards are sticky, new workers can't acquire any

**Solution**:
```bash
# List all shards and their sticky status
make list-shards

# Identify and unpin some shards
make set-sticky-normal SHARD_ID=<movable_shard_id>
```

---

## Use Cases

### 1. Dedicated Processing for Critical Shards

Pin critical shards to specific high-performance workers:

```bash
# Pin critical shards to dedicated worker
make set-sticky-10 SHARD_ID=critical-shard-001
```

### 2. Testing and Debugging

Lock shards during testing to ensure consistent processing:

```bash
# Lock test shard during debugging
make set-sticky-10 SHARD_ID=test-shard
# ... perform tests ...
make set-sticky-normal SHARD_ID=test-shard
```

### 3. Gradual Migration

During worker migrations, gradually unpin shards:

```bash
# Phase 1: Pin all shards to old workers
./scripts/batch-set-sticky.sh 10 shard-001 shard-002 shard-003

# Phase 2: Unpin one shard at a time
make set-sticky-normal SHARD_ID=shard-001
# Wait and verify new worker picks it up
make set-sticky-normal SHARD_ID=shard-002
# ...
```

### 4. Controlled Draining

Gracefully drain shards before scaling down:

```bash
# Signal worker to release all its shards
make set-sticky-20 SHARD_ID=shard-001
make set-sticky-20 SHARD_ID=shard-002

# Wait for releases
make monitor

# Set to normal for reassignment
make set-sticky-normal SHARD_ID=shard-001
make set-sticky-normal SHARD_ID=shard-002
```

---

## Implementation Status

### Working

✅ **Scripts**: All scripts for setting and monitoring sticky values  
✅ **Makefile**: Comprehensive build and test automation  
✅ **DynamoDB Integration**: Scripts can read/write sticky values  
✅ **Producer**: Generates test data to Kinesis stream  
✅ **Consumer**: Basic KCL consumer implementation  

### Pending

⚠️ **Sticky Logic in Consumer**: The consumer code needs to be updated to:
1. Read the `Sticky` column when checking leases
2. Respect `sticky=10` (don't steal shards assigned to other workers)
3. Respect `sticky=20` (gracefully release the shard)
4. Filter out sticky shards during rebalancing

The scripts demonstrate that sticky values ARE being written to and read from DynamoDB correctly. The consumer code implementation is the next step.

---

## Project Structure

```
sticky_expr/
├── Makefile                    # Build and test automation
├── README.md                   # This file
├── bin/                        # Built binaries
├── config/                     # Configuration files
│   ├── config-producer.yaml
│   ├── config-consumer-1.yaml
│   ├── config-consumer-2.yaml
│   └── config-consumer-3.yaml
├── consumer/                   # Consumer source code
│   ├── consumer.go
│   ├── go.mod
│   └── go.sum
├── producer/                   # Producer source code
│   ├── producer.go
│   ├── go.mod
│   └── go.sum
└── scripts/                    # Utility scripts
    ├── batch-set-sticky.sh
    ├── export-lease-data-aws.sh
    ├── list-sticky-shards.sh
    ├── monitor-sticky.sh
    ├── set-sticky.sh
    ├── setup.sh
    └── verify-setup.sh
```

---

## Important Notes

1. **Sticky Column is Read-Only**: Workers never write sticky values, only read them
2. **No Automatic Failover for Sticky Shards**: If a worker with sticky=10 shards crashes, those shards remain unprocessed until the worker restarts or sticky value is changed
3. **Sticky=20 Requires Manual Intervention**: After release, shards remain unassigned until sticky value is changed
4. **Backwards Compatible**: Missing sticky column defaults to normal behavior
5. **No Schema Migration Required**: Sticky column is optional, existing tables work without modification

---

## Monitoring Recommendations

When using sticky shards, monitor:
- Number of sticky shards per worker
- Lease expiration for sticky shards
- Worker health for workers with sticky assignments
- Shard distribution balance

Use `make monitor` for real-time monitoring.

---

## References

- [AWS Kinesis Documentation](https://docs.aws.amazon.com/streams/latest/dev/introduction.html)
- [KCL (Kinesis Client Library)](https://docs.aws.amazon.com/streams/latest/dev/shared-throughput-kcl-consumers.html)
- [DynamoDB Conditional Writes](https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/WorkingWithItems.html#WorkingWithItems.ConditionalUpdate)

---

## License

This is a proof-of-concept implementation for experimental purposes.

---

## Support

For issues or questions, refer to:
1. This README for usage instructions
2. `make help` for available commands
3. `make quickstart` for quick start guide
4. `make verify` to check your environment setup

