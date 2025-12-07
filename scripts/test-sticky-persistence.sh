#!/bin/bash

# Test script to verify sticky persistence
# Usage: ./test-sticky-persistence.sh <shard_id> [worker_id]

set -e

SHARD_ID="${1:-shardId-000000000001}"
WORKER_ID="${2:-test-worker-persistence}"
TABLE_NAME="${APPLICATION_NAME:-sticky-kcl-consumer}"
AWS_PROFILE="${AWS_PROFILE:-qa}"
REGION="${AWS_REGION:-us-west-2}"

echo "🧪 Testing Sticky Persistence for $SHARD_ID"
echo "============================================"
echo ""

# Set sticky owner
echo "1️⃣  Setting StickyOwner=$WORKER_ID..."
./scripts/set-sticky.sh "$SHARD_ID" "$WORKER_ID" > /dev/null 2>&1
echo "   ✅ Set complete"
echo ""

# Wait and check 5 times over 25 seconds
for i in {1..5}; do
    echo "2️⃣  Check $i/5 (waiting 5 seconds)..."
    sleep 5
    
    STICKY_OWNER=$(aws dynamodb get-item \
        --table-name "$TABLE_NAME" \
        --key "{\"ShardID\": {\"S\": \"$SHARD_ID\"}}" \
        --region "$REGION" \
        --profile "$AWS_PROFILE" \
        --output json 2>/dev/null | jq -r '.Item.StickyOwner.S // "MISSING"')
    
    if [ "$STICKY_OWNER" == "$WORKER_ID" ]; then
        echo "   ✅ StickyOwner=$WORKER_ID PERSISTED"
    else
        echo "   ❌ StickyOwner=$STICKY_OWNER (EXPECTED $WORKER_ID)"
        echo ""
        echo "============================================"
        echo "❌ FAILED: StickyOwner value not persisting!"
        echo "   The consumer is overwriting or removing the value."
        exit 1
    fi
done

echo ""
echo "============================================"
echo "✅ SUCCESS: StickyOwner value persisted across all checks!"
echo "   The new consumers are respecting the sticky attribute."
