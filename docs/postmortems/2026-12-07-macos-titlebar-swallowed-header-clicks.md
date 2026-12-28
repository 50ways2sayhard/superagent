# 2026-12-07 macOS unified titlebar swallowed clicks in 52pt header

- **Severity**: user-facing
- **Commits**: (pending user commit)

## What happened
On macOS desktop, clicking any Flutter control inside the top 52pt chrome band (`CenterStageHeader`'s `全部` / `待我处理` filter pills and right-inspector toggle `◫`, as well as sidebar/dock header controls) produced no response.

## Root cause
Commit `742e09f` enabled an immersive transparent titlebar in `clients/gui/macos/Runner/MainFlutterWindow.swift` using `.fullSizeContentView` together with an `NSToolbar` (`toolbarStyle = .unified`) so the macOS traffic lights sit vertically centered inside the 52pt header (`AppVisualTokens.headerHeight == 52.0`).

In AppKit's `NSThemeFrame` view hierarchy, attaching a `.unified` `NSToolbar` places a 52pt-tall `NSTitlebarContainerView` (`NSTitlebarView` + `NSToolbarView`) **above** `contentView` (`FlutterView`) across the entire window width. When the user clicks inside that top 52pt band, `NSThemeFrame.hitTest:` hits `NSTitlebarView`/`NSToolbarView` first and swallows `leftMouseDown`/`rightMouseDown` before `FlutterView` ever sees the event.

Existing Flutter widget tests did not catch this because:
1. Widget tests run without a real AppKit `NSWindow` / `NSToolbar` view hierarchy.
2. `defaultTargetPlatform` in widget tests defaults to Android (`isMacOsDesktopChrome == false`), so `MacOsWindowDragArea` was bypassed unless `debugMacOsDesktopChromeOverride = true` was set.

## Fix
- **`clients/gui/macos/Runner/MainFlutterWindow.swift`**:
  - Set `toolbar.allowsUserCustomization = false` to prevent macOS from opening a native Customize Toolbar sheet on right-click.
  - Overrode `NSWindow.sendEvent(_ event: NSEvent)` (and `resignKey()` to clear tracked targets) to detect mouse/scroll events inside the non-traffic-light, non-resize-border region of the titlebar band (`contentLayoutRect.maxY <= y <= frame.height - 4`, `4 <= x <= frame.width - 4`, excluding the union rect of visible `.closeButton`/`.miniaturizeButton`/`.zoomButton` plus 4pt padding, and bypassing when `attachedSheet != nil` or in fullscreen) and forward `.leftMouseDown`/`.leftMouseDragged`/`.leftMouseUp`, `.rightMouseDown`/`.rightMouseDragged`/`.rightMouseUp`, and `.scrollWheel` directly to `contentView?.hitTest(...)`.
  - Updated the `superagent/window_drag` `"startDrag"` handler to use `lastLeftMouseEvent ?? NSApp.currentEvent`, clear `titlebarMouseTarget`, invoke `performDrag(with:)`, and immediately synthesize a `.leftMouseUp` event to the target afterward so Flutter does not remain stuck with a pressed pointer after AppKit's modal drag loop consumes the real mouse-up.
- **Regression tests**:
  - `clients/gui/test/core_and_transport_test.dart`: verifies `MainFlutterWindow.swift` keeps `sendEvent` titlebar forwarding, traffic-light exclusion, `allowsUserCustomization = false`, and post-`performDrag` `.leftMouseUp` cleanup whenever `.fullSizeContentView` + `NSToolbar` is configured.
  - `clients/gui/test/shell_helpers_test.dart`: widget test with `debugMacOsDesktopChromeOverride = true` verifying `CenterStageHeader` buttons (`全部`, `待我处理`, right panel toggle) respond without firing `superagent/window_drag`, while dragging/double-tapping empty header space still triggers `startDrag`/`toggleZoom`.

## Related paths checked
All 52pt top-chrome callers of `MacOsWindowDragArea` share the same `MainFlutterWindow` titlebar band and are fixed together by the window-level `sendEvent` forwarding:
- `clients/gui/lib/features/shell/widgets/center/center_stage_header.dart`
- `clients/gui/lib/features/shell/widgets/sidebar/left_sidebar_pane.dart`
- `clients/gui/lib/features/shell/widgets/inspector/right_dock_pane.dart` (including horizontal trackpad scroll on the tab bar via `.scrollWheel` forwarding)
- `clients/gui/lib/features/connect/connect_view.dart` and `clients/gui/lib/app/app.dart`

## Rules adopted
- When macOS `MainFlutterWindow` combines `.fullSizeContentView` with an `NSToolbar` (`.unified`), override `sendEvent` to forward titlebar-band mouse/scroll events (excluding traffic lights, resize borders, sheets, and fullscreen) to `contentView`, disable `allowsUserCustomization`, and synthesize `.leftMouseUp` after `performDrag(with:)` so Flutter buttons in the 52pt chrome band stay clickable.
