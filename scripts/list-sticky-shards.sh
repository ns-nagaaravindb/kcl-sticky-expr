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
    STICKY_COUNT=$(echo "$DATA" | jq '[.Items[] | select(has("StickyOwner") and .StickyOwner.S != "")] | length')
    NORMAL_COUNT=$(echo "$DATA" | jq '[.Items[] | select((has("StickyOwner") | not) or .StickyOwner.S == "")] | length')
    
    echo "   Breakdown by Sticky Status:"
    echo "   ├─ Sticky (pinned): $STICKY_COUNT"
    echo "   └─ Normal (rebalancing): $NORMAL_COUNT"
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
        \(to_entries | map(select(.key != "ShardID") | "├─ \(.key): \(.value | to_entries[0].value)") | join("\n        "))
        "' 2>/dev/null || echo "   (error reading shard details)"
    
    echo ""
    
    # Show sticky shards grouped
    if [ "$STICKY_COUNT" -gt 0 ]; then
        echo "🔒 Sticky Shards Summary:"
        echo ""
        echo "$DATA" | jq -r '.Items | sort_by(.ShardID.S) | .[] | select(has("StickyOwner") and .StickyOwner.S != "") | "   ├─ \(.ShardID.S) → \(.StickyOwner.S) (Assigned: \(.AssignedTo.S // "unassigned"))"'
        echo ""
    fi
}

# Scan table and get all shards
DATA=$(aws dynamodb scan \
    --table-name "$TABLE_NAME" \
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
