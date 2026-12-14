package graph

import (
	"database/sql"
	"pentagi/pkg/graph/model"
	"testing"
	"time"
)

func TestLogPageCursorRoundTrip(t *testing.T) {
	wantTime := time.Date(2026, time.August, 1, 9, 30, 0, 123, time.UTC)
	info, err := newLogPageInfo(sql.NullTime{Time: wantTime, Valid: true}, 42, true)
	if err != nil {
		t.Fatal(err)
	}
	if info.EndCursor == nil || !info.HasNextPage {
		t.Fatal("expected an end cursor and next page")
	}

	limit, gotTime, gotID, err := parseLogPage(&model.LogPageInput{Cursor: info.EndCursor})
	if err != nil {
		t.Fatal(err)
	}
	if limit != defaultLogPageSize || !gotTime.Valid || !gotTime.Time.Equal(wantTime) || !gotID.Valid || gotID.Int64 != 42 {
		t.Fatalf("unexpected decoded cursor: limit=%d time=%v id=%v", limit, gotTime, gotID)
	}
}

func TestParseLogPageLimits(t *testing.T) {
	tooLarge := maxLogPageSize + 1
	limit, _, _, err := parseLogPage(&model.LogPageInput{Limit: &tooLarge})
	if err != nil || limit != maxLogPageSize {
		t.Fatalf("expected limit to be clamped to %d, got %d (%v)", maxLogPageSize, limit, err)
	}

	invalid := 0
	if _, _, _, err := parseLogPage(&model.LogPageInput{Limit: &invalid}); err == nil {
		t.Fatal("expected zero limit to be rejected")
	}
}

func TestParseLogPageRejectsInvalidCursor(t *testing.T) {
	cursor := "not-base64!"
	if _, _, _, err := parseLogPage(&model.LogPageInput{Cursor: &cursor}); err == nil {
		t.Fatal("expected invalid cursor to be rejected")
	}
}
