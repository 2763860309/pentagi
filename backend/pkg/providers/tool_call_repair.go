package providers

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"strconv"
	"strings"

	"pentagi/pkg/cast"
	obs "pentagi/pkg/observability"
	"pentagi/pkg/observability/langfuse"
	"pentagi/pkg/schema"

	"github.com/vxcontrol/langchaingo/llms"
)

func updateToolCallArguments(
	result *callResult,
	chain []llms.MessageContent,
	toolCallIndex int,
	toolCallID string,
	args json.RawMessage,
) {
	if toolCallIndex >= 0 && toolCallIndex < len(result.funcCalls) && result.funcCalls[toolCallIndex].FunctionCall != nil {
		result.funcCalls[toolCallIndex].FunctionCall.Arguments = string(args)
	}
	if len(chain) == 0 {
		return
	}
	last := &chain[len(chain)-1]
	for index, part := range last.Parts {
		toolCall, ok := part.(llms.ToolCall)
		if !ok || toolCall.ID != toolCallID || toolCall.FunctionCall == nil {
			continue
		}
		toolCall.FunctionCall.Arguments = string(args)
		last.Parts[index] = toolCall
		return
	}
}

func isLikelyToolArgumentError(err error) bool {
	if err == nil {
		return false
	}
	message := strings.ToLower(err.Error())
	markers := []string{
		"unmarshal", "invalid argument", "invalid input", "validation", "failed to validate",
		"required field", "must be", "must not", "unsupported action", "unknown action",
	}
	for _, marker := range markers {
		if strings.Contains(message, marker) {
			return true
		}
	}
	return false
}

func (fp *flowProvider) recordToolCallRepair(
	ctx context.Context,
	chainID int64,
	toolCallID, toolName, mode string,
	output json.RawMessage,
	repairCause error,
) {
	metadata := langfuse.Metadata{
		"msg_chain_id": chainID,
		"tool_call_id": toolCallID,
		"tool_name":    toolName,
		"repair_mode":  mode,
	}
	if repairCause != nil {
		metadata["repair_cause"] = repairCause.Error()
	}
	_, observation := obs.Observer.NewObservation(ctx)
	observation.Event(
		langfuse.WithEventName("tool call arguments repaired"),
		langfuse.WithEventMetadata(metadata),
		langfuse.WithEventOutput(output),
		langfuse.WithEventStatus("success"),
		langfuse.WithEventLevel(langfuse.ObservationLevelDebug),
	)
}

// repairToolCallArgsLocal performs conservative, deterministic repairs before
// falling back to the tool-call-fixer LLM. It never invents values for missing
// required fields unless the JSON schema provides an explicit default.
func repairToolCallArgsLocal(raw json.RawMessage, toolSchema *schema.Schema) (json.RawMessage, bool, error) {
	if toolSchema == nil {
		return raw, false, fmt.Errorf("tool schema is nil")
	}

	original := bytes.TrimSpace(raw)
	if valid, err := validateToolCallArgs(original, toolSchema); err == nil && valid {
		return append(json.RawMessage(nil), original...), false, nil
	}

	candidate := normalizeJSONEnvelope(string(original))
	var value any
	decoder := json.NewDecoder(strings.NewReader(candidate))
	decoder.UseNumber()
	if err := decoder.Decode(&value); err != nil {
		return raw, false, fmt.Errorf("local JSON repair could not parse arguments: %w", err)
	}
	if _, ok := value.(map[string]any); !ok {
		return raw, false, fmt.Errorf("tool arguments must be a JSON object")
	}

	coerceToSchema(&value, &toolSchema.Type)
	repaired, err := json.Marshal(value)
	if err != nil {
		return raw, false, fmt.Errorf("failed to encode locally repaired arguments: %w", err)
	}
	valid, err := validateToolCallArgs(repaired, toolSchema)
	if err != nil {
		return raw, false, err
	}
	if !valid {
		return raw, false, fmt.Errorf("locally repaired arguments still violate the tool schema")
	}

	return repaired, !bytes.Equal(original, repaired), nil
}

