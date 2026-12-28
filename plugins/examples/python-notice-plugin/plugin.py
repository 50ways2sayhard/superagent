#!/usr/bin/env python3
"""Minimal `sa-ext/v1` notices plugin example using only Python 3 stdlib."""
import json
import sys
import time

PROTOCOL = "sa-ext/v1"


def send(obj):
    sys.stdout.write(json.dumps(obj, ensure_ascii=False) + "\n")
    sys.stdout.flush()


def main():
    config = {}
    dry_run = False
    for raw in sys.stdin:
        line = raw.strip()
        if not line:
            continue
        msg = json.loads(line)
        req_id = msg.get("id")
        method = msg.get("method")
        params = msg.get("params") or {}

        if method == "initialize":
            config = params.get("config") or {}
            dry_run = bool(params.get("dryRun"))
            send(
                {
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "result": {
                        "protocolVersion": PROTOCOL,
                        "plugin": {
                            "name": "python-notice-example",
                            "version": "0.1.0",
                            "sourceName": "pyexample",
                            "humanChannel": False,
                            "display": {
                                "label": "PyDemo",
                                "avatar": "lucide:bell",
                                "accentColor": "#059669",
                            },
                        },
                        "capabilities": {
                            "channel": False,
                            "notices": True,
                            "webhookTransform": False,
                        },
                    },
                }
            )
        elif method == "initialized":
            if not dry_run and config.get("emitOnStart"):
                send(
                    {
                        "jsonrpc": "2.0",
                        "method": "notice/emit",
                        "params": {
                            "dedupeKey": f"py-demo-{int(time.time())}",
                            "eventType": "demo.ping",
                            "title": str(config.get("sampleTitle") or "Hello from Python plugin"),
                            "summary": "Emitted by python-notice-example over sa-ext/v1",
                        },
                    }
                )
        elif method == "health/check":
            send({"jsonrpc": "2.0", "id": req_id, "result": {"ok": True, "summary": "python plugin ok"}})
        elif method == "shutdown":
            send({"jsonrpc": "2.0", "id": req_id, "result": {"ok": True}})
            break
        elif req_id is not None:
            send(
                {
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "error": {"code": -32601, "message": f"method not found: {method}"},
                }
            )


if __name__ == "__main__":
    main()
