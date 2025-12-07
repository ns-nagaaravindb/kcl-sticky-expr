# Sticky Shard Assignment Lost on Pod Restart - Root Cause & Fix

## Problem Statement

When a pod/worker restarts in the vmware-go-kcl-v2 library, sticky shard assignment information (`Sticky` and `StickyWorker` attributes) are not properly loaded from DynamoDB, causing them to appear as nil/empty. This leads to:

1. **Incorrect shard assignment** - Sticky shards may be assigned to wrong workers
2. **Rebalancing issues** - Shards that should be pinned get rebalanced
3. **Loss of sticky binding** - The `StickyWorker` field is not recognized

## Root Cause Analysis

### The Flow on Pod Restart

1. **Pod starts** → Worker initializes → `shardStatus` map is created (empty)
2. **First sync** → `getShardIDs()` is called → Creates `ShardStatus` objects from Kinesis API
3. **Problem:** Only basic Kinesis metadata is populated:
   - `ID`, `ParentShardId`, `StartingSequenceNumber`, `EndingSequenceNumber`
   - **BUT** `Sticky=0` (default) and `StickyWorker=""` (empty)
4. **Event loop runs** → Decision logic uses these **uninitialized** values
5. **Only after lease acquisition** → `FetchCheckpoint()` or `GetLease()` populates sticky fields

### Code Location: `worker.go` Lines 545-559 (Before Fix)

```go
for _, s := range listShards.Shards {
    shardInfo[*s.ShardId] = true
    
    // found new shard
    if _, ok := w.shardStatus[*s.ShardId]; !ok {
        log.Infof("Found new shard with id %s", *s.ShardId)
        w.shardStatus[*s.ShardId] = &par.ShardStatus{
            ID:                     *s.ShardId,
            ParentShardId:          aws.ToString(s.ParentShardId),
            Mux:                    &sync.RWMutex{},
            StartingSequenceNumber: aws.ToString(s.SequenceNumberRange.StartingSequenceNumber),
            EndingSequenceNumber:   aws.ToString(s.SequenceNumberRange.EndingSequenceNumber),
            // ⚠️ Sticky and StickyWorker NOT SET HERE ⚠️
        }
    }
}
```

### The ShardStatus Struct

From `partition/partition.go`:

```go
type ShardStatus struct {
    ID            string
    ParentShardId string
    Checkpoint    string
    AssignedTo    string
    Mux           *sync.RWMutex
    LeaseTimeout  time.Time
    StartingSequenceNumber string
    EndingSequenceNumber   string
    ClaimRequest         string
    Sticky               int    // Defaults to 0 ❌
    StickyWorker         string // Defaults to "" ❌
}
```

### When Sticky Info IS Retrieved (Too Late!)

Sticky information is loaded from DynamoDB only when:

1. **`GetLease()`** - During lease acquisition (lines 134-161 in `dynamodb-checkpointer.go`)
2. **`FetchCheckpoint()`** - During checkpoint fetching (lines 326-376 in `dynamodb-checkpointer.go`)

**Problem:** The event loop's decision logic may run **before** these functions are called!

## The Fix

### Solution: Eager Loading of Sticky Attributes

Load sticky assignment information **immediately** when discovering new shards, not later during lease acquisition.

### Modified Code: `worker.go` Lines 545-569

```go
for _, s := range listShards.Shards {
    shardInfo[*s.ShardId] = true
    
    // found new shard
    if _, ok := w.shardStatus[*s.ShardId]; !ok {
        log.Infof("Found new shard with id %s", *s.ShardId)
        newShard := &par.ShardStatus{
            ID:                     *s.ShardId,
            ParentShardId:          aws.ToString(s.ParentShardId),
            Mux:                    &sync.RWMutex{},
            StartingSequenceNumber: aws.ToString(s.SequenceNumberRange.StartingSequenceNumber),
            EndingSequenceNumber:   aws.ToString(s.SequenceNumberRange.EndingSequenceNumber),
        }
        w.shardStatus[*s.ShardId] = newShard

        // ✅ CRITICAL FIX: Load sticky assignment info from DynamoDB immediately
        // This ensures sticky/StickyWorker fields are populated before lease acquisition logic runs
        // Without this, pod restarts would see Sticky=0 and StickyWorker="" causing incorrect assignments
        err := w.checkpointer.FetchCheckpoint(newShard)
        if err != nil && err != chk.ErrSequenceIDNotFound {
            log.Warnf("Failed to fetch checkpoint for new shard %s: %+v", *s.ShardId, err)
            // Continue anyway - the checkpoint will be fetched again later if needed
        }
    }
}
```

### What This Fix Does

1. **Immediately after** creating a new `ShardStatus` object from Kinesis
2. **Calls `FetchCheckpoint()`** which loads from DynamoDB:
   - `Checkpoint` (sequence number)
   - `AssignedTo` (current lease owner)
   - `LeaseTimeout` (lease expiration)
   - **`Sticky`** (sticky state: -1/0/10/20)
   - **`StickyWorker`** (designated worker ID)

3. **Before the event loop** makes any lease acquisition decisions
4. **Handles errors gracefully** - if DynamoDB read fails, continues (will retry later)

## Impact & Benefits

### Before Fix ❌
- Pod restart → Sticky=0, StickyWorker="" → Wrong assignments
- Sticky shards could be stolen by other workers
- `StickyWorker` binding not respected

### After Fix ✅
- Pod restart → Loads Sticky/StickyWorker from DynamoDB immediately
- Correct sticky behavior preserved across restarts
- Designated workers reclaim their sticky shards
- No unwanted rebalancing of pinned shards

## Testing Verification

### Test Case 1: Pod Restart with Sticky Shards
1. Assign sticky shards to worker-1 with `Sticky=10`, `StickyWorker=worker-1`
2. Restart worker-1 pod
3. **Expected:** worker-1 reclaims its sticky shards
4. **Before fix:** Might be assigned to worker-2
5. **After fix:** Correctly assigned to worker-1

### Test Case 2: New Worker Join with Sticky Shards
1. worker-1 has sticky shards
2. Start worker-2
3. **Expected:** worker-2 skips sticky shards bound to worker-1
4. **Before fix:** worker-2 might try to acquire (sees Sticky=0)
5. **After fix:** worker-2 correctly skips (sees Sticky=10, StickyWorker=worker-1)

## Performance Considerations

- **Additional DynamoDB Reads:** One `GetItem` per new shard discovered
- **Timing:** Only on shard discovery (infrequent)
- **Caching:** ShardStatus is cached, so subsequent event loop iterations don't re-fetch
- **Minimal overhead:** Worth it for correctness

## Related Files

- `vmware-go-kcl-v2/clientlibrary/worker/worker.go` - Main fix location
- `vmware-go-kcl-v2/clientlibrary/partition/partition.go` - ShardStatus struct
- `vmware-go-kcl-v2/clientlibrary/checkpoint/dynamodb-checkpointer.go` - DynamoDB operations
- `vmware-go-kcl-v2/clientlibrary/worker/polling-shard-consumer.go` - Lease renewal logic
- `vmware-go-kcl-v2/clientlibrary/worker/fan-out-shard-consumer.go` - Fan-out lease renewal

## Conclusion

This fix ensures that sticky shard assignment information is **eagerly loaded** when shards are discovered, preventing the race condition where the event loop makes decisions based on uninitialized sticky values. This is critical for maintaining sticky shard assignments across pod restarts.

