# PentAGI 本地魔改版完整说明报告

> 面向对象：第一次接触 Agent、Docker、GraphQL 或渗透测试平台的读者。  
> 依据：本机 `pentagi-main` 源码、Docker Compose 配置和本次阶段一至阶段九的改造文件。  
> 阅读原则：本报告解释系统怎样工作，但不替代授权、法律合规和人工判断。仅可对自己拥有或已获书面授权的目标使用。

## 1. 一句话说明

PentAGI 是一个部署在自己电脑或服务器上的“AI 辅助安全测试工作台”。你向它说明一个**已授权**的测试目标和范围；它会调用大语言模型来规划工作，把大任务拆成小任务，在隔离容器中使用浏览、搜索、终端和安全工具，保存过程证据，最后生成报告。

它不是“输入网址就自动黑进去”的万能软件，也不是攻击模拟（BAS）产品。它更像一支由 AI 协助、但仍需要人负责范围、验证结论和风险决策的安全测试团队。

本地魔改的目标不是增加攻击能力，而是解决原版的工程问题：日志过大导致浏览器卡死、子任务串行、工具调用纠错浪费模型额度、长对话不断膨胀，以及 Worker 异常后任务可能卡住。

## 2. 最重要的词，先用人话讲清楚

| 名词 | 人话解释 | 在 PentAGI 中的作用 |
| --- | --- | --- |
| Flow（流程） | 一次完整项目或一次测试委托 | 例如“对已授权的测试站点做 Web 安全评估” |
| Task（任务） | Flow 中的一项大工作 | 例如“收集资产并评估暴露面” |
| Subtask（子任务） | 能被独立执行的小步骤 | 例如“检查某个服务的公开版本信息” |
| Agent（智能体） | 使用模型、提示词和工具完成工作的执行者 | 负责思考、调用工具、解释结果 |
| Provider（模型提供方） | LLM 或 Embedding 服务的适配器 | OpenAI、Ollama、DeepSeek、Gemini、Qwen 等 |
| Tool（工具） | Agent 可以调用的具体能力 | 终端、浏览器、搜索、文件、Docker 中的工具等 |
| Message Chain（消息链） | 某位 Agent 的连续对话记录 | 让 Agent 知道自己之前看过什么、做过什么 |
| RAG / 向量检索 | 先从资料库找相关片段，再交给模型阅读 | 降低“靠记忆瞎猜”的比例 |
| pgvector | PostgreSQL 的向量检索扩展 | 保存文本向量，用于相似内容检索 |
| GraphQL | 前端向后端按需取数据的接口语言 | 页面加载 Flow、日志、设置和订阅事件 |
| Worker（工作者） | 真正执行子任务的后台执行单元 | 可并行处理多个可独立的 Subtask |
| Lease（租约） | Worker 对一个任务的短期“合法使用权” | 防止多个进程同时完成同一任务 |

## 3. 它能做什么，不能做什么

### 已覆盖的能力

1. 创建、保存、继续和查看安全测试 Flow。
2. 使用多家云模型、本地 Ollama 或 OpenAI 兼容接口。
3. 调用网页抓取/浏览、搜索引擎、终端和容器化工具。
4. 管理提示词、模型 Provider、知识库、资源文件、模板和 API Token。
5. 保存消息、终端输出、搜索结果、工具调用和向量检索记录。
6. 在网页中查看报告，并导出 Markdown 或 PDF。
7. 可选接入 Langfuse、OpenTelemetry、Grafana、VictoriaMetrics、Jaeger、Loki，以及 Graphiti/Neo4j 知识图谱。

### 明确边界

1. 工具和模型都可能误判；报告不是漏洞成立的证明。
2. Agent 可能重复、遗漏、误解范围，或受到网页内容中的提示注入影响。
3. 容器隔离降低风险，但挂载 Docker Socket 后，PentAGI 对宿主 Docker 有很高权限，不能把它当成普通网页应用随便暴露到公网。
4. 代码不应被用于未授权扫描、入侵、破坏、绕过控制或数据窃取。

## 4. 系统由哪些部分组成

```mermaid
flowchart LR
    U["用户浏览器"] -->|"HTTPS / GraphQL"| P["PentAGI 服务\nGo 后端 + React 前端"]
    P --> DB[("PostgreSQL + pgvector\n数据、日志、向量")]
    P --> LLM["模型 Provider\n云端或本地 LLM"]
    P --> S["Scraper\n隔离浏览器/抓取器"]
    P --> D["Docker 工具容器\n在授权范围内执行工具"]
    P --> SE["搜索服务\n可选"]
    P -.可选遥测.-> O["Grafana / Langfuse / OTEL"]
    P -.可选知识图谱.-> G["Graphiti / Neo4j"]
```

