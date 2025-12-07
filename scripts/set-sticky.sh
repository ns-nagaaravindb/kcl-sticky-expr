#!/bin/bash

# Script to set sticky owner for a shard in DynamoDB lease table
# Usage: ./set-sticky.sh <shard_id> <worker_id|NONE> [table_name]

set -e

# Default values
APPLICATION_NAME="${APPLICATION_NAME:-sticky-kcl-consumer}"
AWS_PROFILE="${AWS_PROFILE:-qa}"
REGION="${AWS_REGION:-us-west-2}"
TABLE_NAME="${APPLICATION_NAME}"

# Check arguments
if [ -z "$1" ] || [ -z "$2" ]; then
    echo "❌ Error: Shard ID and Worker ID are required"
    echo ""
    echo "Usage: $0 <shard_id> <worker_id|NONE> [table_name]"
    echo ""
    echo "Arguments:"
    echo "  shard_id   - The ID of the shard to update"
    echo "  worker_id  - The worker ID to pin the shard to (or 'NONE' to un-stick)"
    echo ""
    echo "Examples:"
    echo "  $0 shardId-000000000000 consumer-1"
    echo "  $0 shardId-000000000000 NONE"
    echo ""
    exit 1
fi

SHARD_ID="$1"
WORKER_ID="$2"

# Override table name if provided as 3rd argument
if [ -n "$3" ]; then
    TABLE_NAME="$3"
fi

echo "🔧 Updating sticky owner for shard: $SHARD_ID"
echo "   Table: $TABLE_NAME"
echo "   Worker: $WORKER_ID"
echo "   AWS Profile: $AWS_PROFILE"
echo "   Region: $REGION"
echo ""

if [ "$WORKER_ID" == "NONE" ] || [ "$WORKER_ID" == "none" ]; then
    # Remove StickyOwner
    aws dynamodb update-item \
        --table-name "$TABLE_NAME" \
        --key "{\"ShardID\": {\"S\": \"$SHARD_ID\"}}" \
        --update-expression "REMOVE StickyOwner" \
        --region "$REGION" \
        --profile "$AWS_PROFILE" \
        --output json > /dev/null 2>&1
    
    if [ $? -eq 0 ]; then
        echo "✅ Successfully removed sticky owner for shard $SHARD_ID"
        echo "   Shard will now participate in normal rebalancing"
    else
        echo "❌ Failed to update shard $SHARD_ID"
        exit 1
    fi
else
    # Set StickyOwner
    aws dynamodb update-item \
        --table-name "$TABLE_NAME" \
        --key "{\"ShardID\": {\"S\": \"$SHARD_ID\"}}" \
        --update-expression "SET StickyOwner = :owner" \
        --expression-attribute-values "{\":owner\": {\"S\": \"$WORKER_ID\"}}" \
        --region "$REGION" \
        --profile "$AWS_PROFILE" \
        --output json > /dev/null 2>&1
    
    if [ $? -eq 0 ]; then
        echo "✅ Successfully set sticky owner = $WORKER_ID for shard $SHARD_ID"
        echo "   Shard is now pinned to worker: $WORKER_ID"
    else
        echo "❌ Failed to update shard $SHARD_ID"
        exit 1
    fi
fi

echo ""
echo "📊 Current shard status:"
aws dynamodb get-item \
    --table-name "$TABLE_NAME" \
    --key "{\"ShardID\": {\"S\": \"$SHARD_ID\"}}" \
    --projection-expression "ShardID,StickyOwner,AssignedTo,Checkpoint" \
    --region "$REGION" \
    --profile "$AWS_PROFILE" \
    --output json | jq -r '.Item | "   ShardID: \(.ShardID.S)\n   StickyOwner: \(.StickyOwner.S // "not set")\n   AssignedTo: \(.AssignedTo.S // "unassigned")\n   Checkpoint: \(.Checkpoint.S // "none")"'
