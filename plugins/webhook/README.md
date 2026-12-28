# SuperAgent Generic Webhook Plugin (`sa-ext/v1`)

Standalone zero-dependency plugin for receiving arbitrary HTTP webhooks at `POST /webhooks/<integrationId>`.

## Install

```bash
superagent plugin install ./plugins/webhook
```

## Features

- Constant-time plain secret or `sha256=<HMAC-SHA256>` signature verification via configurable `signatureHeader` (default `x-webhook-secret`).
- Event filtering via `allowedEvents` (`*` or empty accepts all events).
- Optional dot-path JSON field mapping (`eventField`, `titleField`, `summaryField`, `artifactField`).
- Works with `external_watches` (`mode: 'webhook'`) and `policy.defaultTarget`.
