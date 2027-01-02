import 'dart:async';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb, visibleForTesting;
import 'package:flutter/services.dart'
    show MethodCall, MethodChannel, MissingPluginException, PlatformException;

/// Test seam: overrides native deep-link channel support detection.
@visibleForTesting
bool? debugDeepLinksSupportedOverride;

/// Whether native `superagent://` deep-link delivery is supported on this
/// platform (macOS, iOS, and Android).
bool get isDeepLinksSupported =>
    debugDeepLinksSupportedOverride ??
    (!kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.macOS ||
            defaultTargetPlatform == TargetPlatform.iOS ||
            defaultTargetPlatform == TargetPlatform.android));

/// Narrow platform port for inbound `superagent://` deep links across desktop
/// and mobile clients.
abstract interface class DeepLinkPort {
  bool get isSupported;

  /// Stream of raw `superagent://` URI strings delivered from the host OS.
  Stream<String> get links;

  /// Drains any cold-start or buffered deep links queued before the UI
  /// attached a listener.
  Future<void> checkPendingLinks();

  void dispose();
}

/// Creates the default platform [DeepLinkPort].
DeepLinkPort createDeepLinkPort() => MethodChannelDeepLinkPort();

/// Safe no-op implementation for unsupported platforms (Web, Linux, Windows)
/// and tests that mount shell widgets without injecting a deep-link port.
class NoopDeepLinkPort implements DeepLinkPort {
  const NoopDeepLinkPort();

  @override
  bool get isSupported => false;

  @override
  Stream<String> get links => const Stream<String>.empty();

  @override
  Future<void> checkPendingLinks() async {}

  @override
  void dispose() {}
}

/// Cross-platform `superagent/deep_links` MethodChannel implementation shared
/// by macOS, iOS, and Android runners.
class MethodChannelDeepLinkPort implements DeepLinkPort {
  static const MethodChannel _defaultChannel = MethodChannel(
    'superagent/deep_links',
  );

  final MethodChannel _channel;
  final StreamController<String> _linksController =
      StreamController<String>.broadcast();
  final List<String> _bufferedLinks = <String>[];
  bool _disposed = false;

  MethodChannelDeepLinkPort({MethodChannel? channel})
    : _channel = channel ?? _defaultChannel {
    if (isSupported) {
      _channel.setMethodCallHandler(_handleNativeCall);
    }
  }

  @override
  bool get isSupported => isDeepLinksSupported;

  @override
  Stream<String> get links => _linksController.stream;

  void _emitOrBuffer(String rawUri) {
    final trimmed = rawUri.trim();
    if (trimmed.isEmpty || _disposed || _linksController.isClosed) return;
    if (_linksController.hasListener) {
      _linksController.add(trimmed);
    } else {
      _bufferedLinks.add(trimmed);
    }
  }

  Future<dynamic> _handleNativeCall(MethodCall call) async {
    if (_disposed) return null;
    if (call.method == 'onDeepLink') {
      final raw = call.arguments;
      if (raw is String) {
        _emitOrBuffer(raw);
      }
    }
    return null;
  }

  @override
  Future<void> checkPendingLinks() async {
    if (!isSupported || _disposed) return;
    if (_bufferedLinks.isNotEmpty &&
        _linksController.hasListener &&
        !_linksController.isClosed) {
      final pending = List<String>.of(_bufferedLinks);
      _bufferedLinks.clear();
      for (final link in pending) {
        if (_disposed || _linksController.isClosed) break;
        _linksController.add(link);
      }
    }
    try {
      final raw = await _channel.invokeMethod<List<Object?>>(
        'consumePendingDeepLinks',
      );
      if (raw == null || raw.isEmpty) return;
      for (final entry in raw) {
        if (entry is String) {
          _emitOrBuffer(entry);
        }
      }
    } on MissingPluginException {
      // No native side in tests or unsupported embeds.
    } on PlatformException {
      // Ignore native lookup errors.
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _bufferedLinks.clear();
    if (isSupported) {
      _channel.setMethodCallHandler(null);
    }
    unawaited(_linksController.close());
  }
}
