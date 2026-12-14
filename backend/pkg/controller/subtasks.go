package controller

import (
	"context"
	"errors"
	"fmt"
	"sort"
	"sync"

	"pentagi/pkg/database"
	"pentagi/pkg/tools"
)

type NewSubtaskInfo struct {
	Title       string
	Description string
}

type SubtaskController interface {
	LoadSubtasks(ctx context.Context, taskID int64, updater TaskUpdater) error
	GenerateSubtasks(ctx context.Context) error
	RefineSubtasks(ctx context.Context) error
	PopSubtask(ctx context.Context, updater TaskUpdater) (SubtaskWorker, error)
	PopSubtaskBatch(ctx context.Context, updater TaskUpdater, limit int) ([]SubtaskWorker, error)
	PopRunnableSubtasks(ctx context.Context, updater TaskUpdater, runningIDs map[int64]struct{}, limit int) ([]SubtaskWorker, error)
	ListSubtasks(ctx context.Context) []SubtaskWorker
	GetSubtask(ctx context.Context, subtaskID int64) (SubtaskWorker, error)
}

type subtaskController struct {
	mx       *sync.Mutex
	taskCtx  *TaskContext
	subtasks map[int64]SubtaskWorker
}

func NewSubtaskController(taskCtx *TaskContext) SubtaskController {
	return &subtaskController{
		mx:       &sync.Mutex{},
		taskCtx:  taskCtx,
		subtasks: make(map[int64]SubtaskWorker),
	}
}

func (stc *subtaskController) LoadSubtasks(ctx context.Context, taskID int64, updater TaskUpdater) error {
	stc.mx.Lock()
	defer stc.mx.Unlock()
	if _, err := stc.taskCtx.DB.RequeueExpiredSubtaskLeases(ctx, taskID); err != nil {
		return fmt.Errorf("failed to recover expired subtask leases for task %d: %w", taskID, err)
	}

	subtasks, err := stc.taskCtx.DB.GetTaskSubtasks(ctx, taskID)
	if err != nil {
		return fmt.Errorf("failed to get subtasks for task %d: %w", taskID, err)
	}

	if len(subtasks) == 0 {
		return fmt.Errorf("no subtasks found for task %d: %w", taskID, ErrNothingToLoad)
	}

	for _, subtask := range subtasks {
		st, err := LoadSubtaskWorker(ctx, subtask, stc.taskCtx, updater)
		if err != nil {
			if errors.Is(err, ErrNothingToLoad) || errors.Is(err, ErrSubtaskLeaseHeld) {
				continue
			}

			return fmt.Errorf("failed to create subtask worker: %w", err)
		}

		stc.subtasks[subtask.ID] = st
	}

	return nil
}

func (stc *subtaskController) GenerateSubtasks(ctx context.Context) error {
	plan, err := stc.taskCtx.Provider.GenerateSubtasks(ctx, stc.taskCtx.TaskID)
	if err != nil {
		return fmt.Errorf("failed to generate subtasks for task %d: %w", stc.taskCtx.TaskID, err)
	}

	if len(plan) == 0 {
		return fmt.Errorf("no subtasks generated for task %d", stc.taskCtx.TaskID)
	}

	return stc.createSubtasksFromPlan(ctx, plan)
}

func (stc *subtaskController) RefineSubtasks(ctx context.Context) error {
	subtasks, err := stc.taskCtx.DB.GetTaskSubtasks(ctx, stc.taskCtx.TaskID)
	if err != nil {
		return fmt.Errorf("failed to get task %d subtasks: %w", stc.taskCtx.TaskID, err)
	}

	plan, err := stc.taskCtx.Provider.RefineSubtasks(ctx, stc.taskCtx.TaskID)
	if err != nil {
		return fmt.Errorf("failed to refine subtasks for task %d: %w", stc.taskCtx.TaskID, err)
	}

	if len(plan) == 0 {
		return nil // no subtasks refined
	}

	subtaskIDs := make([]int64, 0, len(subtasks))
	for _, subtask := range subtasks {
		if subtask.Status == database.SubtaskStatusCreated {
			subtaskIDs = append(subtaskIDs, subtask.ID)
		}
	}

	err = stc.taskCtx.DB.DeleteSubtasks(ctx, subtaskIDs)
	if err != nil {
		return fmt.Errorf("failed to delete subtasks for task %d: %w", stc.taskCtx.TaskID, err)
	}

	return stc.createSubtasksFromPlan(ctx, plan)
}

