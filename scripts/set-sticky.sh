#!/bin/bash

# Script to set sticky value for a shard in DynamoDB lease table
# Usage: ./set-sticky.sh <shard_id> <sticky_value> [worker_id] [table_name]

set -e

# Default values
APPLICATION_NAME="${APPLICATION_NAME:-sticky-kcl-consumer}"
AWS_PROFILE="${AWS_PROFILE:-qa}"
REGION="${AWS_REGION:-us-west-2}"
TABLE_NAME="${APPLICATION_NAME}"

# Check arguments
if [ -z "$1" ] || [ -z "$2" ]; then
    echo "❌ Error: Shard ID and sticky value are required"
    echo ""
    echo "Usage: $0 <shard_id> <sticky_value> [worker_id] [table_name]"
    echo ""
    echo "Sticky Values:"
    echo "  -1 or 0  - Normal behavior (allow rebalancing)"
    echo "  10       - Sticky (pin shard to assigned/specified worker)"
    echo "  20       - Release signal (worker will gracefully release)"
    echo ""
    echo "Examples:"
    echo "  $0 shardId-000000000000 10"
    echo "  $0 shardId-000000000000 10 consumer-2"
    echo "  $0 shardId-000000000001 20"
    echo "  $0 shardId-000000000002 0"
    echo ""
    echo "Worker Assignment:"
    echo "  - If worker_id is NOT provided: Uses current AssignedTo worker"
    echo "  - If worker_id IS provided: Pins to specified worker (even if different)"
    echo ""
    echo "Environment variables (optional):"
    echo "  APPLICATION_NAME - DynamoDB table name (default: sticky-kcl-consumer)"
    echo "  AWS_PROFILE      - AWS profile to use (default: qa)"
    echo "  AWS_REGION       - AWS region (default: us-west-2)"
    exit 1
fi

SHARD_ID="$1"
STICKY_VALUE="$2"
TARGET_WORKER="$3"  # Optional - if not provided, use current worker

# Override table name if provided as 4th argument
if [ -n "$4" ]; then
    TABLE_NAME="$4"
fi

# Validate sticky value
if [ "$STICKY_VALUE" != "-1" ] && [ "$STICKY_VALUE" != "0" ] && [ "$STICKY_VALUE" != "10" ] && [ "$STICKY_VALUE" != "20" ]; then
    echo "❌ Error: Invalid sticky value: $STICKY_VALUE"
    echo "Valid values: -1, 0, 10, or 20"
    exit 1
fi

echo "🔧 Setting sticky value for shard: $SHARD_ID"
echo "   Table: $TABLE_NAME"
echo "   Sticky Value: $STICKY_VALUE"
echo "   AWS Profile: $AWS_PROFILE"
echo "   Region: $REGION"
echo ""

# Set sticky value
if [ "$STICKY_VALUE" == "-1" ] || [ "$STICKY_VALUE" == "0" ]; then
    # For normal behavior, we can either set to 0 or remove the attribute
    aws dynamodb update-item \
        --table-name "$TABLE_NAME" \
        --key "{\"ShardID\": {\"S\": \"$SHARD_ID\"}}" \
        --update-expression "SET Sticky = :sticky" \
        --expression-attribute-values "{\":sticky\": {\"N\": \"$STICKY_VALUE\"}}" \
        --region "$REGION" \
        --profile "$AWS_PROFILE" \
        --output json > /dev/null 2>&1
    
    if [ $? -eq 0 ]; then
        echo "✅ Successfully set sticky=$STICKY_VALUE for shard $SHARD_ID"
        echo "   Shard will now participate in normal rebalancing"
    else
        echo "❌ Failed to update shard $SHARD_ID"
        echo "   Make sure the shard exists in the lease table"
        exit 1
    fi
elif [ "$STICKY_VALUE" == "10" ]; then
    # Sticky shard - pin to current or specified worker
    
    # Get current worker assignment from DynamoDB
    CURRENT_WORKER=$(aws dynamodb get-item \
        --table-name "$TABLE_NAME" \
        --key "{\"ShardID\": {\"S\": \"$SHARD_ID\"}}" \
        --projection-expression "AssignedTo" \
        --region "$REGION" \
        --profile "$AWS_PROFILE" \
        --output json 2>/dev/null | jq -r '.Item.AssignedTo.S // "NONE"')
    
    # Determine which worker to pin to
    if [ -n "$TARGET_WORKER" ]; then
        # User specified a target worker
        STICKY_WORKER="$TARGET_WORKER"
        
        if [ "$CURRENT_WORKER" == "NONE" ]; then
            echo "ℹ️  Shard $SHARD_ID is currently unassigned"
            echo "   Will pin to specified worker: $STICKY_WORKER"
            echo "   Worker $STICKY_WORKER will claim it on next lease acquisition"
        elif [ "$CURRENT_WORKER" != "$STICKY_WORKER" ]; then
            echo "⚠️  Shard $SHARD_ID is currently assigned to: $CURRENT_WORKER"
            echo "   Will pin to different worker: $STICKY_WORKER"
            echo "   Note: $CURRENT_WORKER will release, $STICKY_WORKER will claim"
        else
            echo "ℹ️  Shard $SHARD_ID is already assigned to: $CURRENT_WORKER"
            echo "   Pinning to same worker: $STICKY_WORKER"
        fi
    else
        # No target worker specified - use current worker
        if [ "$CURRENT_WORKER" == "NONE" ]; then
            echo "❌ Error: Shard $SHARD_ID is not currently assigned to any worker"
            echo "   Cannot set sticky=10 without a worker assignment"
            echo ""
            echo "Options:"
            echo "  1. Wait for the shard to be assigned, then run:"
            echo "     $0 $SHARD_ID 10"
            echo ""
            echo "  2. Specify a target worker explicitly:"
            echo "     $0 $SHARD_ID 10 consumer-1"
            echo "     $0 $SHARD_ID 10 consumer-2"
            echo "     $0 $SHARD_ID 10 consumer-3"
            exit 1
        fi
        
        STICKY_WORKER="$CURRENT_WORKER"
        echo "ℹ️  Using current worker assignment: $STICKY_WORKER"
    fi
    
    echo ""
    
    # Set both Sticky=10 and StickyWorker to designated worker
    aws dynamodb update-item \
        --table-name "$TABLE_NAME" \
        --key "{\"ShardID\": {\"S\": \"$SHARD_ID\"}}" \
        --update-expression "SET Sticky = :sticky, StickyWorker = :worker" \
        --expression-attribute-values "{\":sticky\": {\"N\": \"10\"}, \":worker\": {\"S\": \"$STICKY_WORKER\"}}" \
        --region "$REGION" \
        --profile "$AWS_PROFILE" \
        --output json > /dev/null 2>&1
    
    if [ $? -eq 0 ]; then
        echo "✅ Successfully set sticky=10 for shard $SHARD_ID"
        echo "   Shard is now pinned to worker: $STICKY_WORKER"
        
        if [ -n "$TARGET_WORKER" ] && [ "$TARGET_WORKER" != "$CURRENT_WORKER" ]; then
            echo "   📌 StickyWorker set to: $STICKY_WORKER (different from current)"
            echo "   🔄 Shard will migrate to $STICKY_WORKER"
        else
            echo "   📌 Even if $STICKY_WORKER restarts, shard will return to it"
        fi
    else
        echo "❌ Failed to update shard $SHARD_ID"
        exit 1
    fi
