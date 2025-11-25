#!/bin/bash

# Script to list all shards and their sticky status from DynamoDB lease table
# Usage: ./list-sticky-shards.sh [table_name]

set -e

# Default values
APPLICATION_NAME="${APPLICATION_NAME:-sticky-kcl-consumer}"
AWS_PROFILE="${AWS_PROFILE:-qa}"
REGION="${AWS_REGION:-us-west-2}"
TABLE_NAME="${APPLICATION_NAME}"

# Override table name if provided
if [ -n "$1" ]; then
    TABLE_NAME="$1"
fi

echo "📊 Fetching shard status..."
echo "   Table: $TABLE_NAME"
echo "   AWS Profile: $AWS_PROFILE"
echo "   Region: $REGION"
echo ""

# Function to display shard status
display_status() {
    local DATA="$1"
    
    # Parse and display results
    TOTAL_SHARDS=$(echo "$DATA" | jq '.Items | length')
    
    if [ "$TOTAL_SHARDS" -eq 0 ]; then
        echo "⚠️  No shards found in table"
        return
    fi
    
    echo "📊 Summary (Updated: $(date '+%Y-%m-%d %H:%M:%S'))"
    echo "   Total Shards: $TOTAL_SHARDS"
    echo ""
    
    # Count by sticky status
    STICKY_10=$(echo "$DATA" | jq '[.Items[] | select(has("Sticky") and .Sticky.N == "10")] | length')
    STICKY_20=$(echo "$DATA" | jq '[.Items[] | select(has("Sticky") and .Sticky.N == "20")] | length')
    STICKY_NORMAL=$(echo "$DATA" | jq '[.Items[] | select((has("Sticky") | not) or .Sticky.N == "-1" or .Sticky.N == "0")] | length')
    
    echo "   Breakdown by Sticky Status:"
    echo "   ├─ Sticky=10 (pinned): $STICKY_10"
    echo "   ├─ Sticky=20 (release): $STICKY_20"
    echo "   └─ Normal (rebalancing): $STICKY_NORMAL"
    echo ""
    
    # Count by assignment
    ASSIGNED=$(echo "$DATA" | jq '[.Items[] | select(has("AssignedTo") and .AssignedTo.S != "")] | length')
    UNASSIGNED=$(echo "$DATA" | jq '[.Items[] | select((has("AssignedTo") | not) or .AssignedTo.S == "")] | length')
    
    echo "   Breakdown by Assignment:"
    echo "   ├─ Assigned: $ASSIGNED"
    echo "   └─ Unassigned: $UNASSIGNED"
    echo ""
    
    # Group by worker
    echo "📊 Shard Distribution by Worker:"
    echo "$DATA" | jq -r '.Items[] | select(has("AssignedTo") and .AssignedTo.S != "") | "\(.AssignedTo.S)"' | sort | uniq -c | sort -rn | while read count worker; do
        echo "   $worker: $count shard(s)"
    done
    
    if [ "$UNASSIGNED" -gt 0 ]; then
        echo "   (unassigned): $UNASSIGNED shard(s)"
    fi
    
    echo ""
    echo "📋 Detailed Shard List:"
    echo ""
    
    # Display detailed list (sorted by ShardID)
    echo "$DATA" | jq -r '.Items | sort_by(.ShardID.S) | .[] | 
        "ShardID: \(.ShardID.S // "N/A")
        ├─ Sticky: \(if has("Sticky") and .Sticky.N != null then .Sticky.N else "not set (normal)" end)
        ├─ AssignedTo: \(.AssignedTo.S // "unassigned")
        └─ Checkpoint: \(.Checkpoint.S // "none")
        "' 2>/dev/null || echo "   (error reading shard details)"
    
    echo ""
    
    # Show sticky shards grouped
    if [ "$STICKY_10" -gt 0 ] || [ "$STICKY_20" -gt 0 ]; then
        echo "🔒 Sticky Shards Summary:"
        echo ""
        
        if [ "$STICKY_10" -gt 0 ]; then
            echo "   Sticky=10 (Pinned):"
            echo "$DATA" | jq -r '.Items | sort_by(.ShardID.S) | .[] | select(has("Sticky") and .Sticky.N == "10") | "   ├─ \(.ShardID.S) → \(.AssignedTo.S // "unassigned")"'
        fi
        
        if [ "$STICKY_20" -gt 0 ]; then
            echo ""
            echo "   Sticky=20 (Release Signal):"
            echo "$DATA" | jq -r '.Items | sort_by(.ShardID.S) | .[] | select(has("Sticky") and .Sticky.N == "20") | "   ├─ \(.ShardID.S) → \(.AssignedTo.S // "unassigned")"'
        fi
        echo ""
    fi
}

# Scan table and get all shards
DATA=$(aws dynamodb scan \
    --table-name "$TABLE_NAME" \
    --projection-expression "ShardID,Sticky,AssignedTo,Checkpoint" \
    --region "$REGION" \
    --profile "$AWS_PROFILE" \
    --output json 2>/dev/null)

if [ $? -ne 0 ]; then
    echo "❌ Failed to scan table '$TABLE_NAME'"
    echo "   Make sure the table exists and AWS credentials are configured."
    exit 1
else
    display_status "$DATA"
fi



