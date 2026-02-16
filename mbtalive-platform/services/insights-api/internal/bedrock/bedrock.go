// Package bedrock is a thin Amazon Bedrock client for generating the Insights
// tab's one-line performance summary. Uses Bedrock's Converse API, which is
// provider-agnostic - the same request/response shape works across Amazon
// Nova, Anthropic Claude, Meta Llama, Mistral, etc. - so the model can be
// swapped via BEDROCK_MODEL_ID without touching this code.
//
// Defaults to an Amazon Nova model (see internal/config): Nova is AWS-native
// and billed as ordinary AWS usage rather than through AWS Marketplace, which
// sidesteps the Marketplace subscription/payment gate that blocks Anthropic
// models on some accounts. If a call fails the caller returns 503 and the app
// omits the summary - Bedrock-only, no template/other-provider fallback here.
package bedrock

import (
	"context"
	"fmt"

	"github.com/aws/aws-sdk-go-v2/aws"
	awsconfig "github.com/aws/aws-sdk-go-v2/config"
	"github.com/aws/aws-sdk-go-v2/service/bedrockruntime"
	"github.com/aws/aws-sdk-go-v2/service/bedrockruntime/types"
)

type Client struct {
	rt        *bedrockruntime.Client
	modelID   string
	maxTokens int32
}

// New builds a client using the default AWS credential chain (env vars,
// ~/.aws, or IRSA). It does not verify credentials up front - the chain is
// lazy, so a missing/invalid credential surfaces on the first Generate call as
// an error, which the handler turns into a 503.
func New(ctx context.Context, region, modelID string) (*Client, error) {
	cfg, err := awsconfig.LoadDefaultConfig(ctx, awsconfig.WithRegion(region))
	if err != nil {
		return nil, fmt.Errorf("load aws config: %w", err)
	}
	return &Client{
		rt:        bedrockruntime.NewFromConfig(cfg),
		modelID:   modelID,
		maxTokens: 120,
	}, nil
}

// Generate returns the model's completion for a single-user-turn prompt via
// the provider-agnostic Converse API.
func (c *Client) Generate(ctx context.Context, prompt string) (string, error) {
	out, err := c.rt.Converse(ctx, &bedrockruntime.ConverseInput{
		ModelId: aws.String(c.modelID),
		Messages: []types.Message{{
			Role: types.ConversationRoleUser,
			Content: []types.ContentBlock{
				&types.ContentBlockMemberText{Value: prompt},
			},
		}},
		InferenceConfig: &types.InferenceConfiguration{
			MaxTokens: aws.Int32(c.maxTokens),
		},
	})
	if err != nil {
		return "", fmt.Errorf("bedrock converse: %w", err)
	}

	msg, ok := out.Output.(*types.ConverseOutputMemberMessage)
	if !ok {
		return "", fmt.Errorf("unexpected converse output type %T", out.Output)
	}
	for _, block := range msg.Value.Content {
		if text, ok := block.(*types.ContentBlockMemberText); ok {
			return text.Value, nil
		}
	}
	return "", fmt.Errorf("empty bedrock response")
}
