import '../models/connection_models.dart';

/// Narrow storage port for Hub connection credentials, active mode, and saved profiles.
abstract interface class ConnectionProfileStorage {
  ConnectionConfig load();
  Future<void> save(ConnectionConfig config);
  Future<void> clearToken();
  HubConnectionMode? loadActiveMode();
  Future<void> saveActiveMode(HubConnectionMode mode);
  List<HubProfile> loadProfiles();
  Future<List<HubProfile>> upsertProfile(HubProfile profile);
  Future<List<HubProfile>> deleteProfile(String id);
}
