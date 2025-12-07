#!/bin/bash

# Script to batch set sticky owner for multiple shards
# Usage: ./batch-set-sticky.sh <worker_id|NONE> <shard_id1> [shard_id2] [shard_id3] ...

set -e

# Default values
APPLICATION_NAME="${APPLICATION_NAME:-sticky-kcl-consumer}"
AWS_PROFILE="${AWS_PROFILE:-qa}"
REGION="${AWS_REGION:-us-west-2}"
TABLE_NAME="${APPLICATION_NAME}"

# Check arguments
if [ -z "$1" ] || [ -z "$2" ]; then
    echo "❌ Error: Worker ID and at least one shard ID are required"
    echo ""
    echo "Usage: $0 <worker_id|NONE> <shard_id1> [shard_id2] [shard_id3] ..."
    echo ""
    echo "Arguments:"
    echo "  worker_id  - The worker ID to pin the shards to (or 'NONE' to un-stick)"
    echo "  shard_idN  - List of shard IDs to update"
    echo ""
    echo "Examples:"
    echo "  $0 consumer-1 shardId-000000000000 shardId-000000000001"
    echo "  $0 NONE shardId-000000000000 shardId-000000000001"
    echo ""
    exit 1
fi

WORKER_ID="$1"
shift # Remove worker_id from arguments, remaining are shard IDs

SHARD_IDS=("$@")
TOTAL_SHARDS=${#SHARD_IDS[@]}

echo "🔧 Batch setting sticky owner: $WORKER_ID"
echo "   Table: $TABLE_NAME"
echo "   Total Shards: $TOTAL_SHARDS"
echo "   AWS Profile: $AWS_PROFILE"
echo "   Region: $REGION"
echo ""

SUCCESS_COUNT=0
FAILED_COUNT=0
FAILED_SHARDS=()

# Process each shard
for SHARD_ID in "${SHARD_IDS[@]}"; do
    echo -n "   Processing $SHARD_ID... "
    
    if [ "$WORKER_ID" == "NONE" ] || [ "$WORKER_ID" == "none" ]; then
        # Remove StickyOwner
        aws dynamodb update-item \
            --table-name "$TABLE_NAME" \
            --key "{\"ShardID\": {\"S\": \"$SHARD_ID\"}}" \
            --update-expression "REMOVE StickyOwner" \
            --region "$REGION" \
            --profile "$AWS_PROFILE" \
            --output json > /dev/null 2>&1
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
    fi
    
    if [ $? -eq 0 ]; then
        echo "✅"
        ((SUCCESS_COUNT++))
    else
        echo "❌"
        ((FAILED_COUNT++))
        FAILED_SHARDS+=("$SHARD_ID")
    fi
done

echo ""
echo "📊 Results:"
echo "   ✅ Success: $SUCCESS_COUNT"
echo "   ❌ Failed: $FAILED_COUNT"

if [ "$FAILED_COUNT" -gt 0 ]; then
    echo ""
    echo "⚠️  Failed shards:"
    for shard in "${FAILED_SHARDS[@]}"; do
        echo "   - $shard"
    done
    exit 1
fi

echo ""
echo "✅ All shards updated successfully!"
