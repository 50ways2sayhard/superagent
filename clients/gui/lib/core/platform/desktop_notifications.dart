import 'dart:async';

import 'package:equatable/equatable.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb, visibleForTesting;
import 'package:flutter/services.dart'
    show MethodCall, MethodChannel, MissingPluginException, PlatformException;

import 'desktop_notifications_stub.dart'
    if (dart.library.js_interop) 'desktop_notifications_web.dart'
    as platform_impl;

/// Tracks whether the desktop application window currently has user focus.
///
/// Kept separate from `ConnectionBloc.state.isForeground` so `inactive`
/// (switching focus to another macOS window) suppresses focused-window banner
/// gating without pausing Hub polling or WebSocket health checks.
class WindowFocusTracker {
  bool _isFocused;

  WindowFocusTracker({bool initialFocused = true})
    : _isFocused = initialFocused;

  bool get isFocused => _isFocused;

  void setFocused(bool focused) {
    _isFocused = focused;
  }
}

/// Test seam: overrides macOS native desktop notification support detection.
@visibleForTesting
bool? debugDesktopNotificationsSupportedOverride;

/// Whether native macOS desktop notifications and dock badges are supported.
bool get isDesktopNotificationsSupported =>
    debugDesktopNotificationsSupportedOverride ??
    (!kIsWeb && defaultTargetPlatform == TargetPlatform.macOS);

/// macOS `UNAuthorizationStatus` mapped into a platform-neutral enum.
enum NotificationPermissionStatus {
  authorized,
  denied,
  notDetermined,
  provisional,
  unsupported;

  bool get isGranted =>
      this == NotificationPermissionStatus.authorized ||
      this == NotificationPermissionStatus.provisional;

  static NotificationPermissionStatus fromWire(String? raw) {
    return switch (raw?.trim()) {
      'authorized' => NotificationPermissionStatus.authorized,
      'denied' => NotificationPermissionStatus.denied,
      'notDetermined' => NotificationPermissionStatus.notDetermined,
      'provisional' => NotificationPermissionStatus.provisional,
      _ => NotificationPermissionStatus.unsupported,
    };
  }

  static NotificationPermissionStatus fromWebPermission(String? raw) {
    return switch (raw?.trim()) {
      'granted' => NotificationPermissionStatus.authorized,
      'denied' => NotificationPermissionStatus.denied,
      'default' => NotificationPermissionStatus.notDetermined,
      _ => NotificationPermissionStatus.unsupported,
    };
  }
}

/// Formats a [DesktopNotificationPayload] body for platforms without a separate
/// subtitle field (such as the browser Web Notification API).
String formatWebNotificationBody(DesktopNotificationPayload payload) {
  final subtitle = payload.subtitle?.trim() ?? '';
  final body = payload.body.trim();
  if (subtitle.isEmpty) return body;
  if (body.isEmpty) return subtitle;
  return '$subtitle · $body';
}

/// Outbound native desktop notification banner payload.
class DesktopNotificationPayload extends Equatable {
  final String id;
  final String title;
  final String? subtitle;
  final String body;
  final String? targetKey;
  final String? targetKind;
  final String? targetId;
  final String? conversationTargetId;
  final bool isTest;

  const DesktopNotificationPayload({
    required this.id,
    required this.title,
    this.subtitle,
    required this.body,
    this.targetKey,
    this.targetKind,
    this.targetId,
    this.conversationTargetId,
    this.isTest = false,
  });

  Map<String, Object?> toChannelArgs() => <String, Object?>{
    'id': id,
    'title': title,
    if (subtitle != null && subtitle!.isNotEmpty) 'subtitle': subtitle,
    'body': body,
    if (targetKey != null && targetKey!.isNotEmpty) 'targetKey': targetKey,
    if (targetKind != null && targetKind!.isNotEmpty) 'targetKind': targetKind,
    if (targetId != null && targetId!.isNotEmpty) 'targetId': targetId,
    if (conversationTargetId != null && conversationTargetId!.isNotEmpty)
      'conversationTargetId': conversationTargetId,
    if (isTest) 'isTest': true,
  };

  @override
  List<Object?> get props => [
    id,
    title,
    subtitle,
    body,
    targetKey,
    targetKind,
    targetId,
    conversationTargetId,
    isTest,
  ];
}

/// Inbound click payload forwarded from macOS `UNUserNotificationCenterDelegate`.
class DesktopNotificationClick extends Equatable {
  final String? targetKey;
  final String? targetKind;
  final String? targetId;
  final String? conversationTargetId;