elif [ "$STICKY_VALUE" == "20" ]; then
    # Release signal - Check current checkpoint before setting sticky=20
    
    # Get current shard state
    SHARD_DATA=$(aws dynamodb get-item \
        --table-name "$TABLE_NAME" \
        --key "{\"ShardID\": {\"S\": \"$SHARD_ID\"}}" \
        --projection-expression "Checkpoint,AssignedTo" \
        --region "$REGION" \
        --profile "$AWS_PROFILE" \
        --output json 2>/dev/null)
    
    CURRENT_CHECKPOINT=$(echo "$SHARD_DATA" | jq -r '.Item.Checkpoint.S // "NONE"')
    CURRENT_WORKER=$(echo "$SHARD_DATA" | jq -r '.Item.AssignedTo.S // "NONE"')
    
    # Warn if checkpoint is SHARD_END (should not set sticky=20 on closed shards)
    if [ "$CURRENT_CHECKPOINT" == "SHARD_END" ]; then
        echo "⚠️  WARNING: Shard $SHARD_ID has checkpoint=SHARD_END"
        echo "   This shard is already closed/fully processed"
        echo "   Setting sticky=20 is not needed for closed shards"
        echo ""
        read -p "Do you want to continue anyway? (y/N) " -n 1 -r
        echo
        if [[ ! $REPLY =~ ^[Yy]$ ]]; then
            echo "❌ Aborted"
            exit 1
        fi
    fi
    
    # Warn if shard is not currently assigned (might not be active)
    if [ "$CURRENT_WORKER" == "NONE" ]; then
        echo "⚠️  WARNING: Shard $SHARD_ID is not currently assigned to any worker"
        echo "   This might indicate the shard is not active or has no lease"
        echo ""
        read -p "Do you want to continue anyway? (y/N) " -n 1 -r
        echo
        if [[ ! $REPLY =~ ^[Yy]$ ]]; then
            echo "❌ Aborted"
            exit 1
        fi
    else
        echo "ℹ️  Current worker: $CURRENT_WORKER will release this shard"
    fi
    
    echo ""
    
    # Release signal - Set sticky=20 and REMOVE StickyWorker to allow clean reassignment
    aws dynamodb update-item \
        --table-name "$TABLE_NAME" \
        --key "{\"ShardID\": {\"S\": \"$SHARD_ID\"}}" \
        --update-expression "SET Sticky = :sticky REMOVE StickyWorker" \
        --expression-attribute-values "{\":sticky\": {\"N\": \"20\"}}" \
        --region "$REGION" \
        --profile "$AWS_PROFILE" \
        --output json > /dev/null 2>&1
    
    if [ $? -eq 0 ]; then
        echo "✅ Successfully set sticky=20 for shard $SHARD_ID"
        echo "   Worker will gracefully release this shard"
        echo "   🗑️  StickyWorker binding has been cleared"
        echo "   ⚠️  IMPORTANT: The checkpoint will be preserved (not set to SHARD_END)"
        echo "   ⚠️  Any worker can pick up this shard and resume from checkpoint"
    else
        echo "❌ Failed to update shard $SHARD_ID"
        exit 1
    fi
fi

# Show current shard status
echo ""
echo "📊 Current shard status:"
aws dynamodb get-item \
    --table-name "$TABLE_NAME" \
    --key "{\"ShardID\": {\"S\": \"$SHARD_ID\"}}" \
    --projection-expression "ShardID,Sticky,StickyWorker,AssignedTo,Checkpoint" \
    --region "$REGION" \
    --profile "$AWS_PROFILE" \
    --output json | jq -r '.Item | "   ShardID: \(.ShardID.S)\n   Sticky: \(.Sticky.N // "not set")\n   StickyWorker: \(.StickyWorker.S // "not set")\n   AssignedTo: \(.AssignedTo.S // "unassigned")\n   Checkpoint: \(.Checkpoint.S // "none")"'