### 4.1 浏览器中的前端

位置：`frontend/`

前端使用 React、TypeScript、Vite、Apollo Client 和 Tailwind 类样式体系。它的工作不是直接跑安全工具，而是提供操作台：

| 页面类别 | 主要用途 |
| --- | --- |
| 登录 | 使用本地账号密码、OAuth 或会话登录 |
| Flow 列表/新建/详情 | 创建项目、下达任务、观察执行状态 |
| Flow Report | 阅读结果，复制或导出 Markdown/PDF |
| Dashboard | 看总览、分析和运行数据 |
| Provider 设置 | 配置模型地址、模型名和密钥 |
| Prompt 设置 | 调整 Agent 的角色、限制和输出风格 |
| Knowledge | 管理可检索知识资料 |
| Resources | 管理 Flow 可使用的文件资源 |
| Templates | 保存可重复使用的流程模板 |
| API Tokens | 创建用于自动化访问的令牌 |

前端通过 GraphQL 查询、Mutation 和订阅与后端通信。订阅相当于“后端有新消息时主动推给页面”，所以终端与日志无需不停整页刷新。

### 4.2 Go 后端

位置：`backend/`

后端是整个系统的调度中心。启动文件是 `backend/cmd/pentagi/main.go`，它依次完成：读取环境变量、初始化日志与遥测、连接 PostgreSQL、执行数据库迁移、创建 Docker 客户端、加载模型 Provider、恢复未完成 Flow、启动 HTTP/HTTPS 与 GraphQL 服务。

后端主要目录如下：

| 目录 | 普通人理解 | 技术职责 |
| --- | --- | --- |
| `pkg/controller` | 项目经理 | 管理 Flow、Task、Subtask、Assistant 的生命周期和调度 |
| `pkg/providers` | 模型翻译官 | 把不同模型厂商的 API 统一成同一种调用方式 |
| `pkg/tools` | 工具箱管理员 | 定义 Agent 能使用的工具、参数和结果格式 |
| `pkg/docker` | 容器管理员 | 创建、选择、连接和管理工具容器 |
| `pkg/database` | 资料管理员 | 数据库连接、查询、模型与转换逻辑 |
| `pkg/graph` | API 接待员 | GraphQL schema、resolver、订阅 |
| `pkg/server` | Web 服务器 | 路由、认证、静态文件、CORS 与 HTTP 服务 |
| `pkg/terminal` | 终端适配层 | 处理命令交互和终端日志 |
| `pkg/flowfiles` | 项目文件柜 | 保存和读取 Flow 相关文件 |
| `pkg/resources` | 共享资源库 | 用户资源与资源权限 |
| `pkg/observability` | 运行记录员 | 日志、指标、Trace、Langfuse 等 |
| `pkg/graphiti` | 知识图谱连接器 | 可选连接 Graphiti/Neo4j |
| `migrations` | 数据库升级说明书 | 每次软件升级时安全地调整表结构 |
| `sqlc` | SQL 代码生成源 | 用 SQL 生成类型安全的 Go 数据库方法 |
| `gqlgen` | GraphQL 代码生成配置 | 依据 schema 生成 GraphQL 粘合代码 |

### 4.3 PostgreSQL + pgvector

默认服务名是 `pgvector`，数据存在 Docker Volume `pentagi-postgres-data` 中。它既是常规业务数据库，也是向量数据库。

它保存的不是“只有账号和任务”，还包括：Flow、Task、Subtask、消息链、消息日志、终端日志、Agent 日志、搜索日志、工具调用、截图、Provider 配置、Prompt、知识条目、API Token、用户偏好、执行遥测等。

`pgvector` 的作用可以这样理解：普通数据库擅长找“标题完全等于 X”的内容；向量数据库擅长找“意思和 X 相近”的内容。Agent 可以把已验证的重要信息重新找回来，而无需把所有历史记录一次塞进模型。

### 4.4 Scraper 与工具容器

`scraper` 是单独的浏览/抓取服务，默认监听本机 `9443`。PentAGI 自身还会通过 Docker Socket 管理工具容器，用来运行某些终端或安全工具。

