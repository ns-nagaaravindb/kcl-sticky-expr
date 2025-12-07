package kinesis

import (
	"context"
	"fmt"

	"github.com/aws/aws-sdk-go/aws"
	"github.com/aws/aws-sdk-go/aws/credentials"
	"github.com/aws/aws-sdk-go/aws/session"
	"github.com/aws/aws-sdk-go/service/kinesis"
	log "github.com/sirupsen/logrus"
)

// Client wraps Kinesis operations
type Client struct {
	svc        *kinesis.Kinesis
	streamName string
}

// ShardInfo represents information about a Kinesis shard
type ShardInfo struct {
	ShardID  string
	IsOpen   bool
	ParentID string
}

// NewClient creates a new Kinesis client
func NewClient(region, profile, accessKeyID, secretAccessKey, streamName string) (*Client, error) {
	cfg := &aws.Config{
		Region: aws.String(region),
	}

	var opts session.Options
	if accessKeyID != "" && secretAccessKey != "" {
		cfg.Credentials = credentials.NewStaticCredentials(accessKeyID, secretAccessKey, "")
		opts = session.Options{Config: *cfg}
	} else if profile != "" {
		opts = session.Options{
			Config:  *cfg,
			Profile: profile,
			SharedConfigState: session.SharedConfigEnable,
		}
	} else {
		opts = session.Options{Config: *cfg}
	}

	sess, err := session.NewSessionWithOptions(opts)
	if err != nil {
		return nil, fmt.Errorf("failed to create AWS session: %w", err)
	}

	return &Client{
		svc:        kinesis.New(sess),
		streamName: streamName,
	}, nil
}

// GetActiveShards retrieves all active (open) shards from the Kinesis stream
func (c *Client) GetActiveShards(ctx context.Context) ([]ShardInfo, error) {
	var allShards []ShardInfo
	var nextToken *string

	for {
		input := &kinesis.ListShardsInput{
			StreamName: aws.String(c.streamName),
			NextToken:  nextToken,
		}

		result, err := c.svc.ListShardsWithContext(ctx, input)
		if err != nil {
			return nil, fmt.Errorf("failed to list shards: %w", err)
		}

		for _, shard := range result.Shards {
			// A shard is open if it doesn't have an ending sequence number
			isOpen := shard.SequenceNumberRange.EndingSequenceNumber == nil

			parentID := ""
			if shard.ParentShardId != nil {
				parentID = *shard.ParentShardId
			}

			shardInfo := ShardInfo{
				ShardID:  *shard.ShardId,
				IsOpen:   isOpen,
				ParentID: parentID,
			}

			// Only include open shards
			if isOpen {
				allShards = append(allShards, shardInfo)
			}
		}

		if result.NextToken == nil {
			break
		}
		nextToken = result.NextToken
	}

	log.WithFields(log.Fields{
		"stream": c.streamName,
		"shards": len(allShards),
	}).Info("Retrieved active shards")

	return allShards, nil
}

