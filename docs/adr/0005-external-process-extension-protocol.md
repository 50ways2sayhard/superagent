# ADR-0005：外置进程扩展协议（`sa-ext/v1`）

- **状态**：已采纳（2026-12-22）
- **关联文档**：[`ADR-0001`](0001-backend-layers-and-adapters.md)、[`GLOSSARY.md`](../../GLOSSARY.md)

## 背景
v0.6 引入 `IntegrationRegistry`（MCP + Webhook + 内置 `lark_bot`）及 `integrations.yaml` 零重启热重载后，新增外部渠道（Slack / 企微 / Telegram / 邮件伪 Hook / 第三方 Webhook 转换）仍需修改 Hub 源码并重启进程。同时，Hub 内部存在若干写死 `source` 名称的分支（如 `c.sources.get`、`trig.source === 'gui' || 'cli'`、`channel.source === 'gui'`），且需要一套与 MCP 正交的隔离协议以防止失控插件拖垮 Hub 主线程或泄漏凭据。

## 决策
1. **协议与传输（`sa-ext/v1`）**：
   - 采用 **JSON-RPC 2.0 over stdio NDJSON**（`\n` 分帧，`stderr` 仅用于诊断日志并截取尾部）。
   - 每个启用的 `kind: 'plugin'` 实例作为独立 OS 子进程由 Hub 拉起（绝不在 Hub V8 内 `import` 插件代码），支持任意语言实现。未来同一组 JSON-RPC 语义可平滑扩展到 UDS / Streamable HTTP。
2. **与 MCP 正交互补**：
   - **MCP（`kind: 'mcp'`）**：继续负责工具调用、数据查询与写操作。
   - **`sa-ext/v1`（`kind: 'plugin'`）**：负责 MCP 缺失的持久化双向 `channel`（`channel/event` ↔ `channel/send`）、主动事件推流 `notices`（`notice/emit` → Watch / `SessionNotice`）、自定义 `webhookTransform`（`webhook/handle`）、握手期静态 `artifactPatterns`（同步零延迟正则匹配，保护 SQLite `tx` 边界）及预留的 `auth` 能力。
3. **配置、参数与密钥边界**：
   - `command` / `args` / `env`：在 `spawn` 时传入；Hub 只透传安全基础环境变量白名单，并自动注入 `SA_INTEGRATION_ID`、`SA_PROTOCOL_VERSION=sa-ext/v1`、`SA_DATA_DIR`（插件专属持久化目录，如断点游标）。
   - `config` / `secrets`：插件自定 Schema 与默认值，Hub 托管实例覆盖值并在握手 `initialize` 时经 `stdin` 管道下发（避免敏感密钥暴露于 `ps eww` 环境变量），统一走 `redactIntegrationConfig` / `mergePreservingSecrets` 脱敏保活。
   - `policy`（Hub 强制执行，插件不可绕过）：`allowedSenders`、`actorLogin` / `senderLogins`、`defaultTarget`、`rateLimit`。
   - `display`：`label`、`avatar`、`accentColor`（插件提供默认值，用户可在 Hub 覆写）。
   - 不可信文本隔离：`Trigger.guidance` 由 Hub 根据静态元信息构造；消息正文 `text` 严格走现有隔离路径。`Trigger.id` 与 `threadId` 强制加 `<sourceName>:<integrationId>:` 命名空间。
4. **四层抗洪峰与隔离护栏**：
   - **L1（OS 管道硬背压）**：手写受控 `Buffer` 分帧器（禁用无界 `readline`），单帧上限 `256 KiB`、有界待处理队列上限 `64` 条，满额 `stdout.pause()`、回落半满 `resume()`，迫使内核管道阻塞失控插件。
   - **L2（单插件令牌桶 + 分片消费）**：默认 `channel/event` `5/s`（突发 `15`）、`notice/emit` `10/s`（突发 `30`），每轮最多消费 `10` 条后 `setImmediate` 让出事件循环，超速丢弃并每 `10s` 合并告警一次。
   - **L3（内存去重 + Eval 预算阀）**：单插件内存 LRU 去重窗（默认 `1000`）与 `maxEvalsPerMin`（默认 `20/min`）。
   - **L4（自动熔断 `circuit_open`）**：窗口内连续限流丢弃或连续协议错误超阈值时立即终止子进程、停止自动退避重启、标记 `state: 'error', circuitOpen: true`，并向 Main Session 发送一次告警。
5. **动态 OAuth 凭据边界（Phase 2.5 / 3 落地）**：
   - 动态轮转的 `access_token` / `refresh_token` 严禁写入 `integrations.yaml` 或 `hub.db`（避免触发 `fs.watch` 热重载与污染排障导出）；统一由 Hub 独立 Credential Vault（macOS 优先 Keychain，无 Keychain 降级 `0600` 加密文件）按 `integrationId` 隔离托管。
   - 本期契约预留 `auth_required` 运行态与 `capabilities.auth` 字段。
6. **分阶段迁移**：
   - 内置 `lark_bot` 在 Phase 1–2 保持完全兼容不中断线上服务；Phase 3 将飞书机器人作为首个外置 `sa-ext/v1` 插件迁移验证。

## 约束与验证
- `src/protocol/extension.ts` 零内部导入，严格运行时校验 `initialize`、`channel/event`、`notice/emit`、`status/update`、`health/check` 与 `webhook/handle` 载荷，禁用保留内置 source 名（`gui`、`cli`、`cron`、`internal`）。
- Hub 通过 `resolveSource` / `resolveDynamicArtifact` 动态接缝接入插件 Source，支持 `capabilities.supportsStructuredQuestion` 与 `capabilities.isLocalGui` 语义判断，不再在核心层硬编码扩展 source 名。
- 由 `test/architecture.test.ts`、`test/sources/plugin-protocol.test.ts` 与 `test/e2e/plugin-hotplug.test.ts` 守卫分层边界、四层护栏与零重启热插拔契约。