这使得“网页 UI 进程”和“工具执行环境”分开，便于管理镜像、网络和工作目录；但 Docker Socket 是高权限接口，因此这是本项目最需要谨慎对待的部分之一。

### 4.5 可选扩展栈

| Compose 文件 | 用途 | 是否启动必需 |
| --- | --- | --- |
| `docker-compose.yml` | PentAGI、PostgreSQL、Scraper、Postgres Exporter | 是 |
| `docker-compose-observability.yml` | Grafana、指标、日志、Trace 组件 | 否 |
| `docker-compose-langfuse.yml` | LLM 调用观测、成本和链路分析 | 否 |
| `docker-compose-graphiti.yml` | Graphiti + Neo4j 知识图谱 | 否 |

## 5. 一次 Flow 从创建到报告的全过程

```mermaid
sequenceDiagram
    participant User as 用户
    participant UI as 网页前端
    participant API as PentAGI 后端
    participant DB as PostgreSQL
    participant LLM as 大模型
    participant Tool as 浏览/搜索/容器工具

    User->>UI: 创建授权范围内的 Flow
    UI->>API: GraphQL Mutation
    API->>DB: 保存 Flow、Task、Prompt、消息链
    API->>LLM: 生成或细化任务计划
    API->>DB: 保存 Task / Subtask
    loop 每个可执行 Subtask
        API->>DB: 领取租约、记录状态
        API->>LLM: 请求下一步与工具调用
        API->>Tool: 执行允许的工具动作
        Tool-->>API: 返回结果
        API->>DB: 保存日志、结果、证据与向量
        API-->>UI: 通过订阅推送进度
    end
    API->>LLM: 汇总已验证结果
    API->>DB: 保存最终报告
    API-->>UI: 展示并可导出报告
```

细分说明：

1. **创建 Flow**：用户描述目标、范围、目的和约束。好的范围应包括允许的域名/IP、时间窗口、禁止的动作和联系人。
2. **建立 Task**：系统把大工作变成可以管理的工作单元；Task 是“做什么”，不是命令本身。
3. **生成 Subtask**：模型将 Task 继续拆细。魔改版可记录依赖关系，例如“先收集公开信息，再分析对应服务”。
4. **领取与执行**：Worker 从数据库领取一个可运行的 Subtask，建立或恢复 Agent 消息链，调用模型和工具。
5. **记录证据**：命令文本、命令输出、搜索结果、模型思考/消息、工具调用和时间信息都会写入数据库。
6. **用户介入**：若 Agent 调用 `ask` 或进入等待状态，用户可以补充信息；Assistant 页面也可对运行中的 Flow 提供引导。
7. **汇总**：完成的 Subtask 结果被汇总为 Task 结果，最终再形成 Flow 报告。
8. **复盘**：用户在报告与日志页面验证证据，删除误报、补充人工结论，再导出成果。

## 6. Agent 到底如何“思考”和“用工具”

Agent 并不是一个独立神秘程序。它通常是下面几样东西的组合：

1. **系统提示词**：规定角色、边界、输出格式和工具使用规则。
2. **当前上下文**：任务说明、近期消息、相关资料、之前的工具结果。
3. **模型 Provider**：把上下文送往你选择的模型，再取得模型回复。
4. **工具定义**：告诉模型有哪些工具、每个工具接受什么参数。
5. **执行循环**：模型要调用工具时，后端执行工具，把结果写回消息链；模型再根据结果决定下一步。
6. **停止条件**：任务完成、等待用户、工具次数达到限制、出现错误或被取消。

原版对格式不正确的 Tool Call 有时会再启动一个“纠错 Agent”。本地魔改后优先做确定性本地修复：例如补齐能确定的 JSON 格式、修正常见字段问题；只有无法可靠修复时才考虑额外模型调用。这样降低 Token 消耗，也减少“为了修一个括号再问一次模型”的延迟。

**重要提醒**：工具结果和网页内容也可能包含诱导性文本。不要把模型输出当作指令授权；范围控制与危险操作确认必须由人和策略层负责。

## 7. 记忆、RAG 和上下文预算

长链任务常见问题是：每轮都把全部历史对话、终端输出和网页正文送给模型。这样会越来越慢、越来越贵，最后超过上下文窗口。

本地魔改增加了“增量式记忆压缩与上下文预算器”：