func (stc *subtaskController) createSubtasksFromPlan(ctx context.Context, plan []tools.SubtaskInfo) error {
	createdIDs := make([]int64, 0, len(plan))
	var lastExclusiveID int64

	for index, info := range plan {
		dependsOn, err := resolvePlanDependencies(info, index, createdIDs, lastExclusiveID)
		if err != nil {
			return fmt.Errorf("invalid dependencies for subtask %d: %w", index+1, err)
		}

		created, err := stc.taskCtx.DB.CreateSubtask(ctx, database.CreateSubtaskParams{
			Status:       database.SubtaskStatusCreated,
			TaskID:       stc.taskCtx.TaskID,
			Title:        info.Title,
			Description:  info.Description,
			ParallelSafe: info.ParallelSafe,
			DependsOn:    dependsOn,
		})
		if err != nil {
			return fmt.Errorf("failed to create subtask for task %d: %w", stc.taskCtx.TaskID, err)
		}
		createdIDs = append(createdIDs, created.ID)
		if !info.ParallelSafe {
			lastExclusiveID = created.ID
		}
	}

	return nil
}

func resolvePlanDependencies(info tools.SubtaskInfo, index int, createdIDs []int64, lastExclusiveID int64) ([]int64, error) {
	if info.DependsOn == nil {
		if !info.ParallelSafe {
			return append([]int64(nil), createdIDs...), nil
		}
		if lastExclusiveID != 0 {
			return []int64{lastExclusiveID}, nil
		}
		return []int64{}, nil
	}

	dependsOn := make([]int64, 0, len(info.DependsOn))
	seen := make(map[int64]struct{}, len(info.DependsOn))
	for _, position := range info.DependsOn {
		if position < 1 || position > int64(index) {
			return nil, fmt.Errorf("dependency position %d must reference an earlier subtask", position)
		}
		id := createdIDs[position-1]
		if _, ok := seen[id]; ok {
			continue
		}
		seen[id] = struct{}{}
		dependsOn = append(dependsOn, id)
	}
	return dependsOn, nil
}

func (stc *subtaskController) PopSubtask(ctx context.Context, updater TaskUpdater) (SubtaskWorker, error) {
	batch, err := stc.PopSubtaskBatch(ctx, updater, 1)
	if err != nil || len(batch) == 0 {
		return nil, err
	}
	return batch[0], nil
}

func (stc *subtaskController) PopSubtaskBatch(
	ctx context.Context,
	updater TaskUpdater,
	limit int,
) ([]SubtaskWorker, error) {
	stc.mx.Lock()
	defer stc.mx.Unlock()

	return stc.popRunnableSubtasksLocked(ctx, updater, nil, limit)
}

func (stc *subtaskController) PopRunnableSubtasks(
	ctx context.Context,
	updater TaskUpdater,
	runningIDs map[int64]struct{},
	limit int,
) ([]SubtaskWorker, error) {
	stc.mx.Lock()
	defer stc.mx.Unlock()
	return stc.popRunnableSubtasksLocked(ctx, updater, runningIDs, limit)
}

func (stc *subtaskController) popRunnableSubtasksLocked(
	ctx context.Context,
	updater TaskUpdater,
	runningIDs map[int64]struct{},
	limit int,
) ([]SubtaskWorker, error) {
	if _, err := stc.taskCtx.DB.RequeueExpiredSubtaskLeases(ctx, stc.taskCtx.TaskID); err != nil {
		return nil, fmt.Errorf("failed to recover expired subtask leases: %w", err)
	}
	subtasks, err := stc.taskCtx.DB.GetTaskSubtasks(ctx, stc.taskCtx.TaskID)
	if err != nil {
		return nil, fmt.Errorf("failed to get task subtasks: %w", err)
	}

	selected, err := selectRunnableSubtasks(subtasks, runningIDs, limit)
	if err != nil {
		return nil, err
	}
	workers := make([]SubtaskWorker, 0, len(selected))
	leaseConflict := false
	for _, stdb := range selected {
		st, ok := stc.subtasks[stdb.ID]
		if !ok {
			st, err = NewSubtaskWorker(
				ctx, stc.taskCtx, stdb.ID, stdb.Title, stdb.Description, stdb.ParallelSafe, updater,
			)
			if err != nil {
				if errors.Is(err, ErrSubtaskLeaseHeld) {
					leaseConflict = true
					continue
				}
				return nil, fmt.Errorf("failed to create subtask worker: %w", err)
			}
			stc.subtasks[stdb.ID] = st
		} else if err := st.ClaimLease(ctx); err != nil {
			if errors.Is(err, ErrSubtaskLeaseHeld) {
				leaseConflict = true
				continue
			}
			return nil, err
		}
		workers = append(workers, st)
	}
	if len(workers) == 0 && leaseConflict {
		return nil, ErrSubtaskLeaseHeld
	}

	return workers, nil
}