  const DesktopNotificationClick({
    this.targetKey,
    this.targetKind,
    this.targetId,
    this.conversationTargetId,
  });

  static DesktopNotificationClick? fromChannelArgs(Object? raw) {
    if (raw is! Map) return null;
    String? readString(String key) {
      final value = raw[key];
      if (value is! String) return null;
      final trimmed = value.trim();
      return trimmed.isEmpty ? null : trimmed;
    }

    final targetKey = readString('targetKey');
    final targetKind = readString('targetKind');
    final targetId = readString('targetId');
    final conversationTargetId = readString('conversationTargetId');
    if (targetKey == null &&
        targetKind == null &&
        targetId == null &&
        conversationTargetId == null) {
      return null;
    }
    return DesktopNotificationClick(
      targetKey: targetKey,
      targetKind: targetKind,
      targetId: targetId,
      conversationTargetId: conversationTargetId,
    );
  }

  @override
  List<Object?> get props => [
    targetKey,
    targetKind,
    targetId,
    conversationTargetId,
  ];
}

/// Creates the platform-appropriate [DesktopNotificationsPort]:
/// [WebDesktopNotificationsPort] on Flutter Web and
/// [MethodChannelDesktopNotificationsPort] on native platforms.
DesktopNotificationsPort createDesktopNotificationsPort() =>
    platform_impl.isWebNotificationsRuntime
    ? WebDesktopNotificationsPort()
    : MethodChannelDesktopNotificationsPort();

/// Low-level browser Notification API handle exposed by the Web leaf adapter.
typedef WebNotificationHandle = platform_impl.WebNotificationHandle;

/// Injectable driver for [WebDesktopNotificationsPort], defaulting to the
/// conditionally imported browser Notification API leaf functions.
class WebNotificationsDriver {
  final bool Function() isSupported;
  final String? Function() getPermission;
  final Future<String?> Function() requestPermission;
  final void Function() focusWindow;
  final WebNotificationHandle Function({
    required String title,
    required String body,
    required String tag,
    required void Function() onClick,
    required void Function() onClose,
    required void Function() onError,
  })
  createNotification;

  const WebNotificationsDriver({
    this.isSupported = platform_impl.isWebNotificationsSupported,
    this.getPermission = platform_impl.getWebNotificationPermission,
    this.requestPermission = platform_impl.requestWebNotificationPermission,
    this.focusWindow = platform_impl.focusWebWindow,
    this.createNotification = platform_impl.createWebNotification,
  });
}

/// Browser Web Notification API implementation of [DesktopNotificationsPort].
class WebDesktopNotificationsPort implements DesktopNotificationsPort {
  final WebNotificationsDriver driver;
  final StreamController<DesktopNotificationClick> _clicksController =
      StreamController<DesktopNotificationClick>.broadcast();
  final Map<String, ({int token, WebNotificationHandle handle})>
  _activeNotifications =
      <String, ({int token, WebNotificationHandle handle})>{};
  int _nextToken = 0;
  DesktopNotificationClick? _bufferedClick;
  bool _disposed = false;

  WebDesktopNotificationsPort({this.driver = const WebNotificationsDriver()});

  @override
  bool get isSupported => driver.isSupported();

  @override
  bool get supportsSystemSettings => false;

  @override
  bool get supportsDockBadge => false;

  @override
  bool get supportsAutoPermissionRequest => false;

  @override
  Stream<DesktopNotificationClick> get clicks => _clicksController.stream;

  @visibleForTesting
  int get debugActiveNotificationCount => _activeNotifications.length;

  void _emitOrBufferClick(DesktopNotificationClick click) {
    if (_disposed || _clicksController.isClosed) return;
    if (_clicksController.hasListener) {
      _clicksController.add(click);
    } else {
      _bufferedClick = click;
    }
  }

  @override
  Future<NotificationPermissionStatus> getPermissionStatus() async {
    if (!isSupported) return NotificationPermissionStatus.unsupported;
    try {
      return NotificationPermissionStatus.fromWebPermission(
        driver.getPermission(),
      );
    } catch (_) {
      return NotificationPermissionStatus.unsupported;
    }
  }

  @override
  Future<NotificationPermissionStatus> requestPermission() async {
    if (!isSupported) return NotificationPermissionStatus.unsupported;
    try {
      final result = await driver.requestPermission();
      return NotificationPermissionStatus.fromWebPermission(result);
    } catch (_) {
      return getPermissionStatus();
    }
  }

