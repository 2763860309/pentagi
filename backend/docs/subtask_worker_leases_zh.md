# 阶段九：Subtask Worker 数据库租约与崩溃恢复

## 状态机

```mermaid
stateDiagram-v2
    Created --> Running: "原子 Claim(owner, token, expires_at)"
    Waiting --> Running: "用户输入后重新 Claim"
    Running --> Running: "Heartbeat 携带 owner + token 续租"
    Running --> Waiting: "正常暂停并释放租约"
    Running --> Finished: "带 fencing token 完成并释放租约"
    Running --> Failed: "带 fencing token 失败并释放租约"
    Running --> Expired: "超过 lease_expires_at 未续租"
    Expired --> Created: "调度器回收"
    Created --> Running: "新 Worker 使用新 token 领取"
```

## 数据库字段

```sql
subtasks.lease_owner
subtasks.lease_token
subtasks.lease_heartbeat_at
subtasks.lease_expires_at
subtasks.attempt_count
```

迁移文件：`20260805_120000_subtask_worker_leases.sql`。

## 执行保证

- Claim 是带状态条件的单条原子 `UPDATE ... RETURNING`；并发 Worker 只有一个成功；
- 每次 Claim 生成新的 UUID fencing token；
- Heartbeat 只有 owner、token、状态和有效期全部匹配时才能续租；
- `waiting`、`finished`、`failed` 状态只能由当前 token 写入；
- 失去租约的旧进程会取消当前 Agent context，且不能覆盖新 Worker 的状态；
- 调度器只回收已经过期或历史遗留的无租约 `running` 行；
- 检测到其他 Worker 的有效租约时，本地 Worker Pool 等待并轮询，不会错误进入 Refiner；
- 部署迁移时，旧版本遗留且没有 owner 的 `running` 行会一次性回到 `created`，消息链仍被保留并在重跑前执行一致性检查。

## 参数

```env
SUBTASK_LEASE_DURATION_SECONDS=90
SUBTASK_LEASE_HEARTBEAT_SECONDS=30
```

运行时会确保租约至少 30 秒、心跳至少 5 秒且不超过租约的一半。

## 验收

```powershell
& .\scripts\phase4-generate-test.ps1
```

成功标志：

```text
Code generation and Phase 4/5/6/7/8/9 backend checks completed.
```
