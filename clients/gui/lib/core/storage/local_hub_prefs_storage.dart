import '../models/connection_models.dart';

/// Narrow storage port for managed local Hub startup/quit preferences.
abstract interface class LocalHubPrefsStorage {
  LocalHubPreferences loadLocalHubPreferences();
  Future<void> saveLocalHubPreferences(LocalHubPreferences prefs);
}
