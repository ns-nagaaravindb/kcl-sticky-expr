#!/bin/bash

APPLICATION_NAME="${APPLICATION_NAME:-sticky-kcl-consumer}"
AWS_PROFILE="${AWS_PROFILE:-qa}"
REGION="${AWS_REGION:-us-west-2}"
TABLE_NAME="${APPLICATION_NAME}"
OUTPUT_FILE="lease-data-$(date +%Y%m%d-%H%M%S).json"

echo "📤 Exporting lease data from DynamoDB table: $TABLE_NAME"
echo "Using AWS Profile: $AWS_PROFILE"
echo "Region: $REGION"
echo ""

# Export all lease items
aws dynamodb scan \
    --table-name "$TABLE_NAME" \
    --region "$REGION" \
    --profile "$AWS_PROFILE" \
    --output json > "$OUTPUT_FILE" 2>&1

if [ $? -eq 0 ]; then
    echo "✅ Lease data exported to: $OUTPUT_FILE"
    echo ""
    
    # Show summary
    TOTAL_ITEMS=$(jq '.Items | length' "$OUTPUT_FILE" 2>/dev/null || echo "0")
    echo "📊 Summary:"
    echo "   Total Leases: $TOTAL_ITEMS"
    echo ""
    
    # Show file size
    FILE_SIZE=$(ls -lh "$OUTPUT_FILE" | awk '{print $5}')
    echo "   File Size: $FILE_SIZE"
    echo ""
    
    # Show breakdown by status
    ACTIVE_ASSIGNED=$(jq '[.Items[] | select(.AssignedTo != null and .AssignedTo.S != "")] | length' "$OUTPUT_FILE" 2>/dev/null || echo "0")
    SHARD_END_COUNT=$(jq '[.Items[] | select(.Checkpoint.S == "SHARD_END")] | length' "$OUTPUT_FILE" 2>/dev/null || echo "0")
    UNASSIGNED=$(jq '[.Items[] | select((.AssignedTo == null or .AssignedTo.S == "") and (.Checkpoint.S != "SHARD_END"))] | length' "$OUTPUT_FILE" 2>/dev/null || echo "0")
    
    # Show breakdown by sticky status
    STICKY_COUNT=$(jq '[.Items[] | select(.StickyOwner != null and .StickyOwner.S != "")] | length' "$OUTPUT_FILE" 2>/dev/null || echo "0")
    NORMAL_COUNT=$(jq '[.Items[] | select(.StickyOwner == null or .StickyOwner.S == "")] | length' "$OUTPUT_FILE" 2>/dev/null || echo "0")
    
    echo "   Breakdown by Assignment:"
    echo "   ├─ Active & Assigned: $ACTIVE_ASSIGNED"
    echo "   ├─ Closed (SHARD_END): $SHARD_END_COUNT"
    echo "   └─ Unassigned (Active): $UNASSIGNED"
    echo ""
    echo "   Breakdown by Sticky Status:"
    echo "   ├─ Sticky (Pinned): $STICKY_COUNT"
    echo "   └─ Normal (rebalancing): $NORMAL_COUNT"
else
    echo "❌ Failed to export lease data from table '$TABLE_NAME'"
    echo "   Make sure the table exists and AWS credentials are configured."
    echo ""
    echo "   Error details:"
    cat "$OUTPUT_FILE" | head -10
    rm -f "$OUTPUT_FILE"
    exit 1
fi