1. 近期、尚未被总结的消息优先保留原文。
2. 较早历史按区段做摘要，而不是反复从头总结。
3. 问答/事实区保存关键发现，避免摘要把重要端口、版本、证据链接等抹掉。
4. 为不同区段设置字节预算，超过预算时优先压缩较旧且冗余的部分。
5. 相关知识可经 pgvector 检索后补充进当前上下文。

这不是“永久记住一切”。它的目标是：在有限模型上下文中，让当前任务保留最有价值的事实和最近动作。实际效果仍取决于模型质量、提示词和资料质量。

## 8. 并发调度、依赖关系和租约：本地魔改的核心

### 8.1 为什么原版串行会慢

假设一个 Task 有“查公开资料、整理服务、阅读文档”三件互不依赖的事。串行执行时，后两件必须等前一件结束；但它们理论上可以并行。原版 Subtask 执行链对这一点支持不足，导致总时间接近所有任务耗时之和。

### 8.2 现在怎样并发

每个 Subtask 可以有：

- `parallel_safe`：是否允许和其他任务同时执行；
- `depends_on`：必须先完成哪些 Subtask；
- `MAX_PARALLEL_SUBTASKS`：同时工作的最大 Worker 数。

调度器只选择“依赖已经完成、没有被占用、且没有违反互斥规则”的任务。需要独占的任务会等待其他并发任务结束。

### 8.3 为什么还要数据库租约

单进程并发只需内存锁；但程序重启、Docker 重启或未来开多个实例时，内存锁会消失。租约把“谁正在执行什么”写进数据库：

| 字段 | 含义 |
| --- | --- |
| `lease_owner` | 当前 Worker 所属进程的标识 |
| `lease_token` | 本次领取随机生成的唯一令牌 |
| `lease_heartbeat_at` | 最近一次报平安时间 |
| `lease_expires_at` | 超过此时间未续租即可被回收 |
| `attempt_count` | 已经尝试执行过几次 |

Worker 每隔一段时间续租。若 Worker 崩溃，它不会续租；到期后其他 Worker 可以重新领取。提交 `finished`、`failed` 或 `waiting` 时必须携带当前令牌。旧 Worker 即使后来“醒来”，也不能覆盖新 Worker 的结果——这就是 fencing token（围栏令牌）。

同时，消息链改成“先领取租约、再创建”，避免两个进程都为同一个 Subtask 创建重复对话链。

### 8.4 当前状态机

```mermaid
stateDiagram-v2
    [*] --> created
    created --> running: 依赖满足且成功领取租约
    waiting --> running: 用户补充输入或重新执行
    running --> waiting: 需要用户信息
    running --> finished: 成功完成并携带有效令牌
    running --> failed: 明确失败并携带有效令牌
    running --> created: 租约过期、崩溃恢复
    finished --> [*]
    failed --> [*]
```

当前阶段九的源码、迁移、静态检查已经加入本地工作区。完整运行验证仍应以 `scripts/phase4-generate-test.ps1` 的 SQLC、gqlgen 与 Go 测试结果为准。

## 9. 日志与 GraphQL：如何解决“几百 MB 响应卡浏览器”

原问题是：某些日志界面通过一个 GraphQL 请求取回整个日志集合。Flow 运行久以后，终端输出、搜索结果和消息可以非常大，浏览器会先下载、反序列化、渲染全部内容，容易卡死。

本地改造采取游标分页：

1. 初次只读取最新一页（而非全部）。
2. 页面顶部提供“加载更早记录”或可继续上滚加载。
3. 后端用 `created_at + id` 作为稳定游标，避免同一时间戳造成漏项或重复。
4. 为消息、终端、Agent、搜索、向量检索和工具调用日志增加按 Flow 与时间排序的数据库索引。

这意味着“日志很多”不再等于“页面必须一次下载很多”。代价是用户查看几十万条历史时需要分段加载，但这是对可用性和数据库负载更合理的交换。

## 10. 数据库中最关键的数据

