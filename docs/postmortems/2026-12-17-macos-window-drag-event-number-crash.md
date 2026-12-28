# 2026-12-17 macOS window drag crashed in NSEvent.eventNumber

- **Severity**: user-facing
- **Commits**: (pending user commit)

## What happened
Running the macOS desktop app (`SuperAgent.app`) crashed with `EXC_CRASH (SIGABRT)` inside an unhandled Objective-C `NSInternalInconsistencyException` thrown from AppKit `-[NSEvent eventNumber]` while handling `superagent/window_drag` (`startDrag`):

```text
0   CoreFoundation  __exceptionPreprocess + 176
1   libobjc.A.dylib objc_exception_throw + 88
2   Foundation      -[NSAssertionHandler handleFailureInMethod:object:file:lineNumber:description:] + 288
3   AppKit          -[NSEvent eventNumber] + 152
4   SuperAgent      closure #5 in MainFlutterWindow.awakeFromNib() (MainFlutterWindow.swift:147)
```

## Root cause
1. **Trackpad pan/zoom triggered window drag**: `MacOsWindowDragArea` (`clients/gui/lib/core/platform/macos_window_chrome.dart`) wrapped the 52pt titlebar chrome band in `GestureDetector(onPanStart: (_) => _invoke('startDrag'))` without restricting `supportedDevices`. Flutter's `PanGestureRecognizer` (`addAllowedPointerPanZoom`) treats two-finger trackpad scroll/pan gestures (`PointerDeviceKind.trackpad`) as `onPanStart`. When `MainFlutterWindow.sendEvent(_:)` forwarded `.scrollWheel` events in the titlebar band (e.g., over `CenterStageHeader` or `right_dock_pane`'s horizontal tab bar), Flutter invoked `startDrag` while `window.lastLeftMouseEvent` was `nil`.
2. **Async MethodChannel race with `leftMouseUp` / `resignKey()`**: Because `superagent/window_drag` arrives asynchronously on a subsequent `FlutterRunLoop` turn, `.leftMouseUp` or `resignKey()` can clear `window.lastLeftMouseEvent` before `startDrag` executes.
3. **Unvalidated fallback to `NSApp.currentEvent`**: `MainFlutterWindow.swift` fell back to `window.lastLeftMouseEvent ?? NSApp.currentEvent` without checking `event.type` or `event.windowNumber`. When `NSApp.currentEvent` was a non-mouse event (such as `.scrollWheel`, `.mouseMoved`, `.keyDown`, or `.appKitDefined`) or `.leftMouseUp`, calling `performDrag(with:)` and reading `event.eventNumber` triggered AppKit's assertion inside `-[NSEvent eventNumber]` (`eventNumber` is only valid for mouse down/up/drag and enter/exit events).

Existing tests missed this because:
- `shell_helpers_test.dart` only tested mouse drag (`tester.dragFrom`) and did not dispatch `PointerDeviceKind.trackpad`.
- `core_and_transport_test.dart` only checked string presence of `performDrag` and `.leftMouseUp` in `MainFlutterWindow.swift`.
- `macos/RunnerTests/RunnerTests.swift` only contained an empty placeholder test (`testExample()`).

## Fix
- **`clients/gui/lib/core/platform/macos_window_chrome.dart`**: Added `_dragSupportedDevices` excluding `PointerDeviceKind.trackpad` and passed `supportedDevices: _dragSupportedDevices` to `GestureDetector` so trackpad two-finger scroll/pan never enters `PanGestureRecognizer` or invokes `startDrag`, while mouse/touch drag and double-click zoom still work.
- **`clients/gui/macos/Runner/MainFlutterWindow.swift`**: Added `MainFlutterWindow.resolveLeftMouseDragEvent(lastLeftMouseEvent:currentEvent:windowNumber:)` and `MainFlutterWindow.synthesizedLeftMouseUp(matching:location:windowNumber:)` so `startDrag` only acts on `.leftMouseDown` or `.leftMouseDragged` belonging to the window, never calling `performDrag(with:)` or accessing `event.eventNumber` on other event types.
- **Regression tests**:
  - `clients/gui/test/shell_helpers_test.dart` (`two-finger trackpad pan/scroll on header does not invoke startDrag`): failed before the fix (`Expected: empty, Actual: ['startDrag']`) and passes after.
  - `clients/gui/macos/RunnerTests/RunnerTests.swift` (`testResolveAndSynthesizeRejectNonLeftMouseDragEvents`, `testResolveAndSynthesizeAcceptMatchingWindowLeftMouseDownAndDrag`): tests real AppKit `.scrollWheel`, `.keyDown`, `.appKitDefined`, `.mouseMoved`, `.leftMouseUp`, foreign-window `.leftMouseDown`, and valid `.leftMouseDown`/`.leftMouseDragged` events against `MainFlutterWindow`.
  - `clients/gui/test/core_and_transport_test.dart`: verifies `MainFlutterWindow.swift` keeps left-mouse drag validation around `performDrag(with:)` and `.leftMouseUp`.

## Related paths checked
- All `MacOsWindowDragArea` call sites (`center_stage_header.dart`, `left_sidebar_pane.dart`, `right_dock_pane.dart`, `connect_view.dart`, `app.dart`): share `MacOsWindowDragArea` and benefit together.
- All `NSEvent` / `NSApp.currentEvent` / `sendEvent` references in `clients/gui/macos/` (`MainFlutterWindow.swift`, `AppDelegate.swift`): no other `eventNumber` or `NSApp.currentEvent` access exists.
- Other drag `GestureDetector`s in `clients/gui/lib/` (`lobe_shell_view.dart` splitter drag, `lazy_conversation_list.dart` vertical drag): pure Flutter gestures with no native `NSEvent` channel calls.

## Rules adopted
- Any `MacOsWindowDragArea` drag recognizer must exclude `PointerDeviceKind.trackpad` via `supportedDevices`, and `MainFlutterWindow` `startDrag` must validate that the `NSEvent` is `.leftMouseDown` or `.leftMouseDragged` for that `windowNumber` before calling `performDrag(with:)` or reading `NSEvent.eventNumber`.
