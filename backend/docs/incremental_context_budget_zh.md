# 阶段八：增量式记忆压缩与上下文预算器

## 原有问题

旧链条压缩会先分别摘要每个历史 Section，再把这些摘要整体交给 QA Summarizer 重新摘要。任务越长，已经压缩过的内容越容易反复进入模型，造成额外 Token、延迟和信息损耗。

## 新执行链

```mermaid
flowchart TD
    A["检查 Section 数量与上下文字节预算"] --> B{"达到压缩阈值？"}
    B -->|"否"| C["保持原链，不调用 Summarizer"]
    B -->|"是"| D["保留最近 N 个 Section"]
    D --> E["识别已有摘要与本轮新过期 Section"]
    E --> F{"旧摘要 + 新内容预计超过摘要预算？"}
    F -->|"否"| G["一次调用生成本轮 delta 摘要"]
    G --> H["确定性合并旧摘要与 delta"]
    F -->|"是"| I["一次调用联合重压缩旧摘要与新内容"]
    H --> J["写回单一摘要 Section + 最近原始 Section"]
    I --> J
```

## 核心保证

- 未达到 `MAX_QA_SECTIONS` 或 `MAX_QA_BYTES` 时不压缩；
- 同一轮新过期的多个 Section 只产生一次 delta 摘要调用；
- 已有摘要不再在每轮无条件交给模型重写；
- 摘要累积体只有超过独立预算时才进行 summary-of-summaries；
- 最近 `KEEP_QA_SECTIONS` 保留原始内容；
- 旧算法可通过环境变量关闭增量模式，便于回滚和对照实验；
- 原有 compaction 次数、压缩前后字节和 LLM 调用遥测继续有效。

## 配置

```env
SUMMARIZER_INCREMENTAL_QA=true
SUMMARIZER_MAX_SUMMARY_BYTES=16384

ASSISTANT_SUMMARIZER_INCREMENTAL_QA=true
ASSISTANT_SUMMARIZER_MAX_SUMMARY_BYTES=24576
```

关闭增量策略后会恢复原来的逐 Section + QA 汇总路径：

```env
SUMMARIZER_INCREMENTAL_QA=false
ASSISTANT_SUMMARIZER_INCREMENTAL_QA=false
```

## 验收

```powershell
& .\scripts\phase4-generate-test.ps1
```

成功标志：

```text
Code generation and Phase 4/5/6/7/8/9 backend checks completed.
```