| 数据类别 | 典型内容 | 为什么保存 |
| --- | --- | --- |
| 用户与角色 | 账号、角色、权限、偏好 | 登录与多用户隔离 |
| Flow/Task/Subtask | 项目、任务、状态、依赖、结果 | 让工作可恢复、可追踪 |
| Message Chain / Msg Log | 对话、思考、输入、结果 | 复盘 Agent 的上下文和决策 |
| Term Log | 终端命令及输出 | 形成可验证的操作证据 |
| Search Log | 查询词、来源、返回内容 | 说明信息从哪里来 |
| Tool Call | 工具参数、返回与执行时间 | 调试、审计、限制重复调用 |
| Vecstore Log / Knowledge | 文本、向量、检索信息 | 提供 RAG 记忆 |
| Screenshot / Resources | 截图、附件、项目文件 | 保留人工复核材料 |
| Provider / Prompt | 模型配置和提示词版本 | 让行为可配置、可复现 |
| Execution Telemetry | 开始/结束、耗时、状态 | 观察调度和性能 |

数据库迁移位于 `backend/migrations/sql/`。它像软件的“数据库升级脚本”：新版本启动时使用 Goose 按顺序应用，从而尽量避免手工改表造成环境不一致。

## 11. 模型、搜索和知识图谱

### 模型 Provider

后端适配 OpenAI、Anthropic、Gemini、AWS Bedrock、Ollama、DeepSeek、GLM、Kimi、Qwen，以及 Custom/OpenAI-compatible 等接口。Provider 的意义是把“不同厂商完全不同的认证与请求格式”包起来，让上层 Agent 不需要为每家模型重写流程。

推荐思路：

- 推理和规划质量优先：选择你信任的强模型；
- 成本、隐私或离线优先：使用本地 Ollama 或私有 OpenAI 兼容服务；
- Embedding 模型单独配置，不一定和聊天模型相同；
- 先用小范围、低风险 Flow 评估提示词和模型，再用于正式授权项目。

### 搜索与浏览

可选接入 DuckDuckGo、Google Custom Search、Searxng、Tavily、Traversaal、Perplexity、Sploitus 等。它们用来辅助公开信息研究，不等于结果可靠；任何搜索到的“漏洞”“利用方式”都应被独立验证。

### Graphiti 与 Neo4j

这是可选的知识图谱能力。普通向量检索回答“哪些文字意思相近”；知识图谱更擅长表达“域名属于某资产、某服务由某组件提供、某证据支持某结论”这样的关系网络。启用它需要额外服务和配置，个人日常使用可以先不开。

## 12. API、认证与权限

系统提供：

- GraphQL：网页 UI 的主接口，也适合精确查询和订阅；
- REST：部分常规 API 与文档接口；
- Bearer API Token：给脚本或自动化系统使用；
- 本地账号密码与可选 GitHub/Google OAuth；
- 用户、角色、资源和 Flow 级别的数据隔离。

API Token 应像密码一样保管：只展示一次、不要提交进 Git、不要发到聊天记录、用完即撤销。对外部署时还要配置 `CORS_ORIGINS`、可信 HTTPS 入口和反向代理策略。

## 13. Docker 部署结构与本机端口

默认 `docker-compose.yml` 包含：

| 服务 | 默认本机端口 | 作用 |
| --- | --- | --- |
| `pentagi` | `127.0.0.1:8443` | 主网页与 API，默认 HTTPS |
| `pgvector` | `127.0.0.1:5432` | PostgreSQL 数据库 |
| `pgexporter` | `127.0.0.1:9187` | 数据库监控指标 |
| `scraper` | `127.0.0.1:9443` | 浏览/抓取服务 |

默认绑定 `127.0.0.1` 的好处是只允许本机访问。若改为 `0.0.0.0` 或公网 IP，等于把高权限安全测试平台暴露给局域网/互联网，必须先完成访问控制、TLS、密钥、反向代理和网络隔离设计。

首次看到浏览器提示证书不受信任，通常是本地自签名 TLS 证书导致；这不等于可以忽略所有证书风险。只有确认地址确实是自己本机的 `https://127.0.0.1:8443` 时，才可在浏览器中继续访问。

## 14. 重要配置，按用途分类

`.env.example` 是配置模板；实际密钥应写到本机 `.env`，不要提交。

