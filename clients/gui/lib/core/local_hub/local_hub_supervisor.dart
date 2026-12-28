import '../models/connection_models.dart';
import 'local_hub_models.dart';
import 'local_hub_supervisor_stub.dart'
    if (dart.library.io) 'local_hub_supervisor_io.dart'
    as impl;

export 'local_hub_models.dart';

abstract class LocalHubSupervisor {
  bool get isSupported;

  Future<LocalHubInspection> inspect({
    LocalHubPreferences prefs = const LocalHubPreferences(),
    int? portOverride,
  });

  Future<LocalHubActionResult> initialize({
    LocalHubPreferences prefs = const LocalHubPreferences(),
    int? portOverride,
  });

  Future<LocalHubActionResult> ensureRunning({
    LocalHubPreferences prefs = const LocalHubPreferences(),
    int? portOverride,
  });

  Future<LocalHubActionResult> restart({
    LocalHubPreferences prefs = const LocalHubPreferences(),
    int? portOverride,
  });

  Future<LocalHubActionResult> stop({
    LocalHubPreferences prefs = const LocalHubPreferences(),
  });

  Future<ConnectionConfig?> readLocalCredentials({
    LocalHubPreferences prefs = const LocalHubPreferences(),
  });

  Future<String?> readLogTail({
    LocalHubPreferences prefs = const LocalHubPreferences(),
    int maxLines = 30,
  });

  Future<void> syncQuitPolicy({required bool stopOnQuit});

  Future<bool> revealPath(String path);
}

class UnsupportedLocalHubSupervisor implements LocalHubSupervisor {
  const UnsupportedLocalHubSupervisor();

  @override
  bool get isSupported => false;

  @override
  Future<LocalHubInspection> inspect({
    LocalHubPreferences prefs = const LocalHubPreferences(),
    int? portOverride,
  }) async => const LocalHubInspection(supported: false);

  @override
  Future<LocalHubActionResult> initialize({
    LocalHubPreferences prefs = const LocalHubPreferences(),
    int? portOverride,
  }) async =>
      const LocalHubActionResult(ok: false, errorMessage: '当前平台不支持本机托管服务');

  @override
  Future<LocalHubActionResult> ensureRunning({
    LocalHubPreferences prefs = const LocalHubPreferences(),
    int? portOverride,
  }) async =>
      const LocalHubActionResult(ok: false, errorMessage: '当前平台不支持本机托管服务');

  @override
  Future<LocalHubActionResult> restart({
    LocalHubPreferences prefs = const LocalHubPreferences(),
    int? portOverride,
  }) async =>
      const LocalHubActionResult(ok: false, errorMessage: '当前平台不支持本机托管服务');

  @override
  Future<LocalHubActionResult> stop({
    LocalHubPreferences prefs = const LocalHubPreferences(),
  }) async =>
      const LocalHubActionResult(ok: false, errorMessage: '当前平台不支持本机托管服务');

  @override
  Future<ConnectionConfig?> readLocalCredentials({
    LocalHubPreferences prefs = const LocalHubPreferences(),
  }) async => null;

  @override
  Future<String?> readLogTail({
    LocalHubPreferences prefs = const LocalHubPreferences(),
    int maxLines = 30,
  }) async => null;

  @override
  Future<void> syncQuitPolicy({required bool stopOnQuit}) async {}

  @override
  Future<bool> revealPath(String path) async => false;
}

LocalHubSupervisor createDefaultLocalHubSupervisor() =>
    impl.createPlatformLocalHubSupervisor();
