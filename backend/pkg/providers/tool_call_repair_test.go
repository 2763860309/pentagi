package providers

import (
	"encoding/json"
	"errors"
	"testing"

	"pentagi/pkg/schema"

	"github.com/stretchr/testify/require"
	"github.com/vxcontrol/langchaingo/llms"
)

func testToolSchema() *schema.Schema {
	return &schema.Schema{Type: schema.Type{
		Type:     "object",
		Required: []string{"action", "count", "detach", "targets"},
		Properties: map[string]*schema.Type{
			"action":  {Type: "string", Enum: []interface{}{"read", "write"}},
			"count":   {Type: "integer"},
			"detach":  {Type: "boolean"},
			"targets": {Type: "array", Items: &schema.Type{Type: "string"}},
			"message": {Type: "string", Default: "working"},
		},
	}}
}

func TestRepairToolCallArgsLocal(t *testing.T) {
	t.Run("valid input is unchanged", func(t *testing.T) {
		raw := json.RawMessage(`{"action":"read","count":2,"detach":false,"targets":["a"]}`)
		got, changed, err := repairToolCallArgsLocal(raw, testToolSchema())
		require.NoError(t, err)
		require.False(t, changed)
		require.JSONEq(t, string(raw), string(got))
	})

	t.Run("repairs envelope trailing comma types enum and default", func(t *testing.T) {
		raw := json.RawMessage("```json\n{\"action\":\"READ\",\"count\":\"2\",\"detach\":\"false\",\"targets\":\"a\",}\n```")
		got, changed, err := repairToolCallArgsLocal(raw, testToolSchema())
		require.NoError(t, err)
		require.True(t, changed)
		require.JSONEq(t,
			`{"action":"read","count":2,"detach":false,"targets":["a"],"message":"working"}`,
			string(got),
		)
	})

	t.Run("does not invent missing required values", func(t *testing.T) {
		_, _, err := repairToolCallArgsLocal(json.RawMessage(`{"action":"read"}`), testToolSchema())
		require.ErrorContains(t, err, "violate the tool schema")
	})

	t.Run("rejects non object arguments", func(t *testing.T) {
		_, _, err := repairToolCallArgsLocal(json.RawMessage(`[1,2]`), testToolSchema())
		require.ErrorContains(t, err, "must be a JSON object")
	})
}

func TestNormalizeJSONEnvelope(t *testing.T) {
	got := normalizeJSONEnvelope("prefix {\"text\":\"}, still text\",\"nested\":[1,2,],} suffix")
	require.JSONEq(t, `{"text":"}, still text","nested":[1,2]}`, got)
}

func TestLikelyToolArgumentError(t *testing.T) {
	require.True(t, isLikelyToolArgumentError(errors.New("failed to unmarshal terminal arguments")))
	require.True(t, isLikelyToolArgumentError(errors.New("time_end must be after time_start")))
	require.False(t, isLikelyToolArgumentError(errors.New("dial tcp: connection refused")))
	require.False(t, isLikelyToolArgumentError(errors.New("permission denied")))
}

func TestUpdateToolCallArguments(t *testing.T) {
	result := &callResult{funcCalls: []llms.ToolCall{{
		ID: "call-1",
		FunctionCall: &llms.FunctionCall{
			Name:      "terminal",
			Arguments: `{}`,
		},
	}}}
	chain := []llms.MessageContent{{
		Role:  llms.ChatMessageTypeAI,
		Parts: []llms.ContentPart{result.funcCalls[0]},
	}}

	updateToolCallArguments(result, chain, 0, "call-1", json.RawMessage(`{"input":"pwd"}`))
	require.JSONEq(t, `{"input":"pwd"}`, result.funcCalls[0].FunctionCall.Arguments)
	stored, ok := chain[0].Parts[0].(llms.ToolCall)
	require.True(t, ok)
	require.JSONEq(t, `{"input":"pwd"}`, stored.FunctionCall.Arguments)
}
