#!/bin/bash

# Script to batch set sticky values for multiple shards
# Usage: ./batch-set-sticky.sh <sticky_value> <shard_id1> [shard_id2] [shard_id3] ...

set -e

# Default values
APPLICATION_NAME="${APPLICATION_NAME:-sticky-kcl-consumer}"
AWS_PROFILE="${AWS_PROFILE:-qa}"
REGION="${AWS_REGION:-us-west-2}"
TABLE_NAME="${APPLICATION_NAME}"

# Check arguments
if [ -z "$1" ] || [ -z "$2" ]; then
    echo "❌ Error: Sticky value and at least one shard ID are required"
    echo ""
    echo "Usage: $0 <sticky_value> <shard_id1> [shard_id2] [shard_id3] ..."
    echo ""
    echo "Sticky Values:"
    echo "  -1 or 0  - Normal behavior (allow rebalancing)"
    echo "  10       - Sticky (pin shard to assigned worker)"
    echo "  20       - Release signal (worker will gracefully release)"
    echo ""
    echo "Examples:"
    echo "  $0 10 shardId-000000000000 shardId-000000000001"
    echo "  $0 0 shardId-000000000000 shardId-000000000001 shardId-000000000002"
    echo ""
    exit 1
fi

STICKY_VALUE="$1"
shift # Remove sticky value from arguments, remaining are shard IDs

# Validate sticky value
if [ "$STICKY_VALUE" != "-1" ] && [ "$STICKY_VALUE" != "0" ] && [ "$STICKY_VALUE" != "10" ] && [ "$STICKY_VALUE" != "20" ]; then
    echo "❌ Error: Invalid sticky value: $STICKY_VALUE"
    echo "Valid values: -1, 0, 10, or 20"
    exit 1
fi

SHARD_IDS=("$@")
TOTAL_SHARDS=${#SHARD_IDS[@]}

echo "🔧 Batch setting sticky value: $STICKY_VALUE"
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
    
    aws dynamodb update-item \
        --table-name "$TABLE_NAME" \
        --key "{\"ShardID\": {\"S\": \"$SHARD_ID\"}}" \
        --update-expression "SET Sticky = :sticky" \
        --expression-attribute-values "{\":sticky\": {\"N\": \"$STICKY_VALUE\"}}" \
        --region "$REGION" \
        --profile "$AWS_PROFILE" \
        --output json > /dev/null 2>&1
    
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

