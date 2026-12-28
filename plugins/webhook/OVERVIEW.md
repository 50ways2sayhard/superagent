# 通用 Webhook 插件

接收任意外部系统的 HTTP `POST /webhooks/<id>` 推送并转化为 SuperAgent `SessionNotice`。

- **验签方式**：支持自定义请求头（默认 `x-webhook-secret`），兼容明文 Token 匹配与 `sha256=<HMAC-SHA256>` 签名校验。
- **事件过滤**：通过 `allowedEvents` 白名单限制允许投递的事件类型，留空接收全部。
- **字段映射**：支持 `eventField`、`titleField`、`summaryField`、`artifactField` 自定义 JSON 点路径映射。
