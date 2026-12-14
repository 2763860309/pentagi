# Task/Subtask 依赖调度与 Worker Pool

## 当前执行链

```mermaid
flowchart TD
    A["Task.Run"] --> B["启动固定大小 Worker Pool"]
    B --> C["读取 Task 全部 Subtask"]
    C --> D["校验 depends_on DAG"]
    D --> E{"存在可运行节点?"}
    E -->|"是"| F["投递至空闲 Worker"]
    F --> G["Subtask.Run"]
    G --> H{"执行结果"}
    H -->|"Finished"| Q["停止补发，等待本波 Worker 全部退出"]
    Q --> M
    H -->|"Waiting"| I["取消同池任务并等待退出"]
    I --> J["Task / Flow = Waiting"]
    H -->|"Failed / Error"| K["取消同池任务，持久化 Task=Failed 并传播错误"]
    E -->|"否，仍有 Worker 运行"| L["等待任一 Worker 完成"]
    L --> C
    E -->|"否，池已空闲"| M["RefineSubtasks"]
    M --> N{"产生新计划?"}
    N -->|"是"| C
    N -->|"否"| O["生成 Task Result"]
    O --> P["Task = Finished / Failed"]
```

## 状态机

```mermaid
stateDiagram-v2
    [*] --> Created
    Created --> Ready: "所有 depends_on 均 Finished"
    Created --> Blocked: "依赖仍在 Created/Running/Waiting"
    Blocked --> Ready: "最后一个依赖 Finished"
    Blocked --> DependencyFailed: "任一依赖 Failed / 缺失 / 跨 Task"
    Ready --> Running: "Worker Pool 获得槽位"
    Running --> Finished: "执行成功"
    Running --> Failed: "执行失败"
    Running --> Waiting: "需要用户输入"
    Waiting --> Running: "用户输入后独占恢复"
    DependencyFailed --> [*]: "终止 DAG，Task = Failed"
    Finished --> [*]
    Failed --> [*]
```

## 并发规则

- `depends_on` 保存真实的 Subtask ID；只有全部依赖为 `finished` 才进入 Ready。
- `parallel_safe=true` 的 Ready 节点可进入固定大小 Worker Pool，并发上限由 `MAX_PARALLEL_SUBTASKS` 控制。
- `parallel_safe=false` 与 `waiting` 节点必须独占执行：调度前等待其他 Worker 退出，运行期间不投递新任务。
- Worker Pool 常驻于整个 Task，但以波次静默点调用 Refiner：本波开始完成后停止补发，等待在途 Worker 退出，再重写剩余 DAG。
- 缺失依赖、跨 Task 依赖、自依赖和环都会在执行前失败，不会静默降级为无依赖。
- 初始计划中的 `depends_on` 使用一基位置；写入数据库时转换为真实 ID。
- 旧 Prompt 未提供依赖时启用保守兼容：独占节点依赖此前所有节点，其后的安全节点依赖最近的独占节点。

## 数据库字段

```sql
subtasks.depends_on BIGINT[] NOT NULL DEFAULT '{}'
```

数据库提供禁止自依赖和 NULL 元素的约束，以及 GIN 索引。跨 Task 校验与环检测由调度器完成。