func selectRunnableSubtasks(
	subtasks []database.Subtask,
	runningIDs map[int64]struct{},
	limit int,
) ([]database.Subtask, error) {
	if len(subtasks) == 0 {
		return nil, nil
	}
	if limit < 1 {
		limit = 1
	}
	if err := validateSubtaskGraph(subtasks); err != nil {
		return nil, err
	}
	for _, subtask := range subtasks {
		if subtask.Status != database.SubtaskStatusRunning {
			continue
		}
		if _, local := runningIDs[subtask.ID]; !local {
			return nil, ErrSubtaskLeaseHeld
		}
	}

	byID := make(map[int64]database.Subtask, len(subtasks))
	for _, subtask := range subtasks {
		byID[subtask.ID] = subtask
	}
	for id := range runningIDs {
		if running, ok := byID[id]; ok && (!running.ParallelSafe || running.Status == database.SubtaskStatusWaiting) {
			return nil, nil
		}
	}

	sort.Slice(subtasks, func(i, j int) bool { return subtasks[i].ID < subtasks[j].ID })
	selected := make([]database.Subtask, 0, limit)
	plannedCount := 0
	for _, subtask := range subtasks {
		if subtask.Status != database.SubtaskStatusCreated && subtask.Status != database.SubtaskStatusWaiting {
			continue
		}
		plannedCount++
		if _, running := runningIDs[subtask.ID]; running {
			continue
		}

		ready := true
		for _, dependencyID := range subtask.DependsOn {
			dependency := byID[dependencyID]
			if dependency.Status == database.SubtaskStatusFailed {
				return nil, fmt.Errorf("subtask %d dependency %d failed", subtask.ID, dependencyID)
			}
			if dependency.Status != database.SubtaskStatusFinished {
				ready = false
				break
			}
		}
		if !ready {
			continue
		}

		exclusive := subtask.Status == database.SubtaskStatusWaiting || !subtask.ParallelSafe
		if exclusive {
			if len(runningIDs) == 0 && len(selected) == 0 {
				return []database.Subtask{subtask}, nil
			}
			break
		}
		selected = append(selected, subtask)
		if len(selected) >= limit {
			break
		}
	}

	if plannedCount > len(runningIDs) && len(runningIDs) == 0 && len(selected) == 0 {
		return nil, fmt.Errorf("subtask dependency graph has no runnable node")
	}
	return selected, nil
}

func validateSubtaskGraph(subtasks []database.Subtask) error {
	byID := make(map[int64]database.Subtask, len(subtasks))
	for _, subtask := range subtasks {
		byID[subtask.ID] = subtask
	}
	state := make(map[int64]uint8, len(subtasks))
	var visit func(int64) error
	visit = func(id int64) error {
		if state[id] == 1 {
			return fmt.Errorf("subtask dependency cycle detected at %d", id)
		}
		if state[id] == 2 {
			return nil
		}
		state[id] = 1
		for _, dependencyID := range byID[id].DependsOn {
			if dependencyID == id {
				return fmt.Errorf("subtask %d depends on itself", id)
			}
			if _, ok := byID[dependencyID]; !ok {
				return fmt.Errorf("subtask %d has missing or cross-task dependency %d", id, dependencyID)
			}
			if err := visit(dependencyID); err != nil {
				return err
			}
		}
		state[id] = 2
		return nil
	}
	for id := range byID {
		if err := visit(id); err != nil {
			return err
		}
	}
	return nil
}

func (stc *subtaskController) ListSubtasks(ctx context.Context) []SubtaskWorker {
	stc.mx.Lock()
	defer stc.mx.Unlock()

	subtasks := make([]SubtaskWorker, 0)
	for _, subtask := range stc.subtasks {
		subtasks = append(subtasks, subtask)
	}

	sort.Slice(subtasks, func(i, j int) bool {
		return subtasks[i].GetSubtaskID() < subtasks[j].GetSubtaskID()
	})

	return subtasks
}

func (stc *subtaskController) GetSubtask(ctx context.Context, subtaskID int64) (SubtaskWorker, error) {
	stc.mx.Lock()
	defer stc.mx.Unlock()

	subtask, ok := stc.subtasks[subtaskID]
	if !ok {
		return nil, fmt.Errorf("subtask not found")
	}

	return subtask, nil
}
