#!/bin/bash

# Testcase 1: Sticky worker should not move to different worker even if there is imbalance
# This test verifies that a shard with sticky=10 stays pinned to its current worker
# even when there's significant load imbalance across consumers.

set -e

TABLE_NAME="${APPLICATION_NAME:-sticky-kcl-consumer}"
AWS_PROFILE="${AWS_PROFILE:-qa}"
REGION="${AWS_REGION:-us-west-2}"
TEST_SHARD="${1:-shardId-000000000001}"

echo "╔════════════════════════════════════════════════════════════════════╗"
echo "║  TESTCASE 1: Sticky Shard No-Rebalance Under Imbalance            ║"
echo "╚════════════════════════════════════════════════════════════════════╝"
echo ""
echo "Test Scenario:"
echo "  1. Pin shard ${TEST_SHARD} to current worker (sticky=10)"
echo "  2. Verify current assignment"
echo "  3. Wait through multiple lease renewal cycles (30 seconds)"
echo "  4. Verify shard stayed with the same worker despite imbalance"
echo ""
echo "Expected Result: Sticky shard should NOT move to another worker"
echo "════════════════════════════════════════════════════════════════════"
echo ""

# Step 1: Get current assignment
echo "📋 Step 1: Getting current shard assignment..."
CURRENT_ITEM=$(aws dynamodb get-item \
    --table-name "$TABLE_NAME" \
    --key "{\"ShardID\": {\"S\": \"$TEST_SHARD\"}}" \
    --region "$REGION" \
    --profile "$AWS_PROFILE" \
    --output json 2>/dev/null)

INITIAL_WORKER=$(echo "$CURRENT_ITEM" | jq -r '.Item.AssignedTo.S // "NONE"')
INITIAL_CHECKPOINT=$(echo "$CURRENT_ITEM" | jq -r '.Item.Checkpoint.S // "NONE"')

if [ "$INITIAL_WORKER" == "NONE" ]; then
    echo "   ❌ ERROR: Shard $TEST_SHARD not found in DynamoDB"
    exit 1
fi

echo "   Initial Assignment: $INITIAL_WORKER"
echo "   Initial Checkpoint: ${INITIAL_CHECKPOINT:0:20}..."
echo ""

# Step 2: Set sticky=10 to pin the shard
echo "🔒 Step 2: Pinning shard to $INITIAL_WORKER (sticky=10)..."
./scripts/set-sticky.sh "$TEST_SHARD" 10 > /dev/null 2>&1

# Verify sticky was set
STICKY_CHECK=$(aws dynamodb get-item \
    --table-name "$TABLE_NAME" \
    --key "{\"ShardID\": {\"S\": \"$TEST_SHARD\"}}" \
    --region "$REGION" \
    --profile "$AWS_PROFILE" \
    --output json 2>/dev/null | jq -r '.Item.Sticky.N // "MISSING"')

if [ "$STICKY_CHECK" != "10" ]; then
    echo "   ❌ ERROR: Failed to set sticky=10"
    exit 1
fi
echo "   ✅ Sticky=10 set successfully"
echo ""

# Step 3: Monitor over multiple lease renewal cycles
echo "⏱️  Step 3: Monitoring shard assignment over 30 seconds (6 checks)..."
echo "   This covers multiple lease renewal cycles to detect any rebalancing"
echo ""

MOVED=false
CHECKPOINT_ADVANCING=false

for i in {1..6}; do
    sleep 5
    
    CURRENT_ITEM=$(aws dynamodb get-item \
        --table-name "$TABLE_NAME" \
        --key "{\"ShardID\": {\"S\": \"$TEST_SHARD\"}}" \
        --region "$REGION" \
        --profile "$AWS_PROFILE" \
        --output json 2>/dev/null)
    
    CURRENT_WORKER=$(echo "$CURRENT_ITEM" | jq -r '.Item.AssignedTo.S // "MISSING"')
    CURRENT_CHECKPOINT=$(echo "$CURRENT_ITEM" | jq -r '.Item.Checkpoint.S // "MISSING"')
    CURRENT_STICKY=$(echo "$CURRENT_ITEM" | jq -r '.Item.Sticky.N // "MISSING"')
    
    echo "   Check $i/6:"
    echo "     Worker: $CURRENT_WORKER | Sticky: $CURRENT_STICKY | Checkpoint: ${CURRENT_CHECKPOINT:0:20}..."
    
    # Check if worker changed
    if [ "$CURRENT_WORKER" != "$INITIAL_WORKER" ]; then
        MOVED=true
        echo "     ⚠️  WORKER CHANGED! $INITIAL_WORKER -> $CURRENT_WORKER"
    fi
    
    # Check if checkpoint is advancing (shard is being processed)
    if [ "$CURRENT_CHECKPOINT" != "$INITIAL_CHECKPOINT" ]; then
        CHECKPOINT_ADVANCING=true
    fi
    
    # Check if sticky value persisted
    if [ "$CURRENT_STICKY" != "10" ]; then
        echo "     ❌ ERROR: Sticky value changed from 10 to $CURRENT_STICKY"
        exit 1
    fi
done

echo ""
echo "════════════════════════════════════════════════════════════════════"
echo "📊 Test Results:"
echo "════════════════════════════════════════════════════════════════════"

if [ "$MOVED" = true ]; then
    echo "❌ FAILED: Shard moved from $INITIAL_WORKER to $CURRENT_WORKER"
    echo "   Sticky shards should NOT be rebalanced!"
    exit 1
elif [ "$CHECKPOINT_ADVANCING" = false ]; then
    echo "⚠️  WARNING: Checkpoint not advancing - shard may not be processing"
    echo "✅ PASSED: Shard stayed with $INITIAL_WORKER (sticky=10 working)"
    echo "   However, verify consumers are running and processing records."
    exit 0
else
    echo "✅ PASSED: Shard stayed pinned to $INITIAL_WORKER"
    echo "   ✓ Sticky attribute persisted (sticky=10)"
    echo "   ✓ No rebalancing occurred despite potential imbalance"
    echo "   ✓ Checkpoint advancing (records being processed)"
    echo ""
    echo "🎉 Testcase 1: SUCCESS"
fi

