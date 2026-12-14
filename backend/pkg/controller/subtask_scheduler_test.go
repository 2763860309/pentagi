package controller

import (
	"testing"

	"pentagi/pkg/database"
	"pentagi/pkg/tools"

	"github.com/stretchr/testify/require"
)

func TestSelectRunnableSubtasks(t *testing.T) {
	tests := []struct {
		name       string
		subtasks   []database.Subtask
		runningIDs map[int64]struct{}
		limit      int
		wantIDs    []int64
		wantError  string
	}{
		{name: "empty", limit: 3},
		{
			name: "independent roots fill the pool",
			subtasks: []database.Subtask{
				{ID: 1, Status: database.SubtaskStatusCreated, ParallelSafe: true},
				{ID: 2, Status: database.SubtaskStatusCreated, ParallelSafe: true},
				{ID: 3, Status: database.SubtaskStatusCreated, ParallelSafe: true},
			},
			limit:   2,
			wantIDs: []int64{1, 2},
		},
		{
			name: "finished dependencies unlock a node",
			subtasks: []database.Subtask{
				{ID: 1, Status: database.SubtaskStatusFinished, ParallelSafe: true},
				{ID: 2, Status: database.SubtaskStatusCreated, ParallelSafe: true, DependsOn: []int64{1}},
				{ID: 3, Status: database.SubtaskStatusCreated, ParallelSafe: true, DependsOn: []int64{2}},
			},
			limit:   3,
			wantIDs: []int64{2},
		},
		{
			name: "exclusive work runs alone",
			subtasks: []database.Subtask{
				{ID: 1, Status: database.SubtaskStatusCreated, ParallelSafe: false},
				{ID: 2, Status: database.SubtaskStatusCreated, ParallelSafe: true},
			},
			limit:   3,
			wantIDs: []int64{1},
		},
		{
			name: "exclusive work waits for a running safe worker",
			subtasks: []database.Subtask{
				{ID: 1, Status: database.SubtaskStatusRunning, ParallelSafe: true},
				{ID: 2, Status: database.SubtaskStatusCreated, ParallelSafe: false},
				{ID: 3, Status: database.SubtaskStatusCreated, ParallelSafe: true},
			},
			runningIDs: map[int64]struct{}{1: {}},
			limit:      2,
		},
		{
			name: "safe work joins a running safe worker",
			subtasks: []database.Subtask{
				{ID: 1, Status: database.SubtaskStatusRunning, ParallelSafe: true},
				{ID: 2, Status: database.SubtaskStatusCreated, ParallelSafe: true},
			},
			runningIDs: map[int64]struct{}{1: {}},
			limit:      1,
			wantIDs:    []int64{2},
		},
		{
			name: "database running work owned elsewhere pauses scheduling",
			subtasks: []database.Subtask{
				{ID: 1, Status: database.SubtaskStatusRunning, ParallelSafe: true},
				{ID: 2, Status: database.SubtaskStatusCreated, ParallelSafe: true},
			},
			limit:     2,
			wantError: ErrSubtaskLeaseHeld.Error(),
		},
		{
			name: "waiting work is isolated",
			subtasks: []database.Subtask{
				{ID: 1, Status: database.SubtaskStatusWaiting, ParallelSafe: true},
				{ID: 2, Status: database.SubtaskStatusCreated, ParallelSafe: true},
			},
			limit:   2,
			wantIDs: []int64{1},
		},
		{
			name: "failed dependency blocks descendants",
			subtasks: []database.Subtask{
				{ID: 1, Status: database.SubtaskStatusFailed, ParallelSafe: true},
				{ID: 2, Status: database.SubtaskStatusCreated, ParallelSafe: true, DependsOn: []int64{1}},
			},
			limit:     2,
			wantError: "dependency 1 failed",
		},
		{
			name: "cycle is rejected",
			subtasks: []database.Subtask{
				{ID: 1, Status: database.SubtaskStatusCreated, ParallelSafe: true, DependsOn: []int64{2}},
				{ID: 2, Status: database.SubtaskStatusCreated, ParallelSafe: true, DependsOn: []int64{1}},
			},
			limit:     2,
			wantError: "cycle detected",
		},
		{
			name: "missing dependency is rejected",
			subtasks: []database.Subtask{
				{ID: 1, Status: database.SubtaskStatusCreated, ParallelSafe: true, DependsOn: []int64{99}},
			},
			limit:     2,
			wantError: "missing or cross-task dependency 99",
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			selected, err := selectRunnableSubtasks(tt.subtasks, tt.runningIDs, tt.limit)
			if tt.wantError != "" {
				require.ErrorContains(t, err, tt.wantError)
				return
			}
			require.NoError(t, err)
			var gotIDs []int64
			for _, subtask := range selected {
				gotIDs = append(gotIDs, subtask.ID)
			}
			require.Equal(t, tt.wantIDs, gotIDs)
		})
	}
}

func TestResolvePlanDependencies(t *testing.T) {
	t.Run("legacy unsafe node depends on all previous work", func(t *testing.T) {
		got, err := resolvePlanDependencies(tools.SubtaskInfo{ParallelSafe: false}, 2, []int64{10, 20}, 0)
		require.NoError(t, err)
		require.Equal(t, []int64{10, 20}, got)
	})

	t.Run("legacy safe node follows the last exclusive barrier", func(t *testing.T) {
		got, err := resolvePlanDependencies(tools.SubtaskInfo{ParallelSafe: true}, 3, []int64{10, 20, 30}, 20)
		require.NoError(t, err)
		require.Equal(t, []int64{20}, got)
	})

	t.Run("explicit one-based positions map to database IDs", func(t *testing.T) {
		got, err := resolvePlanDependencies(
			tools.SubtaskInfo{ParallelSafe: true, DependsOn: []int64{1, 2, 1}},
			2,
			[]int64{10, 20},
			0,
		)
		require.NoError(t, err)
		require.Equal(t, []int64{10, 20}, got)
	})

	t.Run("forward reference is rejected", func(t *testing.T) {
		_, err := resolvePlanDependencies(
			tools.SubtaskInfo{ParallelSafe: true, DependsOn: []int64{2}},
			1,
			[]int64{10},
			0,
		)
		require.ErrorContains(t, err, "must reference an earlier subtask")
	})
}
