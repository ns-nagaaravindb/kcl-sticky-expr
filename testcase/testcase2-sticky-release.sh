#!/bin/bash

# Testcase 2: Simulation of shard release when sticky is set to 20
# This test verifies that setting sticky=20 signals the worker to release the shard
# allowing it to be rebalanced to another worker.

set -e

TABLE_NAME="${APPLICATION_NAME:-sticky-kcl-consumer}"
AWS_PROFILE="${AWS_PROFILE:-qa}"
REGION="${AWS_REGION:-us-west-2}"
TEST_SHARD="${1:-shardId-000000000002}"

echo "╔════════════════════════════════════════════════════════════════════╗"
echo "║  TESTCASE 2: Sticky Shard Release Signal (sticky=20)              ║"
echo "╚════════════════════════════════════════════════════════════════════╝"
echo ""
echo "Test Scenario:"
echo "  1. Pin shard ${TEST_SHARD} to current worker (sticky=10)"
echo "  2. Verify shard is stable on current worker"
echo "  3. Set sticky=20 to signal release"
echo "  4. Wait for shard to be released and reassigned"
echo "  5. Verify shard moved to a different worker"
echo ""
echo "Expected Result: Shard should be released and reassigned within 30s"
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

if [ "$INITIAL_WORKER" == "NONE" ]; then
    echo "   ❌ ERROR: Shard $TEST_SHARD not found in DynamoDB"
    exit 1
fi

echo "   Current Assignment: $INITIAL_WORKER"
echo ""

# Step 2: Pin the shard first (sticky=10)
echo "🔒 Step 2: Pinning shard to $INITIAL_WORKER (sticky=10)..."
./scripts/set-sticky.sh "$TEST_SHARD" 10 > /dev/null 2>&1

# Verify sticky=10 was set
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

# Step 3: Wait and verify stability
echo "⏱️  Step 3: Verifying shard stability (10 seconds)..."
sleep 10

STABLE_ITEM=$(aws dynamodb get-item \
    --table-name "$TABLE_NAME" \
    --key "{\"ShardID\": {\"S\": \"$TEST_SHARD\"}}" \
    --region "$REGION" \
    --profile "$AWS_PROFILE" \
    --output json 2>/dev/null)

STABLE_WORKER=$(echo "$STABLE_ITEM" | jq -r '.Item.AssignedTo.S // "MISSING"')

if [ "$STABLE_WORKER" != "$INITIAL_WORKER" ]; then
    echo "   ❌ ERROR: Shard moved unexpectedly during stability check"
    echo "   Expected: $INITIAL_WORKER, Got: $STABLE_WORKER"
    exit 1
fi
echo "   ✅ Shard stable on $INITIAL_WORKER"
echo ""

# Step 4: Set sticky=20 to signal release
echo "🔓 Step 4: Signaling shard release (sticky=20)..."
./scripts/set-sticky.sh "$TEST_SHARD" 20 > /dev/null 2>&1

# Verify sticky=20 was set
RELEASE_CHECK=$(aws dynamodb get-item \
    --table-name "$TABLE_NAME" \
    --key "{\"ShardID\": {\"S\": \"$TEST_SHARD\"}}" \
    --region "$REGION" \
    --profile "$AWS_PROFILE" \
    --output json 2>/dev/null | jq -r '.Item.Sticky.N // "MISSING"')

if [ "$RELEASE_CHECK" != "20" ]; then
    echo "   ❌ ERROR: Failed to set sticky=20"
    exit 1
fi
echo "   ✅ Sticky=20 set successfully (release signal sent)"
echo ""

# Step 5: Monitor for release and reassignment
echo "⏱️  Step 5: Monitoring for shard release and reassignment..."
echo "   Waiting up to 45 seconds for rebalancing..."
echo ""

RELEASED=false
NEW_WORKER=""
MAX_CHECKS=9

for i in $(seq 1 $MAX_CHECKS); do
    sleep 5
    
    CURRENT_ITEM=$(aws dynamodb get-item \
        --table-name "$TABLE_NAME" \
        --key "{\"ShardID\": {\"S\": \"$TEST_SHARD\"}}" \
        --region "$REGION" \
        --profile "$AWS_PROFILE" \
        --output json 2>/dev/null)
    
    CURRENT_WORKER=$(echo "$CURRENT_ITEM" | jq -r '.Item.AssignedTo.S // "MISSING"')
    CURRENT_STICKY=$(echo "$CURRENT_ITEM" | jq -r '.Item.Sticky.N // "MISSING"')
    
    echo "   Check $i/$MAX_CHECKS: Worker=$CURRENT_WORKER | Sticky=$CURRENT_STICKY"
    
    if [ "$CURRENT_WORKER" != "$INITIAL_WORKER" ]; then
        RELEASED=true
        NEW_WORKER="$CURRENT_WORKER"
        echo "   ✅ Shard released and reassigned to $NEW_WORKER!"
        break
    fi
    
    if [ "$i" -eq 3 ] && [ "$RELEASED" = false ]; then
        echo "   ⏳ Still on $INITIAL_WORKER, waiting for release..."
    fi
done

echo ""
echo "════════════════════════════════════════════════════════════════════"
echo "📊 Test Results:"
echo "════════════════════════════════════════════════════════════════════"

if [ "$RELEASED" = true ]; then
    echo "✅ PASSED: Shard successfully released and reassigned"
    echo "   ✓ Initial Worker: $INITIAL_WORKER"
    echo "   ✓ Release Signal: sticky=20"
    echo "   ✓ New Worker: $NEW_WORKER"
    echo ""
    
    # Check if sticky was reset
    FINAL_STICKY=$(echo "$CURRENT_ITEM" | jq -r '.Item.Sticky.N // "MISSING"')
    if [ "$FINAL_STICKY" = "20" ]; then
        echo "   ℹ️  Note: Sticky still set to 20 (expected to be reset by consumer)"
    elif [ "$FINAL_STICKY" = "-1" ] || [ "$FINAL_STICKY" = "0" ]; then
        echo "   ✓ Sticky reset to normal ($FINAL_STICKY)"
    else
        echo "   ℹ️  Sticky value: $FINAL_STICKY"
    fi
    
    echo ""
    echo "🎉 Testcase 2: SUCCESS"
else
    echo "❌ FAILED: Shard NOT released within $((MAX_CHECKS * 5)) seconds"
    echo "   Current Worker: $CURRENT_WORKER (still on $INITIAL_WORKER)"
    echo "   Current Sticky: $CURRENT_STICKY"
    echo ""
    echo "Possible causes:"
    echo "   - Consumer not processing sticky=20 signal"
    echo "   - Rebalancing not triggered"
    echo "   - All consumers evenly loaded (no need to rebalance)"
    echo ""
    echo "💡 Recommendations:"
    echo "   1. Check consumer logs for sticky=20 handling"
    echo "   2. Verify rebalancing logic in consumer code"
    echo "   3. Ensure multiple consumers are running"
    exit 1
fi