| 类别 | 常见变量 | 用途 |
| --- | --- | --- |
| 基础服务 | `SERVER_PORT`、`SERVER_USE_SSL`、`PUBLIC_URL` | 网页/API 如何监听与对外显示 |
| 数据库 | `PENTAGI_POSTGRES_*`、`DATABASE_*` | 数据库账号、库名、连接池 |
| 模型 | `OPEN_AI_*`、`OLLAMA_*`、`DEEPSEEK_*` 等 | 模型密钥、地址、模型名 |
| 向量检索 | `EMBEDDING_*` | Embedding 服务与文本处理方式 |
| 并发与恢复 | `MAX_PARALLEL_SUBTASKS`、`SUBTASK_LEASE_*` | 同时执行多少子任务、租约时间 |
| 上下文 | `SUMMARIZER_*`、`ASSISTANT_SUMMARIZER_*` | 历史压缩和预算控制 |
| 工具限制 | `MAX_*_TOOL_CALLS`、`TERMINAL_TOOL_TIMEOUT` | 限制循环和超时 |
| Docker | `DOCKER_*` | 工具容器镜像、网络、Socket 与工作目录 |
| 搜索 | `SEARXNG_*`、`TAVILY_*` 等 | 外部搜索服务 |
| 观测 | `LANGFUSE_*`、`OTEL_HOST` | 可选遥测服务 |

对普通个人使用者最小配置通常是：数据库保持默认、配置至少一个聊天模型和一个 Embedding 服务、确认 `PENTAGI_LISTEN_IP=127.0.0.1`，然后为工具使用设定明确的授权范围。

## 15. 本地魔改清单：从阶段一到阶段九

| 阶段 | 改造内容 | 直接收益 |
| --- | --- | --- |
| 一至三 | 梳理 GraphQL、数据库和本地开发路径 | 能稳定定位性能与构建问题 |
| 四 | 日志游标分页、索引与执行遥测 | 页面不再全量拉取海量日志；能看执行耗时 |
| 五 | `parallel_safe` 并发安全标记 | 为安全并行提供明确语义 |
| 六 | Subtask 依赖图与 Worker Pool | 可独立的子任务并发执行 |
| 七 | 本地确定性 Tool Call 修复 | 减少为格式纠错额外调用模型 |
| 八 | 增量摘要与上下文预算 | 长链任务更不易被历史记录拖垮 |
| 九 | 数据库租约、心跳、fencing token、崩溃恢复 | 多 Worker/重启场景下更不容易重复执行或永久卡死 |

阶段九涉及的关键文件包括：

- `backend/migrations/sql/20260805_120000_subtask_worker_leases.sql`
- `backend/sqlc/models/subtasks.sql`
- `backend/pkg/controller/subtask.go`
- `backend/pkg/controller/subtasks.go`
- `backend/pkg/controller/task.go`
- `backend/docs/subtask_worker_leases_zh.md`

## 16. 如何日常使用：普通用户版本

1. 启动 Docker Desktop，确认 Linux 容器引擎可用。
2. 在项目根目录准备 `.env`，只填写需要的模型/Embedding 配置，密钥不要泄露。
3. 启动数据库和应用，打开本机 `https://127.0.0.1:8443`。
4. 登录后先设置 Provider，并做一次非常小的测试，例如让 Agent 仅整理一份你自己的公开测试资料。
5. 创建 Flow 时，把授权范围写具体：允许哪些目标、禁止哪些动作、何时停止、谁可以确认高风险操作。
6. 观察日志和报告；任何漏洞结论都回到原始证据与人工复现进行确认。
7. 用完后停止服务；定期备份数据库 Volume 或导出必要报告。

建议的安全测试委托描述应包含：目标清单、授权证明编号/位置、允许的测试时间、禁止项、速率限制、紧急联系人、数据处理要求。范围越清楚，Agent 越不容易跑偏。

## 17. 开发、构建与测试

前端通常使用 `pnpm`，可执行开发、构建、Lint、Prettier 和 Vitest；后端使用 Go，数据库层用 SQLC，GraphQL 层用 gqlgen。

本地统一检查脚本：

```powershell
cd C:\Users\21339\Documents\Codex\2026-08-01\g-i-t-2\work\pentagi-main
docker compose up -d pgvector
& .\scripts\phase4-generate-test.ps1
```

它会应用待执行迁移、生成 SQLC 和 gqlgen 代码、格式化改动文件，并运行相关 Go 测试。成功标记应为：

```text
Code generation and Phase 4/5/6/7/8/9 backend checks completed.
```

构建镜像时可能需要从 Docker Hub 拉取 `golang`、`node`、`alpine` 等基础镜像。此前出现的 `auth.docker.io` 连接超时属于网络/镜像仓库连通性问题，不是项目逻辑本身的编译错误。

## 18. 这个版本现在的优点和还没解决的问题

### 优点

