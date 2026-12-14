# 阶段七：工具调用本地修复优先

## 目标

原执行链在工具 Handler 返回错误后，会启动独立的 `tool call fixer` Agent 重新生成参数。该方式无法区分参数错误与网络、权限、命令或服务错误，可能造成额外 LLM 调用、重复执行和 Token 浪费。

阶段七将执行链改为：

```mermaid
flowchart TD
    A["模型返回 Tool Call"] --> B["JSON Schema 预校验"]
    B -->|"合法"| E["执行工具一次"]
    B -->|"不合法"| C["本地确定性修复"]
    C -->|"修复后合法"| D["写回消息链并记录 local 事件"]
    D --> E
    C -->|"仍不合法"| F["最多一次 LLM Fixer 回退"]
    F --> G["再次进行 Schema 校验"]
    G -->|"合法"| E
    G -->|"不合法"| H["终止并返回明确错误"]
    E -->|"成功"| I["返回工具结果"]
    E -->|"参数语义错误"| J["若尚未回退，允许一次 LLM Fixer"]
    J --> E
    E -->|"网络/权限/命令/服务错误"| K["直接返回运行期错误，不调用 Fixer"]
```

## 本地修复范围

- 提取 Markdown 代码围栏或说明文字中的首个完整 JSON 对象；
- 删除对象和数组末尾的多余逗号；
- 按 Schema 将字符串转换为整数、浮点数或布尔值；
- 将单值包装成 Schema 要求的数组；
- 对字符串枚举进行不区分大小写的规范化；
- 仅在 Schema 明确提供 `default` 时补充缺失字段；
- 修复后必须再次通过完整 JSON Schema 校验。

本地修复器不会猜测缺失的必填值，也不会修改已经合法的参数。

## 安全与副作用控制

- 工具执行前完成参数修复，避免先产生一条注定失败的工具日志；
- 修复后的参数同步写回当前 AI 消息，保证后续上下文与实际执行一致；
- 每次工具调用最多进行一次 LLM Fixer 回退；
- 合法参数导致的网络、权限、Shell、目标服务等运行期错误不会触发参数 Fixer，也不会自动重复副作用操作；
- Langfuse 事件 `tool call arguments repaired` 的 `repair_mode` 区分 `local` 与 `llm_fallback`。

## 验收

运行：

```powershell
& .\scripts\phase4-generate-test.ps1
```

成功标志：

```text
Code generation and Phase 4/5/6/7/8/9 backend checks completed.
```
