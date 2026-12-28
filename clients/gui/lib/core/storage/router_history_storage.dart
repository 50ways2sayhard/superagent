import '../models/hub_models.dart';

/// Narrow storage port for per-Hub Router conversation worklog history.
abstract interface class RouterHistoryStorage {
  List<RouterChatEntry> loadRouterHistory(String hubUrl);
  Future<void> saveRouterHistory(String hubUrl, List<RouterChatEntry> entries);
}
