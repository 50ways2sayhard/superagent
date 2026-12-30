import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart' as web;

import 'desktop_notifications.dart';

DesktopNotificationsPort createPlatformDesktopNotificationsPort() =>
    WebDesktopNotificationsPort();

/// Browser Web Notification API implementation of [DesktopNotificationsPort].
class WebDesktopNotificationsPort implements DesktopNotificationsPort {
  final StreamController<DesktopNotificationClick> _clicksController =
      StreamController<DesktopNotificationClick>.broadcast();
  final Map<String, web.Notification> _activeNotifications =
      <String, web.Notification>{};
  DesktopNotificationClick? _bufferedClick;
  bool _disposed = false;

  @override
  bool get isSupported {
    try {
      return web.window.isSecureContext && globalContext.has('Notification');
    } catch (_) {
      return false;
    }
  }

  @override
  bool get supportsSystemSettings => false;

  @override
  bool get supportsDockBadge => false;

  @override
  bool get supportsAutoPermissionRequest => false;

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

  @override
  Future<NotificationPermissionStatus> getPermissionStatus() async {
    if (!isSupported) return NotificationPermissionStatus.unsupported;
    try {
      return NotificationPermissionStatus.fromWebPermission(
        web.Notification.permission,
      );
    } catch (_) {
      return NotificationPermissionStatus.unsupported;
    }
  }

  @override
  Future<NotificationPermissionStatus> requestPermission() async {
    if (!isSupported) return NotificationPermissionStatus.unsupported;
    try {
      final result = await web.Notification.requestPermission().toDart;
      return NotificationPermissionStatus.fromWebPermission(result.toDart);
    } catch (_) {
      return getPermissionStatus();
    }
  }

  @override
  Future<bool> showNotification(DesktopNotificationPayload payload) async {
    if (!isSupported || _disposed) return false;
    try {
      final status = NotificationPermissionStatus.fromWebPermission(
        web.Notification.permission,
      );
      if (!status.isGranted) return false;

      final existing = _activeNotifications.remove(payload.id);
      if (existing != null) {
        try {
          existing.close();
        } catch (_) {
          // Ignore errors closing a superseded notification.
        }
      }

      final notification = web.Notification(
        payload.title,
        web.NotificationOptions(
          body: formatWebNotificationBody(payload),
          tag: payload.id,
        ),
      );
      _activeNotifications[payload.id] = notification;

      notification.onclick = (web.Event _) {
        try {
          web.window.focus();
        } catch (_) {
          // Ignore focus errors when browser restricts programmatic focus.
        }
        try {
          notification.close();
        } catch (_) {
          // Ignore errors closing clicked notification.
        }
        if (identical(_activeNotifications[payload.id], notification)) {
          _activeNotifications.remove(payload.id);
        }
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
      }.toJS;

      notification.onclose = (web.Event _) {
        if (identical(_activeNotifications[payload.id], notification)) {
          _activeNotifications.remove(payload.id);
        }
      }.toJS;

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
      final notification = _activeNotifications.remove(id);
      if (notification == null) continue;
      try {
        notification.close();
      } catch (_) {
        // Ignore errors closing already-dismissed notifications.
      }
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
    for (final notification in _activeNotifications.values) {
      try {
        notification.close();
      } catch (_) {
        // Ignore close errors during teardown.
      }
    }
    _activeNotifications.clear();
    unawaited(_clicksController.close());
  }
}
