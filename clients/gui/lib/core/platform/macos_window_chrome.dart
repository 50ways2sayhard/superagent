import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb, visibleForTesting;
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart'
    show MethodChannel, MissingPluginException;

/// Test seam: overrides macOS desktop chrome detection.
@visibleForTesting
bool? debugMacOsDesktopChromeOverride;

/// Whether the app runs as a macOS desktop window with the immersive
/// transparent titlebar enabled (see `macos/Runner/MainFlutterWindow.swift`).
bool get isMacOsDesktopChrome =>
    debugMacOsDesktopChromeOverride ??
    (!kIsWeb && defaultTargetPlatform == TargetPlatform.macOS);

/// Wraps a chrome band (sidebar top bar / center stage header / dock tab bar)
/// so empty areas drag the window and double-taps zoom it, matching native
/// macOS titlebar behavior under the transparent immersive titlebar.
///
/// On every other platform the [child] passes through untouched, and a
/// missing native implementation (unit tests) is swallowed silently.
class MacOsWindowDragArea extends StatelessWidget {
  final Widget child;

  const MacOsWindowDragArea({super.key, required this.child});

  static const _channel = MethodChannel('superagent/window_drag');

  // Exclude `PointerDeviceKind.trackpad` so two-finger trackpad pan/scroll
  // over the 52pt chrome band (e.g. horizontal scrolling on dock tabs) never
  // invokes `startDrag`, while real mouse drags and double-taps continue to work.
  static const _dragSupportedDevices = <PointerDeviceKind>{
    PointerDeviceKind.mouse,
    PointerDeviceKind.touch,
    PointerDeviceKind.stylus,
    PointerDeviceKind.invertedStylus,
    PointerDeviceKind.unknown,
  };

  Future<void> _invoke(String method) async {
    try {
      await _channel.invokeMethod<void>(method);
    } on MissingPluginException {
      // No native side in tests or non-macOS embeds — nothing to do.
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!isMacOsDesktopChrome) return child;
    return Stack(
      fit: StackFit.passthrough,
      children: [
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            supportedDevices: _dragSupportedDevices,
            onPanStart: (_) => _invoke('startDrag'),
            onDoubleTap: () => _invoke('toggleZoom'),
          ),
        ),
        child,
      ],
    );
  }
}
