#!/bin/bash

# Test script to verify sticky persistence
# Usage: ./test-sticky-persistence.sh <shard_id>

set -e

SHARD_ID="${1:-shardId-000000000001}"
TABLE_NAME="${APPLICATION_NAME:-sticky-kcl-consumer}"
AWS_PROFILE="${AWS_PROFILE:-qa}"
REGION="${AWS_REGION:-us-west-2}"

echo "🧪 Testing Sticky Persistence for $SHARD_ID"
echo "============================================"
echo ""

# Set sticky=10
echo "1️⃣  Setting sticky=10..."
./scripts/set-sticky.sh "$SHARD_ID" 10 > /dev/null 2>&1
echo "   ✅ Set complete"
echo ""

# Wait and check 5 times over 25 seconds
for i in {1..5}; do
    echo "2️⃣  Check $i/5 (waiting 5 seconds)..."
    sleep 5
    
    STICKY=$(aws dynamodb get-item \
        --table-name "$TABLE_NAME" \
        --key "{\"ShardID\": {\"S\": \"$SHARD_ID\"}}" \
        --region "$REGION" \
        --profile "$AWS_PROFILE" \
        --output json 2>/dev/null | jq -r '.Item.Sticky.N // "MISSING"')
    
    if [ "$STICKY" == "10" ]; then
        echo "   ✅ Sticky=10 PERSISTED"
    else
        echo "   ❌ Sticky=$STICKY (EXPECTED 10)"
        echo ""
        echo "============================================"
        echo "❌ FAILED: Sticky value not persisting!"
        echo "   The consumer is overwriting the value."
        exit 1
    fi
done

echo ""
echo "============================================"
echo "✅ SUCCESS: Sticky value persisted across all checks!"
echo "   The new consumers are respecting the sticky attribute."

