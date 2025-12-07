# Phase 2: Local Mode Implementation

## Overview

Phase 2 enables running the sticky worker manager locally without Kubernetes, similar to the `list-sticky-shards-qa.sh` script pattern. This allows for easier testing, development, and manual shard management operations.

## Features Implemented

### 1. Local Mode Configuration
- **Local mode flag**: Run without Kubernetes by using `--local` flag or setting `localMode.enabled: true` in config
- **AWS Profile Support**: Use AWS profiles (e.g., `qa`, `prod`) instead of explicit credentials
- **Simulated Workers**: Define worker names in configuration to simulate StatefulSet pods
- **Application Name**: Configure application name for table naming (matches script pattern)

### 2. Configuration Changes

#### New Config Fields (`pkg/config/config.go`)

```yaml
aws:
  profile: qa  # AWS profile to use

localMode:
  enabled: false  # Enable local mode
  applicationName: qa01-mp-npe  # Application name for table naming
  workerNames:  # Simulated worker names
    - kinesis-consumer-0
    - kinesis-consumer-1
    - kinesis-consumer-2
```

#### Environment Variable Support

The following environment variables are now supported (similar to `list-sticky-shards-qa.sh`):
- `AWS_PROFILE`: AWS profile to use
- `AWS_REGION`: AWS region
- `APPLICATION_NAME`: Application name for table naming
- `LOCAL_MODE`: Set to "true" to enable local mode

### 3. Usage

#### Method 1: Using Makefile (Recommended)

```bash
# Run in local mode with config file settings
make run-local-mode

# Run with environment variables (similar to list-sticky-shards-qa.sh)
make run-local-mode-env
```

#### Method 2: Direct Execution

```bash
# Build first
make build

# Run with local flag
./bin/sticky-worker-manager --config=config/local-config.yaml --local

# Or with environment variables
LOCAL_MODE=true \
AWS_PROFILE=qa \
AWS_REGION=us-west-2 \
APPLICATION_NAME=qa01-mp-npe \
./bin/sticky-worker-manager --config=config/local-config.yaml
```

#### Method 3: Config File Only

Edit `config/local-config.yaml`:
```yaml
localMode:
  enabled: true  # Set to true
  # ... rest of config
```

Then run:
```bash
./bin/sticky-worker-manager --config=config/local-config.yaml
```

## Configuration Reference

### Example Local Config (`config/local-config.yaml`)

```yaml
kinesis:
  streamName: my-test-stream
  region: us-west-2

dynamodb:
  checkpointTableName: qa01-mp-npe
  assignmentTableName: qa01-mp-npe-sticky-assignments
  region: us-west-2

manager:
  maxLeasesPerWorker: 10
  rebalanceThreshold: 0.2
  dryRun: true  # Set false to actually apply changes

aws:
  region: us-west-2
  profile: qa  # Uses ~/.aws/credentials profile

localMode:
  enabled: true
  applicationName: qa01-mp-npe
  workerNames:
    - kinesis-consumer-0
    - kinesis-consumer-1
    - kinesis-consumer-2
    - kinesis-consumer-3
```

## Comparison with list-sticky-shards-qa.sh

The Phase 2 implementation follows the same pattern as the shell script:

| Script Feature | Implementation |
|----------------|----------------|
| `AWS_PROFILE=qa` | `aws.profile: qa` or `AWS_PROFILE` env var |
| `AWS_REGION=us-west-2` | `aws.region: us-west-2` or `AWS_REGION` env var |
| `APPLICATION_NAME=qa01-mp-npe` | `localMode.applicationName` or `APPLICATION_NAME` env var |
| Direct DynamoDB/Kinesis access | Uses AWS SDK with profile |
| No K8s dependency | `localMode.enabled: true` or `--local` flag |

## How It Works

1. **Configuration Loading**: Loads config from YAML file and merges with environment variables
2. **Local Mode Detection**: Checks `--local` flag, `LOCAL_MODE` env var, or `localMode.enabled` config
3. **Worker Simulation**: Uses `workerNames` from config instead of querying Kubernetes
4. **AWS Client Creation**: Uses AWS profile from config/env for authentication
5. **Reconciliation**: Performs same logic but with simulated workers

## Benefits

- ✅ **No Kubernetes Required**: Run from any machine with AWS credentials
- ✅ **Easy Testing**: Test shard assignment logic without cluster access
- ✅ **Script-like Usage**: Similar workflow to existing shell scripts
- ✅ **Flexible Configuration**: Mix config files and environment variables
- ✅ **Dry Run Mode**: Preview changes before applying

## Next Steps

To use in production:
1. Update `config/local-config.yaml` with your actual AWS profile and table names
2. Set `dryRun: false` when ready to apply changes
3. Run with `make run-local-mode` or add to cron/scheduler

## Testing

To test the implementation:

```bash
# 1. Build the binary
make build

# 2. Configure local-config.yaml with your settings

# 3. Run in dry-run mode first
make run-local-mode

# 4. Check logs to verify worker assignment plan

# 5. If satisfied, set dryRun: false and run again
```

## Troubleshooting

### "No ready workers found"
- Check that `localMode.workerNames` is populated in config
- Ensure `localMode.enabled: true` or `--local` flag is set

### AWS Authentication Errors
- Verify AWS profile exists: `aws configure list --profile qa`
- Check credentials: `aws sts get-caller-identity --profile qa`
- Ensure profile has DynamoDB and Kinesis permissions

### Table Not Found
- Verify table names in config match actual DynamoDB tables
- Check AWS region is correct
- Confirm profile has access to the region