  @override
  Future<bool> showNotification(DesktopNotificationPayload payload) async {
    if (!isSupported || _disposed) return false;
    try {
      final status = NotificationPermissionStatus.fromWebPermission(
        driver.getPermission(),
      );
      if (!status.isGranted) return false;

      final existing = _activeNotifications.remove(payload.id);
      if (existing != null) {
        existing.handle.close();
      }

      final token = ++_nextToken;
      WebNotificationHandle? handle;
      handle = driver.createNotification(
        title: payload.title,
        body: formatWebNotificationBody(payload),
        tag: payload.id,
        onClick: () {
          driver.focusWindow();
          if (_activeNotifications[payload.id]?.token == token) {
            _activeNotifications.remove(payload.id);
          }
          handle?.close();
          final click = DesktopNotificationClick(
            targetKey: payload.targetKey,
            targetKind: payload.targetKind,
            targetId: payload.targetId,
            conversationTargetId: payload.conversationTargetId,
          );
          if (click.targetKey != null ||
              click.targetKind != null ||
              click.targetId != null ||
              click.conversationTargetId != null) {
            _emitOrBufferClick(click);
          }
        },
        onClose: () {
          handle?.clearHandlers();
          if (_activeNotifications[payload.id]?.token == token) {
            _activeNotifications.remove(payload.id);
          }
        },
        onError: () {
          handle?.clearHandlers();
          if (_activeNotifications[payload.id]?.token == token) {
            _activeNotifications.remove(payload.id);
          }
        },
      );
      _activeNotifications[payload.id] = (token: token, handle: handle);

      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> setDockBadge(int count) async {}

  @override
  Future<void> removeDeliveredNotifications(List<String> ids) async {
    if (ids.isEmpty) return;
    for (final id in ids) {
      final entry = _activeNotifications.remove(id);
      entry?.handle.close();
    }
  }

  @override
  Future<bool> openSystemSettings() async => false;

  @override
  Future<void> checkPendingClick() async {
    if (_disposed) return;
    final buffered = _bufferedClick;
    if (buffered != null &&
        _clicksController.hasListener &&
        !_clicksController.isClosed) {
      _bufferedClick = null;
      _clicksController.add(buffered);
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _bufferedClick = null;
    for (final entry in _activeNotifications.values) {
      entry.handle.close();
    }
    _activeNotifications.clear();
    unawaited(_clicksController.close());
  }
}

/// Narrow platform port for desktop/browser notifications and dock tile badges.
abstract interface class DesktopNotificationsPort {
  bool get isSupported;

  bool get supportsSystemSettings;

  bool get supportsDockBadge;

  bool get supportsAutoPermissionRequest;

  Stream<DesktopNotificationClick> get clicks;

  Future<NotificationPermissionStatus> getPermissionStatus();

  Future<NotificationPermissionStatus> requestPermission();

  Future<bool> showNotification(DesktopNotificationPayload payload);

  Future<void> setDockBadge(int count);

  Future<void> removeDeliveredNotifications(List<String> ids);

  Future<bool> openSystemSettings();

  Future<void> checkPendingClick();

  void dispose();
}

/// Safe no-op implementation for unsupported platforms (Web, Linux, Windows)
/// and tests that mount shell widgets without injecting a notification port.
class NoopDesktopNotificationsPort implements DesktopNotificationsPort {
  const NoopDesktopNotificationsPort();

  @override
  bool get isSupported => false;

  @override
  bool get supportsSystemSettings => false;

  @override
  bool get supportsDockBadge => false;

  @override
  bool get supportsAutoPermissionRequest => false;

  @override
  Stream<DesktopNotificationClick> get clicks =>
      const Stream<DesktopNotificationClick>.empty();

  @override
  Future<NotificationPermissionStatus> getPermissionStatus() async =>
      NotificationPermissionStatus.unsupported;

  @override
  Future<NotificationPermissionStatus> requestPermission() async =>
      NotificationPermissionStatus.unsupported;

  @override
  Future<bool> showNotification(DesktopNotificationPayload payload) async =>
      false;

  @override
  Future<void> setDockBadge(int count) async {}

  @override
  Future<void> removeDeliveredNotifications(List<String> ids) async {}

  @override
  Future<bool> openSystemSettings() async => false;

  @override
  Future<void> checkPendingClick() async {}

  @override
  void dispose() {}
}

/// macOS `superagent/notifications` MethodChannel implementation.
class MethodChannelDesktopNotificationsPort
    implements DesktopNotificationsPort {
  static const MethodChannel _defaultChannel = MethodChannel(
    'superagent/notifications',
  );

  final MethodChannel _channel;
  final StreamController<DesktopNotificationClick> _clicksController =
      StreamController<DesktopNotificationClick>.broadcast();
  DesktopNotificationClick? _bufferedClick;
  bool _disposed = false;

  MethodChannelDesktopNotificationsPort({MethodChannel? channel})
    : _channel = channel ?? _defaultChannel {
    if (isSupported) {
      _channel.setMethodCallHandler(_handleNativeCall);
    }
  }

  @override
  bool get isSupported => isDesktopNotificationsSupported;

  @override
  bool get supportsSystemSettings => isSupported;

  @override
  bool get supportsDockBadge => isSupported;

  @override
  bool get supportsAutoPermissionRequest => isSupported;

  @override
  Stream<DesktopNotificationClick> get clicks => _clicksController.stream;

  void _emitOrBufferClick(DesktopNotificationClick click) {
    if (_disposed || _clicksController.isClosed) return;
    if (_clicksController.hasListener) {
      _clicksController.add(click);
    } else {
      _bufferedClick = click;
    }
  }

  Future<dynamic> _handleNativeCall(MethodCall call) async {
    if (_disposed) return null;
    if (call.method == 'onNotificationClicked') {
      final click = DesktopNotificationClick.fromChannelArgs(call.arguments);
      if (click != null) {
        _emitOrBufferClick(click);
      }
    }
    return null;
  }

  @override
  Future<NotificationPermissionStatus> getPermissionStatus() async {
    if (!isSupported) return NotificationPermissionStatus.unsupported;
    try {
      final raw = await _channel.invokeMethod<String>('getPermissionStatus');
      return NotificationPermissionStatus.fromWire(raw);
    } on MissingPluginException {
      return NotificationPermissionStatus.unsupported;
    } on PlatformException {
      return NotificationPermissionStatus.unsupported;
    }
  }

  @override
  Future<NotificationPermissionStatus> requestPermission() async {
    if (!isSupported) return NotificationPermissionStatus.unsupported;
    try {
      final raw = await _channel.invokeMethod<String>('requestPermission');
      return NotificationPermissionStatus.fromWire(raw);
    } on MissingPluginException {
      return NotificationPermissionStatus.unsupported;
    } on PlatformException {
      return NotificationPermissionStatus.unsupported;
    }
  }

  @override
  Future<bool> showNotification(DesktopNotificationPayload payload) async {
    if (!isSupported) return false;
    try {
      final sent = await _channel.invokeMethod<bool>(
        'showNotification',
        payload.toChannelArgs(),
      );
      return sent == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<void> setDockBadge(int count) async {
    if (!isSupported) return;
    final clamped = count < 0 ? 0 : count;
    try {
      await _channel.invokeMethod<void>('setDockBadge', <String, Object>{
        'count': clamped,
      });
    } on MissingPluginException {
      // No native side in tests or non-macOS embeds.
    } on PlatformException {
      // Ignore transient dock tile errors.
    }
  }

  @override
  Future<void> removeDeliveredNotifications(List<String> ids) async {
    if (!isSupported || ids.isEmpty) return;
    try {
      await _channel.invokeMethod<void>(
        'removeDeliveredNotifications',
        <String, Object>{'ids': ids},
      );
    } on MissingPluginException {
      // No native side in tests or non-macOS embeds.
    } on PlatformException {
      // Ignore transient Notification Center errors.
    }
  }

  @override
  Future<bool> openSystemSettings() async {
    if (!isSupported) return false;
    try {
      final opened = await _channel.invokeMethod<bool>('openSystemSettings');
      return opened == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<void> checkPendingClick() async {
    if (!isSupported || _disposed) return;
    final buffered = _bufferedClick;
    if (buffered != null &&
        _clicksController.hasListener &&
        !_clicksController.isClosed) {
      _bufferedClick = null;
      _clicksController.add(buffered);
    }
    try {
      final raw = await _channel.invokeMethod<Object?>(
        'consumePendingNotificationClick',
      );
      final click = DesktopNotificationClick.fromChannelArgs(raw);
      if (click != null) {
        _emitOrBufferClick(click);
      }
    } on MissingPluginException {
      // No native side in tests or non-macOS embeds.
    } on PlatformException {
      // Ignore native lookup errors.
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _bufferedClick = null;
    if (isSupported) {
      _channel.setMethodCallHandler(null);
    }
    unawaited(_clicksController.close());
  }
}
