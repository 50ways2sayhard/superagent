# GitHub（gh / Device Flow / Webhook 插件）

支持 `gh` CLI 登录态、GitHub OAuth Device Flow（自动存入 Hub Credential Vault）、PAT 与 HMAC-SHA256 Webhook 验签转换，并提供省配额 ETag 轮询与 PR/Issue 双向评论（`sa-ext/v1` 独立进程，零外部依赖）。

- **鉴权模式**：`gh`（默认）/ `device_code`（Vault）/ `token`（PAT）/ `webhook_only`
- **能力**：`notices`（PR 合并/关闭/评论）、`channel`（评论投递与回评）、`webhookTransform`、`artifactPatterns`（自动识别 `/pull/<num>`）
