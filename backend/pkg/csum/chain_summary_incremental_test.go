package csum

import (
	"context"
	"strings"
	"testing"

	"pentagi/pkg/cast"

	"github.com/stretchr/testify/require"
	"github.com/vxcontrol/langchaingo/llms"
)

func incrementalTestAST() *cast.ChainAST {
	system := llms.TextParts(llms.ChatMessageTypeSystem, "system")
	human1 := llms.TextParts(llms.ChatMessageTypeHuman, "question one")
	human2 := llms.TextParts(llms.ChatMessageTypeHuman, "question two")
	human3 := llms.TextParts(llms.ChatMessageTypeHuman, "recent question")
	return &cast.ChainAST{Sections: []*cast.ChainSection{
		cast.NewChainSection(
			cast.NewHeader(&system, &human1),
			[]*cast.BodyPair{cast.NewBodyPairFromCompletion(SummarizedContentPrefix + "alpha summary")},
		),
		cast.NewChainSection(
			cast.NewHeader(nil, &human2),
			[]*cast.BodyPair{cast.NewBodyPairFromCompletion(SummarizedContentPrefix + "beta summary")},
		),
		cast.NewChainSection(
			cast.NewHeader(nil, &human3),
			[]*cast.BodyPair{cast.NewBodyPairFromCompletion("recent answer")},
		),
	}}
}

func TestSummarizeQAPairsIncrementalReusesExistingSummaries(t *testing.T) {
	ast := incrementalTestAST()
	callCount := 0
	handler := func(_ context.Context, _ string) (string, error) {
		callCount++
		return "unexpected", nil
	}

	err := summarizeQAPairsIncremental(
		context.Background(), ast, handler, 1, 1, 64*1024, 16*1024, cast.ToolCallIDTemplate,
	)
	require.NoError(t, err)
	require.Zero(t, callCount, "existing summaries must be merged without another LLM call")
	require.Len(t, ast.Sections, 2)
	text, ok := summarizedSectionText(ast.Sections[0])
	require.True(t, ok)
	require.Contains(t, text, "alpha summary")
	require.Contains(t, text, "beta summary")
	require.Equal(t, "recent question", ast.Sections[1].Header.HumanMessage.Parts[0].(llms.TextContent).Text)
}

func TestSummarizeQAPairsIncrementalRecompressesOnlyOverBudget(t *testing.T) {
	ast := incrementalTestAST()
	callCount := 0
	var received string
	handler := func(_ context.Context, text string) (string, error) {
		callCount++
		received = text
		return "bounded accumulator", nil
	}

	err := summarizeQAPairsIncremental(
		context.Background(), ast, handler, 1, 1, 64*1024, 8, cast.ToolCallIDTemplate,
	)
	require.NoError(t, err)
	require.Equal(t, 1, callCount)
	require.True(t, strings.Contains(received, "alpha summary") && strings.Contains(received, "beta summary"))
	text, ok := summarizedSectionText(ast.Sections[0])
	require.True(t, ok)
	require.Equal(t, "bounded accumulator", text)
}

func TestNewSummarizerSetsIncrementalBudgetDefault(t *testing.T) {
	created := NewSummarizer(SummarizerConfig{UseQA: true, IncrementalQA: true, MaxQABytes: 64 * 1024})
	impl, ok := created.(*summarizer)
	require.True(t, ok)
	require.Equal(t, 16*1024, impl.config.MaxSummaryBytes)
}

func TestIncrementalSummarizerBatchesNewlyExpiredSections(t *testing.T) {
	chain := []llms.MessageContent{
		llms.TextParts(llms.ChatMessageTypeSystem, "system"),
		llms.TextParts(llms.ChatMessageTypeHuman, "question one"),
		llms.TextParts(llms.ChatMessageTypeAI, "answer one"),
		llms.TextParts(llms.ChatMessageTypeHuman, "question two"),
		llms.TextParts(llms.ChatMessageTypeAI, "answer two"),
		llms.TextParts(llms.ChatMessageTypeHuman, "recent question"),
		llms.TextParts(llms.ChatMessageTypeAI, "recent answer"),
	}
	callCount := 0
	var received string
	handler := func(_ context.Context, text string) (string, error) {
		callCount++
		received = text
		return "one batched delta", nil
	}
	summarizer := NewSummarizer(SummarizerConfig{
		UseQA:           true,
		IncrementalQA:   true,
		MaxQASections:   1,
		MaxQABytes:      64 * 1024,
		MaxSummaryBytes: 16 * 1024,
		KeepQASections:  1,
	})

	result, err := summarizer.SummarizeChain(context.Background(), handler, chain, cast.ToolCallIDTemplate)
	require.NoError(t, err)
	require.Equal(t, 1, callCount, "all newly expired sections should share one delta summarizer call")
	require.Contains(t, received, "question one")
	require.Contains(t, received, "answer two")
	resultAST, err := cast.NewChainAST(result, false)
	require.NoError(t, err)
	require.Len(t, resultAST.Sections, 2)
	text, ok := summarizedSectionText(resultAST.Sections[0])
	require.True(t, ok)
	require.Equal(t, "one batched delta", text)
}
