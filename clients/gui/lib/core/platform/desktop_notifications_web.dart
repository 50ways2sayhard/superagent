import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart' as web;

typedef WebNotificationHandle = ({
  void Function() clearHandlers,
  void Function() close,
});

bool get isWebNotificationsRuntime => true;

bool isWebNotificationsSupported() {
  try {
    return web.window.isSecureContext &&
        globalContext.has('Notification') &&
        !globalContext['Notification'].isUndefinedOrNull;
  } catch (_) {
    return false;
  }
}

String? getWebNotificationPermission() {
  try {
    return web.Notification.permission;
  } catch (_) {
    return null;
  }
}

Future<String?> requestWebNotificationPermission() async {
  final result = await web.Notification.requestPermission().toDart;
  return result.toDart;
}

void focusWebWindow() {
  try {
    web.window.focus();
  } catch (_) {
    // Ignore focus errors when browser restricts programmatic focus.
  }
}

void _clearHandlers(web.Notification notification) {
  try {
    notification.onclick = null;
    notification.onclose = null;
    notification.onerror = null;
  } catch (_) {
    // Ignore errors clearing handlers on a closed/detached notification.
  }
}

WebNotificationHandle createWebNotification({
  required String title,
  required String body,
  required String tag,
  required void Function() onClick,
  required void Function() onClose,
  required void Function() onError,
}) {
  final notification = web.Notification(
    title,
    web.NotificationOptions(body: body, tag: tag),
  );
  notification.onclick = (web.Event _) {
    onClick();
  }.toJS;
  notification.onclose = (web.Event _) {
    onClose();
  }.toJS;
  notification.onerror = (web.Event _) {
    onError();
  }.toJS;
  return (
    clearHandlers: () => _clearHandlers(notification),
    close: () {
      _clearHandlers(notification);
      try {
        notification.close();
      } catch (_) {
        // Ignore errors closing an already-dismissed notification.
      }
    },
  );
}
