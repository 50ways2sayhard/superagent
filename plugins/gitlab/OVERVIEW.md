# GitLab（glab / Webhook 插件）

优先复用本机 `glab` 登录态（零公网可轮询内网 GitLab MR / Pipeline / 评论），同时支持 `X-Gitlab-Token` Webhook 验签转换与双向 MR 评论回复（`sa-ext/v1` 独立进程，零外部依赖）。

- **鉴权模式**：`glab`（默认推荐）/ `token`（Private Token 或 Vault）/ `webhook_only`
- **能力**：`notices`（MR 合并/关闭/评论/Pipeline）、`channel`（@提及投递与回评 MR Note）、`webhookTransform`、`artifactPatterns`（自动识别 `/-/merge_requests/<iid>`）
