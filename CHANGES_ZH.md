# 本地改造说明（相对上游 PentAGI）

本仓库是 [vxcontrol/pentagi](https://github.com/vxcontrol/pentagi) 的二次开发分支。
上游提供完整平台（Go 后端 + React 前端 + PostgreSQL/pgvector + Docker 工具容器 + 多模型 Provider）；
**本分支的全部改动集中在 Agent 编排与长任务可靠性**，不涉及攻击能力增强。

- 上游基线：`main` 分支（保留上游完整提交历史）
- 本地改造：`master` 分支，单一导入提交 `019c092`，tag `v1-local-zh`
- 许可证：上游 MIT + EULA，见 `LICENSE` / `NOTICE` / `EULA.md`

> 与上游 `main` 直接 compare 时会出现约 114 个文件的差异。这是因为本地快照取自较早的上游版本，
> 差异中混有少量"上游后来修改、本分支未跟进"的反向内容。**以本文档列出的改动为准。**

---

## 1. 要解决的四个问题

| # | 现象 | 根因 |
|---|------|------|
| 1 | Flow 运行久了，日志页卡死 | 单次 GraphQL 查询取回该 Flow 的全部日志 |
| 2 | Task 内子任务只能串行 | 调度器没有"可并行"语义，也无法表达依赖 |
| 3 | Tool Call 参数格式错误时，要再调一次模型修 | 纠错走的是"再问模型"，成本与延迟双高 |
| 4 | 长对话不断膨胀，最终超出上下文窗口 | 历史记录只追加、无预算、无增量摘要 |
| 5 | Worker 崩溃或重启后，子任务可能重复执行或永久卡住 | 执行状态只存在内存里，无跨进程互斥 |

---

## 2. 改动清单

### 2.1 日志游标分页

- **实现**：`(created_at, id)` 复合游标，base64url 编码后随 `PageInfo.endCursor` 下发；默认每页 100 条、上限 200。
- **代码**：`backend/pkg/graph/log_pagination.go:12`（页大小常量）、`:17`（游标结构）、`:22`（解析与校验）
- **索引**：`backend/migrations/sql/20260801_170000_flow_log_cursor_indexes.sql` —— 对 `msglogs / termlogs / agentlogs / searchlogs / vecstorelogs / toolcalls` 各建 `(flow_id, created_at DESC, id DESC)`。
- **为什么用复合游标**：只用 `created_at` 会在同一毫秒多条记录时漏行或重复；加上 `id` 才有全序。

### 2.2 执行遥测表

- **实现**：新增 `task_execution_telemetry` / `subtask_execution_telemetry` / `msgchain_execution_telemetry`，记录开始/结束时间、状态、耗时；任务级表额外记录 `parallel_batch_count`、`max_parallel_subtasks`。
- **代码**：`backend/migrations/sql/20260802_120000_execution_telemetry.sql`

### 2.3 子任务并发调度（`parallel_safe`）

- **实现**：Subtask 增加 `parallel_safe` 布尔标记。调度器只挑"依赖已满足、未被占用、且不冲突"的任务；标记为非并行的任务构成**互斥屏障**——它运行时其他任务必须等待。
- **代码**：`backend/pkg/controller/subtasks.go:256`（`selectRunnableSubtasks`）、`:316`（屏障判定）
- **模型侧契约**：`backend/pkg/tools/args.go:39` 里对该字段的 jsonschema 描述明确要求模型"仅在确定不与相邻子任务共享文件、终端、凭据或目标状态时才置 true，不确定就置 false"。
- **配置**：`MAX_PARALLEL_SUBTASKS`，默认 3（`backend/pkg/config/config.go:229`）

### 2.4 子任务依赖图

- **实现**：`depends_on BIGINT[]` + GIN 索引。模型输出用**从 1 开始的计划位置**引用前序子任务，落库时转换为真实 ID。
- **代码**：`backend/pkg/controller/subtasks.go:149`（`resolvePlanDependencies`，含越界与去重校验）、`:335`（`validateSubtaskGraph`，DFS 查环 + 自依赖 + 跨任务依赖）
- **迁移**：`backend/migrations/sql/20260804_120000_subtask_dependencies.sql`
- **依赖失败的处理**：任一依赖处于 `failed` 时直接报错，不再静默跳过（`:304`）。

### 2.5 确定性的 Tool Call 修复

- **实现**：模型给出的工具参数校验失败时，先在本地做确定性修复（补全 JSON、纠正可推导字段），修复成功就继续执行；只有无法可靠修复时才回退到调用模型。
- **代码**：`backend/pkg/providers/tool_call_repair.go:44`（`isLikelyToolArgumentError`，按错误文本特征判定是否值得修复）、`:19`（把修复后的参数同时写回 `funcCalls` 与消息链，保证两处一致）
- **记录**：每次修复都写入 Langfuse metadata（`recordToolCallRepair`），便于统计"省下的模型调用次数"。
- **测试**：`backend/pkg/providers/tool_call_repair_test.go`

### 2.6 增量摘要与上下文预算

- **实现**：近期消息保留原文；较早历史按区段摘要，且**只对新增部分增量摘要**；问答区独立预算并保留关键事实；每个区段有字节上限，超限时优先压缩更旧、更冗余的部分。
- **代码**：`backend/pkg/csum/chain_summary.go`；测试见 `chain_summary_incremental_test.go`、`chain_summary_split_test.go`、`chain_summary_e2e_test.go`
- **配置**（`backend/pkg/config/config.go:78`）：`SUMMARIZER_LAST_SEC_BYTES=51200`、`SUMMARIZER_MAX_BP_BYTES=16384`、`SUMMARIZER_MAX_QA_SECTIONS=10`、`SUMMARIZER_MAX_QA_BYTES=65536`、`SUMMARIZER_MAX_SUMMARY_BYTES=16384`、`SUMMARIZER_KEEP_QA_SECTIONS=1`；Assistant 侧对应 `ASSISTANT_SUMMARIZER_*`（`:187`）。

### 2.7 Worker 数据库租约与崩溃恢复

- **实现**：Subtask 的"正在执行"改为数据库租约，含 owner、fencing token、心跳时间、过期时间、尝试次数。
  - `Claim` 是带状态条件的单条原子 `UPDATE ... RETURNING`，并发 Worker 只有一个能成功；
  - 每次 Claim 生成新 UUID token，`waiting / finished / failed` 状态**必须携带当前 token** 才能写入，旧 Worker 醒来也覆盖不了新结果；
  - 心跳只有 owner + token + 状态 + 有效期全部匹配才续租；
  - 过期租约由 `RequeueExpiredSubtaskLeases` 回收，`running` 行回到 `created`；
  - 检测到其他 Worker 的有效租约时，本地 Worker Pool 等待轮询，不会误入 Refiner。
- **代码**：`backend/pkg/controller/subtask.go:20`（`ErrSubtaskLeaseHeld` / `ErrSubtaskLeaseLost`）、`:272`（`ClaimLease`，含续租分支）
- **迁移**：`backend/migrations/sql/20260805_120000_subtask_worker_leases.sql` —— 除 5 个字段外，还有一致性 CHECK 约束和 `(lease_expires_at, task_id) WHERE status='running'` 部分索引；升级时把无 owner 的遗留 `running` 行一次性退回 `created`。
- **配置**：`SUBTASK_LEASE_DURATION_SECONDS=90`、`SUBTASK_LEASE_HEARTBEAT_SECONDS=30`，运行时强制租约 ≥30s、心跳 ≥5s 且不超过租约一半。
- **测试**：`backend/pkg/controller/subtask_scheduler_test.go`

---

## 3. 已验证的内容

在 Windows + Docker Desktop 环境实际构建并运行（2026-12-14）：

| 项 | 结果 |
|---|---|
| 前端构建 | `tsc && vite build` 通过，5441 模块，12.45s |
| 后端编译 | `golang:1.24` 容器内交叉编译，产物 108,289,447 字节 |
| 镜像 | `pentagi-local:zh` 重建成功 |
| 迁移 | 启动日志 `goose: current version: 20260805` |
| 数据库 | `subtasks` 表存在 `lease_owner / lease_token / lease_heartbeat_at / lease_expires_at / attempt_count` |
| 服务 | `https://127.0.0.1:8443` 返回 200 |

复现命令：

```powershell
cd frontend; npm run build; cd ..
& .\scripts\build-local-offline.ps1
docker compose up -d --force-recreate pentagi
```

---

## 4. 已知边界（未解决）

1. **Task 级尚无租约**：Subtask 有分布式保护，但 Task 的 Refiner 与最终汇总仍未加同类机制。
2. **工具调用非幂等**：租约防的是"旧 Worker 写回"，防不了工具已对外产生副作用后的重复执行。需要幂等键、执行记录、退避重试与死信队列。
3. **`waiting` 状态语义偏宽**：等待用户输入、等待重试、阻塞、取消目前混在一个状态里。
4. **缺少故障演练**：杀 Worker、断数据库、双实例抢占、租约过期、大日志压测都还没做。
5. **没有量化指标**：并发带来的墙钟时间收益、日志接口响应体缩减、上下文压缩前后的 token 数，目前都只有定性描述，没有 before/after 数据。这是下一步要补的第一件事。
6. **安全策略层薄弱**：目标 allowlist、危险动作人工审批、出网限制、工具速率限制都还没有。

---

## 5. 合规与用途

仅用于对自己拥有或已获书面授权的目标开展安全测试。篡改授权范围、把平台暴露到公网、或用于未授权扫描均与本仓库无关。
上游 MIT 许可证允许修改与再分发，使用前请一并阅读 `EULA.md` 与 `NOTICE`（集成组件含 AGPL 条款）。