1. 功能面完整：前后端、数据库、RAG、工具容器、模型 Provider、报告、权限、观测都有。
2. 性能最明显的痛点已处理：日志不再默认全量传回浏览器。
3. Agent 执行链更理性：能并发、能表达依赖、能限制并发量。
4. 长链成本更可控：增量记忆与预算避免简单粗暴地无限追加上下文。
5. 故障恢复显著增强：Subtask 有数据库租约和过期回收。
6. 本地可定制：提示词、Provider、容器镜像和大量配置都可调整。

### 当前限制与后续优先级

1. **Task 级租约尚不完整**：Subtask 已有分布式保护，但顶层 Task 的精炼、最终汇总仍值得增加同类保护。
2. **外部工具不能天然“恰好一次”执行**：租约可防止旧 Worker 写回，但若工具调用已经对外产生影响，仍可能在极端故障时重复。应增加工具调用幂等键、执行记录、退避重试和死信机制。
3. **等待状态语义偏多**：未来可拆分为等待用户、等待重试、阻塞、取消等更清晰的状态。
4. **缺少完整故障演练**：应测试杀死 Worker、断开数据库、并行实例竞争、租约过期与大日志压测。
5. **安全策略层仍可加强**：目标 allowlist、危险工具审批、出网限制、工具速率限制、密钥轮换和审计导出都值得继续做。
6. **汉化应持续维护**：页面与文档翻译需要跟随上游字段和功能变化，避免混合语言造成误解。

## 19. 风险与安全操作守则

1. 不要把 `.env`、API Key、数据库密码或 Docker Socket 备份放进 Git、网盘公开链接或聊天截图。
2. 不要把 `8443`、`5432`、`9443` 无保护地映射到公网。
3. 不要为了方便关闭 TLS 校验或把 `EXTERNAL_SSL_INSECURE` 长期开启。
4. 不要允许 Agent 对没有明确授权的目标执行扫描或命令。
5. 对带破坏性、副作用或大流量风险的工具调用，建立人工确认流程。
6. 定期检查容器镜像、Go/NPM 依赖和模型供应商密钥的有效性。
7. 保留授权材料与原始日志，以便审计和复盘。

## 20. 推荐的下一阶段路线

按投入产出比排序：

1. Task 级数据库租约与最终汇总 fencing，完成 Flow/Task/Subtask 全层防重复写入。
2. Tool Call 幂等、重试、退避、死信队列与人工重放界面。
3. 目标范围策略：域名/IP allowlist、私网规则、端口/速率上限、危险动作确认。
4. 故障与负载测试：双实例抢占、数据库短暂不可用、浏览器大量日志、长链上下文成本。
5. 增加成本仪表盘：按 Flow、Task、模型、工具、上下文压缩前后统计 Token、延迟和费用。
6. 为中文用户补齐系统提示词、错误信息、设置说明和报告模板。

## 21. 结论

原始 PentAGI 的优势是“产品面很全”：RAG、Docker、前后端、模型、工具、监控和报告都已经搭好。原始薄弱处则集中在 Agent 编排与大数据交互的工程细节。

本地魔改版已经把最影响实际体验的执行链问题推进了一大步：日志分页减少浏览器卡顿，Subtask 可按依赖并发，工具格式问题优先本地修复，长链上下文有预算控制，Worker 有数据库租约和崩溃恢复。

因此，它现在更适合作为**个人授权安全测试、Agent 架构研究和持续二次开发的底座**。它仍需要人来设置范围、审查高风险动作、验证证据和承担最终责任；把这些边界守住，才是它真正可用的前提。

---

## 附录：重要源码入口索引

| 想了解什么 | 优先阅读 |
| --- | --- |
| 总体说明与配置 | `README.md`、`.env.example` |
| 主服务如何启动 | `backend/cmd/pentagi/main.go` |
| Flow 执行逻辑 | `backend/docs/flow_execution.md`、`backend/pkg/controller/` |
| 数据库设计 | `backend/docs/database.md`、`backend/migrations/sql/` |
| GraphQL 接口 | `backend/pkg/graph/schema.graphqls` |
| 前端页面 | `frontend/src/pages/` |
| Docker 服务 | `docker-compose.yml`、`Dockerfile` |
| 并发与依赖调度 | `backend/docs/subtask_scheduler_zh.md` |
| 上下文预算 | `backend/docs/incremental_context_budget_zh.md` |
| Worker 租约 | `backend/docs/subtask_worker_leases_zh.md` |
| 统一后端验证 | `scripts/phase4-generate-test.ps1` |
