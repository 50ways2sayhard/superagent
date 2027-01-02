import 'dart:async';

import '../../../data/sync/connection_session_port.dart';
import 'preview_cubit.dart';

typedef PreviewCubitFactory = PreviewCubit Function({
  required ConnectionSessionPort connection,
  String? projectName,
  String? rootPath,
  String? initialUrl,
  bool isActive,
  Duration logPollFallbackInterval,
});

/// Owns one [PreviewCubit] per dock preview tab, keyed by `RightPanelTab.id`,
/// so collapsing the Right Dock unmounts the native WebView/iframe surface
/// without losing URL history, viewport preset, log drawer state, filters, or
/// buffered server logs.
class PreviewSessionRegistry {
  final ConnectionSessionPort connection;
  final PreviewCubitFactory? cubitFactory;
  final Duration logPollFallbackInterval;
  final Map<String, PreviewCubit> _cubits = {};

  PreviewSessionRegistry({
    required this.connection,
    this.cubitFactory,
    this.logPollFallbackInterval = PreviewCubit.defaultLogPollFallbackInterval,
  });

  PreviewCubit cubitFor({
    required String tabId,
    String? projectName,
    String? rootPath,
    String? initialUrl,
    bool isActive = true,
  }) {
    final existing = _cubits[tabId];
    if (existing != null && !existing.isClosed) {
      return existing;
    }
    final factory = cubitFactory;
    final cubit = factory != null
        ? factory(
            connection: connection,
            projectName: projectName,
            rootPath: rootPath,
            initialUrl: initialUrl,
            isActive: isActive,
            logPollFallbackInterval: logPollFallbackInterval,
          )
        : PreviewCubit(
            connection: connection,
            projectName: projectName,
            rootPath: rootPath,
            initialUrl: initialUrl,
            isActive: isActive,
            logPollFallbackInterval: logPollFallbackInterval,
          );
    _cubits[tabId] = cubit;
    return cubit;
  }

  PreviewCubit? maybeCubitFor(String tabId) => _cubits[tabId];

  bool containsTab(String tabId) => _cubits.containsKey(tabId);

  int get activeCount => _cubits.length;

  void disposeTabById(String tabId) {
    final cubit = _cubits.remove(tabId);
    if (cubit != null) {
      unawaited(cubit.close());
    }
  }

  void disposeAllByIds(Iterable<String> tabIds) {
    for (final id in tabIds) {
      disposeTabById(id);
    }
  }

  void dispose() {
    for (final cubit in _cubits.values.toList()) {
      unawaited(cubit.close());
    }
    _cubits.clear();
  }
}
