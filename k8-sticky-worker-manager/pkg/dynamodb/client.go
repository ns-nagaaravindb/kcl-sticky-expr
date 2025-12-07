package dynamodb

import (
	"context"
	"fmt"
	"time"

	"github.com/aws/aws-sdk-go/aws"
	"github.com/aws/aws-sdk-go/aws/credentials"
	"github.com/aws/aws-sdk-go/aws/session"
	"github.com/aws/aws-sdk-go/service/dynamodb"
	"github.com/aws/aws-sdk-go/service/dynamodb/dynamodbattribute"
	log "github.com/sirupsen/logrus"
)

// ShardAssignment represents a shard-to-worker assignment
type ShardAssignment struct {
	ShardID     string    `dynamodbav:"ShardID" json:"shardId"`
	WorkerID    string    `dynamodbav:"WorkerID" json:"workerId"`
	AssignedAt  time.Time `dynamodbav:"AssignedAt" json:"assignedAt"`
	LastUpdated time.Time `dynamodbav:"LastUpdated" json:"lastUpdated"`
}

// LeaseInfo represents checkpoint lease information
type LeaseInfo struct {
	ShardID          string `dynamodbav:"ShardID" json:"shardId"`
	AssignedTo       string `dynamodbav:"AssignedTo" json:"assignedTo"`
	OwnerSwitchSince int64  `dynamodbav:"ownerSwitchesSinceCheckpoint" json:"ownerSwitchesSinceCheckpoint"`
}

// Client wraps DynamoDB operations
type Client struct {
	svc                 *dynamodb.DynamoDB
	checkpointTableName string
	assignmentTableName string
}

// NewClient creates a new DynamoDB client
func NewClient(region, profile, accessKeyID, secretAccessKey, checkpointTable, assignmentTable string) (*Client, error) {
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
		svc:                 dynamodb.New(sess),
		checkpointTableName: checkpointTable,
		assignmentTableName: assignmentTable,
	}, nil
}

// GetCurrentAssignments retrieves current shard assignments from the assignment table
func (c *Client) GetCurrentAssignments(ctx context.Context) (map[string]ShardAssignment, error) {
	input := &dynamodb.ScanInput{
		TableName: aws.String(c.assignmentTableName),
	}

	result, err := c.svc.ScanWithContext(ctx, input)
	if err != nil {
		return nil, fmt.Errorf("failed to scan assignment table: %w", err)
	}

	assignments := make(map[string]ShardAssignment)
	for _, item := range result.Items {
		var assignment ShardAssignment
		if err := dynamodbattribute.UnmarshalMap(item, &assignment); err != nil {
			log.WithError(err).Warn("Failed to unmarshal assignment")
			continue
		}
		assignments[assignment.ShardID] = assignment
	}

	log.WithField("count", len(assignments)).Info("Retrieved current assignments")
	return assignments, nil
}

// GetLeaseInfo retrieves lease information from the checkpoint table
func (c *Client) GetLeaseInfo(ctx context.Context) (map[string]LeaseInfo, error) {
	input := &dynamodb.ScanInput{
		TableName: aws.String(c.checkpointTableName),
	}

	result, err := c.svc.ScanWithContext(ctx, input)
	if err != nil {
		return nil, fmt.Errorf("failed to scan checkpoint table: %w", err)
	}

	leases := make(map[string]LeaseInfo)
	for _, item := range result.Items {
		var lease LeaseInfo
		if err := dynamodbattribute.UnmarshalMap(item, &lease); err != nil {
			log.WithError(err).Warn("Failed to unmarshal lease info")
			continue
		}
		leases[lease.ShardID] = lease
	}

	log.WithField("count", len(leases)).Info("Retrieved lease information")
	return leases, nil
}

// SaveAssignments saves shard assignments to the assignment table
func (c *Client) SaveAssignments(ctx context.Context, assignments []ShardAssignment) error {
	now := time.Now()

	for _, assignment := range assignments {
		assignment.LastUpdated = now

		item, err := dynamodbattribute.MarshalMap(assignment)
		if err != nil {
			return fmt.Errorf("failed to marshal assignment: %w", err)
		}

		input := &dynamodb.PutItemInput{
			TableName: aws.String(c.assignmentTableName),
			Item:      item,
		}

		if _, err := c.svc.PutItemWithContext(ctx, input); err != nil {
			return fmt.Errorf("failed to save assignment for shard %s: %w", assignment.ShardID, err)
		}
	}

	log.WithField("count", len(assignments)).Info("Saved assignments to DynamoDB")
	return nil
}

// UpdateStickyAssignment updates the sticky assignment in the checkpoint table
func (c *Client) UpdateStickyAssignment(ctx context.Context, shardID, workerID string) error {
	input := &dynamodb.UpdateItemInput{
		TableName: aws.String(c.checkpointTableName),
		Key: map[string]*dynamodb.AttributeValue{
			"ShardID": {
				S: aws.String(shardID),
			},
		},
		UpdateExpression: aws.String("SET AssignedTo = :workerID"),
		ExpressionAttributeValues: map[string]*dynamodb.AttributeValue{
			":workerID": {
				S: aws.String(workerID),
			},
		},
	}

	if _, err := c.svc.UpdateItemWithContext(ctx, input); err != nil {
		return fmt.Errorf("failed to update sticky assignment for shard %s: %w", shardID, err)
	}

	return nil
}

// EnsureAssignmentTableExists creates the assignment table if it doesn't exist
func (c *Client) EnsureAssignmentTableExists(ctx context.Context) error {
	// Check if table exists
	_, err := c.svc.DescribeTableWithContext(ctx, &dynamodb.DescribeTableInput{
		TableName: aws.String(c.assignmentTableName),
	})

	if err == nil {
		log.WithField("table", c.assignmentTableName).Info("Assignment table already exists")
		return nil
	}

	// Create table
	input := &dynamodb.CreateTableInput{
		TableName: aws.String(c.assignmentTableName),
		AttributeDefinitions: []*dynamodb.AttributeDefinition{
			{
				AttributeName: aws.String("ShardID"),
				AttributeType: aws.String("S"),
			},
		},
		KeySchema: []*dynamodb.KeySchemaElement{
			{
				AttributeName: aws.String("ShardID"),
				KeyType:       aws.String("HASH"),
			},
		},
		BillingMode: aws.String("PAY_PER_REQUEST"),
	}

	_, err = c.svc.CreateTableWithContext(ctx, input)
	if err != nil {
		return fmt.Errorf("failed to create assignment table: %w", err)
	}

	log.WithField("table", c.assignmentTableName).Info("Created assignment table")

	// Wait for table to be active
	return c.svc.WaitUntilTableExistsWithContext(ctx, &dynamodb.DescribeTableInput{
		TableName: aws.String(c.assignmentTableName),
	})
}

