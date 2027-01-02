/// Centralized runtime defaults for the SuperAgent GUI client.
abstract final class AppDefaults {
  static const String defaultHubUrl = 'http://127.0.0.1:8787';
  static const String defaultDataDirDisplay = '~/.superagent';
  static const Duration defaultHealthCheckInterval = Duration(seconds: 10);
  static const Duration defaultPollInterval = Duration(seconds: 3);
  static const Duration defaultConnectedPollInterval = Duration(seconds: 20);
  static const Duration defaultAutoFixPollInterval = Duration(seconds: 30);
  static const Duration defaultTerminalReconnectDelay = Duration(seconds: 2);
  static const Duration defaultTerminalReconnectMaxDelay = Duration(
    seconds: 30,
  );
  static const int defaultTerminalReconnectMaxAttempts = 5;
  static const Duration defaultRequestTimeout = Duration(seconds: 30);
  static const Duration defaultHealthTimeout = Duration(seconds: 10);
  static const Duration defaultLongPollTimeoutBuffer = Duration(seconds: 10);
  static const Duration defaultWsReconnectBaseDelay = Duration(seconds: 1);
  static const Duration defaultWsReconnectMaxDelay = Duration(seconds: 30);
  static const int defaultRouterHistoryLimit = 50;
}