func validateToolCallArgs(raw []byte, toolSchema *schema.Schema) (bool, error) {
	if !json.Valid(raw) {
		return false, nil
	}
	result, err := toolSchema.ValidateBytes(raw)
	if err != nil {
		return false, fmt.Errorf("failed to validate tool arguments: %w", err)
	}
	return result.Valid(), nil
}

func normalizeJSONEnvelope(input string) string {
	input = strings.TrimSpace(cast.SanitizeJSONControlChars(input))
	if strings.HasPrefix(input, "```") {
		if newline := strings.IndexByte(input, '\n'); newline >= 0 {
			input = input[newline+1:]
		}
		if end := strings.LastIndex(input, "```"); end >= 0 {
			input = input[:end]
		}
	}
	if object, ok := firstJSONObject(input); ok {
		input = object
	}
	return removeTrailingJSONCommas(strings.TrimSpace(input))
}

func firstJSONObject(input string) (string, bool) {
	start := strings.IndexByte(input, '{')
	if start < 0 {
		return "", false
	}
	depth := 0
	inString := false
	escaped := false
	for index := start; index < len(input); index++ {
		char := input[index]
		if inString {
			if escaped {
				escaped = false
				continue
			}
			if char == '\\' {
				escaped = true
			} else if char == '"' {
				inString = false
			}
			continue
		}
		switch char {
		case '"':
			inString = true
		case '{':
			depth++
		case '}':
			depth--
			if depth == 0 {
				return input[start : index+1], true
			}
		}
	}
	return "", false
}

func removeTrailingJSONCommas(input string) string {
	var output strings.Builder
	inString := false
	escaped := false
	for index := 0; index < len(input); index++ {
		char := input[index]
		if inString {
			output.WriteByte(char)
			if escaped {
				escaped = false
			} else if char == '\\' {
				escaped = true
			} else if char == '"' {
				inString = false
			}
			continue
		}
		if char == '"' {
			inString = true
			output.WriteByte(char)
			continue
		}
		if char == ',' {
			next := index + 1
			for next < len(input) && strings.ContainsRune(" \t\r\n", rune(input[next])) {
				next++
			}
			if next < len(input) && (input[next] == '}' || input[next] == ']') {
				continue
			}
		}
		output.WriteByte(char)
	}
	return output.String()
}

func coerceToSchema(value *any, expected *schema.Type) {
	if value == nil || expected == nil {
		return
	}
	switch expected.Type {
	case "object":
		object, ok := (*value).(map[string]any)
		if !ok {
			return
		}
		for name, property := range expected.Properties {
			propertyValue, exists := object[name]
			if !exists {
				if property != nil && property.Default != nil {
					object[name] = property.Default
				}
				continue
			}
			coerceToSchema(&propertyValue, property)
			object[name] = propertyValue
		}
	case "array":
		array, ok := (*value).([]any)
		if !ok {
			array = []any{*value}
		}
		for index := range array {
			coerceToSchema(&array[index], expected.Items)
		}
		*value = array
	case "string":
		switch typed := (*value).(type) {
		case json.Number:
			*value = typed.String()
		case bool:
			*value = strconv.FormatBool(typed)
		}
		canonicalizeEnum(value, expected.Enum)
	case "integer":
		if text, ok := (*value).(string); ok {
			if parsed, err := strconv.ParseInt(strings.TrimSpace(text), 10, 64); err == nil {
				*value = parsed
			}
		}
	case "number":
		if text, ok := (*value).(string); ok {
			if parsed, err := strconv.ParseFloat(strings.TrimSpace(text), 64); err == nil {
				*value = parsed
			}
		}
	case "boolean":
		if text, ok := (*value).(string); ok {
			switch strings.ToLower(strings.TrimSpace(text)) {
			case "true", "1", "yes":
				*value = true
			case "false", "0", "no":
				*value = false
			}
		}
	}
}

func canonicalizeEnum(value *any, allowed []interface{}) {
	text, ok := (*value).(string)
	if !ok {
		return
	}
	for _, candidate := range allowed {
		candidateText, ok := candidate.(string)
		if ok && strings.EqualFold(text, candidateText) {
			*value = candidateText
			return
		}
	}
}
