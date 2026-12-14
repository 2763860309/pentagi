package graph

import (
	"database/sql"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"pentagi/pkg/graph/model"
	"time"
)

const (
	defaultLogPageSize = 100
	maxLogPageSize     = 200
)

type logCursor struct {
	CreatedAt time.Time `json:"createdAt"`
	ID        int64     `json:"id"`
}

func parseLogPage(page *model.LogPageInput) (int, sql.NullTime, sql.NullInt64, error) {
	limit := defaultLogPageSize
	if page != nil && page.Limit != nil {
		if *page.Limit <= 0 {
			return 0, sql.NullTime{}, sql.NullInt64{}, fmt.Errorf("log page limit must be greater than zero")
		}
		limit = min(*page.Limit, maxLogPageSize)
	}

	if page == nil || page.Cursor == nil || *page.Cursor == "" {
		return limit, sql.NullTime{}, sql.NullInt64{}, nil
	}

	data, err := base64.RawURLEncoding.DecodeString(*page.Cursor)
	if err != nil {
		return 0, sql.NullTime{}, sql.NullInt64{}, fmt.Errorf("invalid log page cursor: %w", err)
	}

	var cursor logCursor
	if err := json.Unmarshal(data, &cursor); err != nil {
		return 0, sql.NullTime{}, sql.NullInt64{}, fmt.Errorf("invalid log page cursor: %w", err)
	}
	if cursor.CreatedAt.IsZero() || cursor.ID <= 0 {
		return 0, sql.NullTime{}, sql.NullInt64{}, fmt.Errorf("invalid log page cursor values")
	}

	return limit,
		sql.NullTime{Time: cursor.CreatedAt, Valid: true},
		sql.NullInt64{Int64: cursor.ID, Valid: true},
		nil
}

func newLogPageInfo(createdAt sql.NullTime, id int64, hasNextPage bool) (*model.PageInfo, error) {
	info := &model.PageInfo{HasNextPage: hasNextPage}
	if !createdAt.Valid || id <= 0 {
		return info, nil
	}

	data, err := json.Marshal(logCursor{CreatedAt: createdAt.Time, ID: id})
	if err != nil {
		return nil, fmt.Errorf("encode log page cursor: %w", err)
	}
	cursor := base64.RawURLEncoding.EncodeToString(data)
	info.EndCursor = &cursor
	return info, nil
}
