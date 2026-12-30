/// Narrow storage port for shell layout, theme, board, and font UI preferences.
abstract interface class UiPreferencesStorage {
  String? loadThemePreference();
  Future<void> saveThemePreference(String mode);

  bool? loadLeftSidebarOpen({String? userId});
  Future<void> saveLeftSidebarOpen(bool open, {String? userId});

  String? loadLastUserId();
  Future<void> saveLastUserId(String? userId);

  double? loadLeftSidebarWidth();
  Future<void> saveLeftSidebarWidth(double width);

  bool? loadRightInspectorOpen();
  Future<void> saveRightInspectorOpen(bool open);

  double? loadRightInspectorWidth();
  Future<void> saveRightInspectorWidth(double width);

  bool? loadConversationMinimapEnabled();
  Future<void> saveConversationMinimapEnabled(bool enabled);

  String? loadBoardViewMode();
  Future<void> saveBoardViewMode(String mode);

  bool? loadBoardShowTokens();
  Future<void> saveBoardShowTokens(bool show);

  bool? loadMainSessionQuietMode();
  Future<void> saveMainSessionQuietMode(bool enabled);

  String? loadMonoFontFamily();
  Future<void> saveMonoFontFamily(String? family);

  double? loadMonoFontSize();
  Future<void> saveMonoFontSize(double size);

  bool? loadOsNotificationsEnabled();
  Future<void> saveOsNotificationsEnabled(bool enabled);

  bool? loadDockBadgeEnabled();
  Future<void> saveDockBadgeEnabled(bool enabled);
}
