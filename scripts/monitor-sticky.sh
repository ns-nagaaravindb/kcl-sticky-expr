#!/bin/bash

# Script to continuously monitor sticky shard assignments
# Usage: ./monitor-sticky.sh [refresh_interval_seconds]

# Don't exit on error - we want to continue monitoring even if some operations fail
set +e

# Default values
APPLICATION_NAME="${APPLICATION_NAME:-sticky-kcl-consumer}"
AWS_PROFILE="${AWS_PROFILE:-qa}"
REGION="${AWS_REGION:-us-west-2}"
TABLE_NAME="${APPLICATION_NAME}"
REFRESH_INTERVAL="${1:-5}"

echo "👀 Monitoring sticky shard assignments"
echo "   Table: $TABLE_NAME"
echo "   Refresh Interval: ${REFRESH_INTERVAL}s"
echo "   Press Ctrl+C to stop"
echo ""

# Function to get and display shard status
display_status() {
    OUTPUT_FILE="/tmp/sticky-monitor-$(date +%Y%m%d-%H%M%S).json"
    
    aws dynamodb scan \
        --table-name "$TABLE_NAME" \
        --projection-expression "ShardID,Sticky,AssignedTo,Checkpoint" \
        --region "$REGION" \
        --profile "$AWS_PROFILE" \
        --output json > "$OUTPUT_FILE" 2>&1
    
    if [ $? -ne 0 ]; then
        echo "❌ Failed to scan table '$TABLE_NAME'"
        echo "   Error details:"
        cat "$OUTPUT_FILE" | head -5
        rm -f "$OUTPUT_FILE"
        return 1
    fi
    
    # Clear screen and show header
    clear
    echo "═══════════════════════════════════════════════════════════════"
    echo "📊 Sticky Shard Monitor - $(date '+%Y-%m-%d %H:%M:%S')"
    echo "═══════════════════════════════════════════════════════════════"
    echo ""
    
    TOTAL_SHARDS=$(jq '.Items | length' "$OUTPUT_FILE" 2>/dev/null || echo "0")
    
    if [ "$TOTAL_SHARDS" -eq 0 ] || [ -z "$TOTAL_SHARDS" ]; then
        echo "⚠️  No shards found in table or error reading data"
        rm -f "$OUTPUT_FILE"
        return 0
    fi
    
    # Count by sticky status (handle null values properly)
    STICKY_10=$(jq '[.Items[] | select(has("Sticky") and .Sticky.N == "10")] | length' "$OUTPUT_FILE" 2>/dev/null || echo "0")
    STICKY_20=$(jq '[.Items[] | select(has("Sticky") and .Sticky.N == "20")] | length' "$OUTPUT_FILE" 2>/dev/null || echo "0")
    STICKY_NORMAL=$(jq '[.Items[] | select((has("Sticky") | not) or .Sticky.N == "-1" or .Sticky.N == "0")] | length' "$OUTPUT_FILE" 2>/dev/null || echo "0")
    
    # Count by assignment
    ASSIGNED=$(jq '[.Items[] | select(has("AssignedTo") and .AssignedTo.S != "")] | length' "$OUTPUT_FILE" 2>/dev/null || echo "0")
    UNASSIGNED=$(jq '[.Items[] | select((has("AssignedTo") | not) or .AssignedTo.S == "")] | length' "$OUTPUT_FILE" 2>/dev/null || echo "0")
    
    echo "📊 Summary:"
    echo "   Total Shards: $TOTAL_SHARDS"
    echo "   ├─ Sticky=10 (pinned): $STICKY_10"
    echo "   ├─ Sticky=20 (release): $STICKY_20"
    echo "   ├─ Normal (rebalancing): $STICKY_NORMAL"
    echo "   ├─ Assigned: $ASSIGNED"
    echo "   └─ Unassigned: $UNASSIGNED"
    echo ""
    
    # Group by worker with shard details
    echo "📊 Shard Distribution by Worker:"
    
    # Get list of unique workers
    WORKERS=$(jq -r '.Items[] | select(has("AssignedTo") and .AssignedTo.S != "") | .AssignedTo.S' "$OUTPUT_FILE" 2>/dev/null | sort -u)
    
    if [ -n "$WORKERS" ]; then
        while IFS= read -r worker; do
            # Get shard IDs for this worker
            SHARDS=$(jq -r ".Items[] | select(has(\"AssignedTo\") and .AssignedTo.S == \"$worker\") | .ShardID.S" "$OUTPUT_FILE" 2>/dev/null)
            SHARD_COUNT=$(echo "$SHARDS" | wc -l | tr -d ' ')
            
            echo "   $worker: $SHARD_COUNT shard(s)"
            
            # Print each shard ID with tree formatting
            SHARD_NUM=0
            while IFS= read -r shard_id; do
                SHARD_NUM=$((SHARD_NUM + 1))
                if [ $SHARD_NUM -eq $SHARD_COUNT ]; then
                    echo "      └─ $shard_id"
                else
                    echo "      ├─ $shard_id"
                fi
            done <<< "$SHARDS"
            echo ""
        done <<< "$WORKERS"
    else
        echo "   (no assigned shards)"
    fi
    
    if [ "$UNASSIGNED" -gt 0 ]; then
        echo "   (unassigned): $UNASSIGNED shard(s)"
        # List unassigned shard IDs
        UNASSIGNED_SHARDS=$(jq -r '.Items[] | select((has("AssignedTo") | not) or .AssignedTo.S == "") | .ShardID.S' "$OUTPUT_FILE" 2>/dev/null)
        if [ -n "$UNASSIGNED_SHARDS" ]; then
            UNASSIGNED_COUNT=$(echo "$UNASSIGNED_SHARDS" | wc -l | tr -d ' ')
            UNASSIGNED_NUM=0
            while IFS= read -r shard_id; do
                UNASSIGNED_NUM=$((UNASSIGNED_NUM + 1))
                if [ $UNASSIGNED_NUM -eq $UNASSIGNED_COUNT ]; then
                    echo "      └─ $shard_id"
                else
                    echo "      ├─ $shard_id"
                fi
            done <<< "$UNASSIGNED_SHARDS"
        fi
        echo ""
    fi
    
    # Show sticky shards
    if [ "$STICKY_10" -gt 0 ] || [ "$STICKY_20" -gt 0 ]; then
        echo "🔒 Sticky Shards:"
        echo ""
        
        if [ "$STICKY_10" -gt 0 ]; then
            echo "   Sticky=10 (Pinned):"
            STICKY_10_LIST=$(jq -r '.Items[] | select(has("Sticky") and .Sticky.N == "10") | "   ├─ \(.ShardID.S) → \(if has("AssignedTo") and .AssignedTo.S != "" then .AssignedTo.S else "unassigned" end)"' "$OUTPUT_FILE" 2>/dev/null)
            if [ -n "$STICKY_10_LIST" ]; then
                echo "$STICKY_10_LIST"
            else
                echo "   (error reading sticky=10 shards)"
            fi
            echo ""
        fi
        
        if [ "$STICKY_20" -gt 0 ]; then
            echo "   Sticky=20 (Release Signal):"
            STICKY_20_LIST=$(jq -r '.Items[] | select(has("Sticky") and .Sticky.N == "20") | "   ├─ \(.ShardID.S) → \(if has("AssignedTo") and .AssignedTo.S != "" then .AssignedTo.S else "unassigned" end)"' "$OUTPUT_FILE" 2>/dev/null)
            if [ -n "$STICKY_20_LIST" ]; then
                echo "$STICKY_20_LIST"
            else
                echo "   (error reading sticky=20 shards)"
            fi
            echo ""
        fi
    fi
    
    echo "═══════════════════════════════════════════════════════════════"
    echo "   Refreshing in ${REFRESH_INTERVAL}s... (Ctrl+C to stop)"
    
    rm -f "$OUTPUT_FILE"
}

# Trap Ctrl+C
trap 'echo ""; echo "👋 Monitoring stopped"; exit 0' INT

# Main loop
while true; do
    display_status
    sleep "$REFRESH_INTERVAL"
done

