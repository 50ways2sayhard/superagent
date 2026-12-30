typedef WebNotificationHandle = ({
  void Function() clearHandlers,
  void Function() close,
});

bool get isWebNotificationsRuntime => false;

bool isWebNotificationsSupported() => false;

String? getWebNotificationPermission() => null;

Future<String?> requestWebNotificationPermission() async => null;

void focusWebWindow() {}

WebNotificationHandle createWebNotification({
  required String title,
  required String body,
  required String tag,
  required void Function() onClick,
  required void Function() onClose,
  required void Function() onError,
}) {
  throw UnsupportedError(
    'Web notifications are only available on Flutter Web.',
  );
}
