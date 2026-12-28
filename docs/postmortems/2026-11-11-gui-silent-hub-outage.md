# 2026-11-11 GUI stays silent when the local Hub goes away

- **Severity**: user-facing
- **Commits**: working tree

## What happened
While the Flutter GUI (`clients/gui`) was connected to a local `superagent serve` Hub, the user stopped the serve process. The GUI kept showing the last-fetched tickets and status indefinitely — no banner, badge, or indicator revealed that the backend was gone. Errors only surfaced if the user happened to trigger a network call (e.g. manual refresh → `刷新失败`).

## Root cause
`ConnectionBloc` only talks to the Hub on user action (`ConnectionRequested`, `ConnectionRefreshed`, `ConnectionAskSubmitted`, …). Nothing probes reachability while the app is idle: `SuperAgentClient` has a WebSocket path with an `onDone`/`onError` reset, but the bloc never calls `connectWebSocket()`, and `_resetWs()` does not notify the bloc anyway. There was no reachability bit in `HubConnectionState` and no offline indicator in the shell, so staleness was indistinguishable from a healthy idle Hub.

## Fix
- `HubConnectionState` gained `hubReachable` (default `true`); `ConnectionBloc` gained an injectable `healthCheckInterval` and a `Timer.periodic` that fires `ConnectionHealthCheckTicked` while connected (`main.dart` wires 10s; tests leave it null so `pumpAndSettle` still works). A failed `status()` probe flips `hubReachable` to `false`; a successful probe flips it back and re-dispatches `ConnectionRefreshed` so the board catches up. A failed manual refresh also marks the Hub unreachable immediately.
- Shell UI: `_HubUnreachableBanner` (`shell.hubOfflineBanner`) with a `shell.hubRetryButton` that re-fires the probe, plus a `shell.hubStatusDot` tooltip in the nav rail (the indicator already specified in `docs/GUI.md` §2.1).
- Regression tests in `clients/gui/test/widget_test.dart`: `FakeTransport` can inject `statusError`; a blocTest covers unreachable→recover→auto-refresh, and a widget test drives the real periodic timer under fake time to assert the banner appears, survives a retry while down, and clears on recovery. Both failed before the fix and pass after.

## Related paths checked
- `ConnectView` (disconnected phase) already shows `errorMessage` on failed auth/connect — unchanged.
- `SuperAgentClient._resetWs()` still silently drops the channel; harmless because the transport falls back to HTTP and the heartbeat is the single source of truth for reachability. Wiring `connectWebSocket()` + a reconnect state machine remains future work per `docs/GUI.md` G1.
- The compact (mobile) layout has no nav rail, so it relies on the banner only — consistent with `_PauseBanner` placement in the `FScaffold` header, which the offline banner complements rather than replaces.

## Rules adopted
- GUI state that depends on a network service must be kept honest by an active probe (heartbeat / connectivity event) plus a persistent indicator; surfacing failure only when the user happens to act is not enough (`clients/gui`).
- A periodic `Timer` in a bloc breaks `pumpAndSettle` and the "no pending timers" test invariant: make the interval injectable, keep it off in tests unless under test, and cancel it on disconnect/`close()` (`clients/gui`, tests).
