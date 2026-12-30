import 'package:equatable/equatable.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/models/hub_models.dart';
import '../../../data/sync/connection_session_port.dart';
import '../../../data/sync/hub_sync_coordinator.dart';

/// Kinds of tabs the Right Dock can host.
enum RightPanelTabKind {
  plan('计划产出与任务'),
  ticket('工单详情'),
  context('当前上下文'),
  files('文件浏览器'),
  diff('Git Diff'),
  terminal('终端'),
  preview('预览');

  final String label;

  const RightPanelTabKind(this.label);
}

class RightPanelTab extends Equatable {
  static const planIdConst = 'plan';
  static const ticketIdConst = 'ticket';
  static const contextId = 'context';

  final String id;
  final RightPanelTabKind kind;
  final bool pinned;
  final int? planId;
  final String? ticketId;
  final String? rootPath;
  final String? projectName;
  final List<GitDiffTarget> diffTargets;
  final String? diffLabel;
  final int? diffPlanId;
  final String? diffTicketId;
  final String? previewFilePath;
  final String? previewUrl;
  final String? previewServerName;
  final int? highlightStartLine;
  final int? highlightEndLine;
  final int openSeq;
  final String? oscTitle;
  final String? customTitle;
  final String? terminalSessionId;
  final String? pendingCommand;
  final int pendingCommandSeq;
  final int ordinal;

  const RightPanelTab({
    required this.id,
    required this.kind,
    this.pinned = false,
    this.planId,
    this.ticketId,
    this.rootPath,
    this.projectName,
    this.diffTargets = const [],
    this.diffLabel,
    this.diffPlanId,
    this.diffTicketId,
    this.previewFilePath,
    this.previewUrl,
    this.previewServerName,
    this.highlightStartLine,
    this.highlightEndLine,
    this.openSeq = 0,
    this.oscTitle,
    this.customTitle,
    this.terminalSessionId,
    this.pendingCommand,
    this.pendingCommandSeq = 0,
    this.ordinal = 0,
  });

  bool get isContextual =>
      kind == RightPanelTabKind.plan || kind == RightPanelTabKind.ticket;

  factory RightPanelTab.plan(int planId) => RightPanelTab(
    id: planIdConst,
    kind: RightPanelTabKind.plan,
    planId: planId,
  );

  factory RightPanelTab.ticket(String ticketId) => RightPanelTab(
    id: ticketIdConst,
    kind: RightPanelTabKind.ticket,
    ticketId: ticketId,
  );

  factory RightPanelTab.context() =>
      const RightPanelTab(id: contextId, kind: RightPanelTabKind.context);

  RightPanelTab copyWith({
    int? planId,
    bool clearPlanId = false,
    String? ticketId,
    bool clearTicketId = false,
    String? rootPath,
    String? projectName,
    List<GitDiffTarget>? diffTargets,
    String? diffLabel,
    bool clearDiffLabel = false,
    int? diffPlanId,
    bool clearDiffPlanId = false,
    String? diffTicketId,
    bool clearDiffTicketId = false,
    String? previewFilePath,
    bool clearPreviewFilePath = false,
    String? previewUrl,
    bool clearPreviewUrl = false,
    String? previewServerName,
    bool clearPreviewServerName = false,
    int? highlightStartLine,
    int? highlightEndLine,
    bool clearHighlight = false,
    int? openSeq,
    String? oscTitle,
    bool clearOscTitle = false,
    String? customTitle,
    bool clearCustomTitle = false,
    String? terminalSessionId,
    String? pendingCommand,
    bool clearPendingCommand = false,
    int? pendingCommandSeq,
    int? ordinal,
  }) {
    return RightPanelTab(
      id: id,
      kind: kind,
      pinned: pinned,
      planId: clearPlanId ? null : (planId ?? this.planId),
      ticketId: clearTicketId ? null : (ticketId ?? this.ticketId),
      rootPath: rootPath ?? this.rootPath,
      projectName: projectName ?? this.projectName,
      diffTargets: diffTargets ?? this.diffTargets,
      diffLabel: clearDiffLabel ? null : (diffLabel ?? this.diffLabel),
      diffPlanId: clearDiffPlanId ? null : (diffPlanId ?? this.diffPlanId),
      diffTicketId: clearDiffTicketId
          ? null
          : (diffTicketId ?? this.diffTicketId),
      previewFilePath: clearPreviewFilePath
          ? null
          : (previewFilePath ?? this.previewFilePath),
      previewUrl: clearPreviewUrl ? null : (previewUrl ?? this.previewUrl),
      previewServerName: clearPreviewServerName
          ? null
          : (previewServerName ?? this.previewServerName),
      highlightStartLine: clearHighlight
          ? null
          : (highlightStartLine ?? this.highlightStartLine),
      highlightEndLine: clearHighlight
          ? null
          : (highlightEndLine ?? this.highlightEndLine),
      openSeq: openSeq ?? this.openSeq,
      oscTitle: clearOscTitle ? null : (oscTitle ?? this.oscTitle),
      customTitle: clearCustomTitle ? null : (customTitle ?? this.customTitle),
      terminalSessionId: terminalSessionId ?? this.terminalSessionId,
      pendingCommand: clearPendingCommand
          ? null
          : (pendingCommand ?? this.pendingCommand),
      pendingCommandSeq: pendingCommandSeq ?? this.pendingCommandSeq,
      ordinal: ordinal ?? this.ordinal,
    );
  }

  @override
  List<Object?> get props => [
    id,
    kind,
    pinned,
    planId,
    ticketId,
    rootPath,
    projectName,
    diffTargets,
    diffLabel,
    diffPlanId,
    diffTicketId,
    previewFilePath,
    previewUrl,
    previewServerName,
    highlightStartLine,
    highlightEndLine,
    openSeq,
    oscTitle,
    customTitle,
    terminalSessionId,
    pendingCommand,
    pendingCommandSeq,
    ordinal,
  ];
}

class RightDockState extends Equatable {
  static const int maxDynamicTabs = 8;
  static const int maxTerminalTabs = 4;

  final List<RightPanelTab> tabs;
  final String activeTabId;

  const RightDockState({this.tabs = const [], this.activeTabId = ''});

  factory RightDockState.initial() => const RightDockState();

  bool get isEmpty => tabs.isEmpty;

  int get dynamicTabCount => tabs.where((t) => !t.isContextual).length;

  int get terminalTabCount =>
      tabs.where((t) => t.kind == RightPanelTabKind.terminal).length;

  bool get canAddFilesTab => dynamicTabCount < maxDynamicTabs;

  bool get canAddDiffTab => dynamicTabCount < maxDynamicTabs;

  bool get canAddContextTab => tabById(RightPanelTab.contextId) == null;

  bool get canAddTerminalTab =>
      dynamicTabCount < maxDynamicTabs && terminalTabCount < maxTerminalTabs;

  bool get canAddPreviewTab => dynamicTabCount < maxDynamicTabs;

  RightPanelTab? get activeTab {
    if (tabs.isEmpty) return null;
    for (final t in tabs) {
      if (t.id == activeTabId) return t;
    }
    return tabs.first;
  }

  int get activeIndex {
    if (tabs.isEmpty) return 0;
    final idx = tabs.indexWhere((t) => t.id == activeTabId);
    return idx < 0 ? 0 : idx;
  }

  RightPanelTab? tabById(String id) {
    for (final tab in tabs) {
      if (tab.id == id) return tab;
    }
    return null;
  }

  RightDockState copyWith({List<RightPanelTab>? tabs, String? activeTabId}) {
    return RightDockState(
      tabs: tabs ?? this.tabs,
      activeTabId: activeTabId ?? this.activeTabId,
    );
  }

  @override
  List<Object?> get props => [tabs, activeTabId];
}

String _basename(String path) {
  final trimmed = path.trim();
  if (trimmed.isEmpty) return '';
  final segments = trimmed.split('/').where((s) => s.isNotEmpty).toList();
  return segments.isEmpty ? '' : segments.last;
}

List<String> _pathSegments(String path) =>
    path.trim().split('/').where((s) => s.isNotEmpty).toList();

/// Resolves the default working directory context for new files/terminal
/// tabs: the selected ticket's project wins, then the sidebar project scope
/// filter, then the first configured local project, then nothing.
({String? path, String? projectName}) resolveDefaultDockContext({
  TicketSummary? selectedTicket,
  String? selectedProjectScope,
  required List<ProjectView> projects,
}) {
  bool usable(ProjectView p) =>
      p.isLocal && p.path != null && p.path!.trim().isNotEmpty;

  ProjectView? match(String? key) {
    final trimmed = key?.trim();
    if (trimmed == null || trimmed.isEmpty) return null;
    for (final p in projects) {
      if (!usable(p)) continue;
      if (p.name == trimmed || (p.id != null && p.id == trimmed)) return p;
    }
    return null;
  }

  final ticket = selectedTicket;
  if (ticket != null) {
    final hit =
        match(ticket.project) ?? match(ticket.projectId) ?? match(ticket.scope);
    if (hit != null) return (path: hit.path, projectName: hit.name);
  }
  final scoped = match(selectedProjectScope);
  if (scoped != null) return (path: scoped.path, projectName: scoped.name);
  for (final p in projects) {
    if (usable(p)) return (path: p.path, projectName: p.name);
  }
  return (path: null, projectName: null);
}

String _locationLabel(RightPanelTab tab) {
  final project = tab.projectName?.trim();
  if (project != null && project.isNotEmpty) return project;
  final root = tab.rootPath;
  if (root != null && root.trim().isNotEmpty) {
    final base = _basename(root);
    if (base.isNotEmpty) return base;
  }
  if (tab.kind == RightPanelTabKind.terminal) return '~';
  if (tab.kind == RightPanelTabKind.diff) return 'Git Diff';
  if (tab.kind == RightPanelTabKind.preview) return '预览';
  return '文件';
}

/// Computes the display title and tooltip of every tab, applying the PRD's
/// disambiguation rules so no two tabs ever render identical titles.
Map<String, ({String title, String tooltip})> resolveRightPanelTabLabels(
  List<RightPanelTab> tabs,
) {
  final result = <String, ({String title, String tooltip})>{};

  // --- files tabs ---
  final filesTabs = tabs.where((t) => t.kind == RightPanelTabKind.files);
  final filesBases = <String, String>{};
  for (final tab in filesTabs) {
    final location = _locationLabel(tab);
    var base = location;
    final preview = tab.previewFilePath;
    if (preview != null && preview.trim().isNotEmpty) {
      final fileName = _basename(preview);
      base = fileName == location ? fileName : '$location · $fileName';
    }
    filesBases[tab.id] = base;
  }
  final filesGroups = <String, List<RightPanelTab>>{};
  for (final tab in filesTabs) {
    filesGroups.putIfAbsent(filesBases[tab.id]!, () => []).add(tab);
  }
  for (final tab in filesTabs) {
    final base = filesBases[tab.id]!;
    final group = filesGroups[base]!;
    var title = base;
    if (group.length >= 2) {
      // Extend the location part with trailing parent segments until every
      // member of the conflicting group is distinct (gui/widgets vs
      // hub/widgets); identical full paths fall back to ` #<ordinal>`.
      String locationPath(RightPanelTab t) {
        final preview = t.previewFilePath;
        final source = (preview != null && preview.trim().isNotEmpty)
            ? preview
            : (t.rootPath ?? '');
        final segments = _pathSegments(source);
        if (preview != null &&
            preview.trim().isNotEmpty &&
            segments.isNotEmpty) {
          // Drop the file name: disambiguation extends the directory part.
          segments.removeLast();
        }
        return segments.join('/');
      }

      String titleFor(RightPanelTab t, String locationLabel) {
        final preview = t.previewFilePath;
        if (preview != null && preview.trim().isNotEmpty) {
          final fileName = _basename(preview);
          return fileName == locationLabel
              ? fileName
              : '$locationLabel · $fileName';
        }
        return locationLabel;
      }

      final locationPaths = {for (final t in group) t.id: locationPath(t)};
      final titles = <String, String>{};
      var depth = 1;
      while (depth <= 64) {
        for (final t in group) {
          final segments = _pathSegments(locationPaths[t.id]!);
          final label = segments.isEmpty
              ? _locationLabel(t)
              : (segments.length <= depth
                    ? segments.join('/')
                    : segments.sublist(segments.length - depth).join('/'));
          titles[t.id] = titleFor(t, label);
        }
        final counts = <String, int>{};
        for (final value in titles.values) {
          counts[value] = (counts[value] ?? 0) + 1;
        }
        if (counts.values.every((c) => c == 1)) break;
        // Give up extending once no member can extend further.
        final maxLen = locationPaths.values
            .map((p) => _pathSegments(p).length)
            .fold(0, (a, b) => a > b ? a : b);
        if (depth > maxLen) break;
        depth++;
      }
      title = titles[tab.id] ?? base;
      final duplicates =
          group.where((t) => (titles[t.id] ?? base) == title).length > 1;
      if (duplicates) {
        title = '$title #${tab.ordinal}';
      }
    }
    final project = tab.projectName?.trim();
    final tooltipPath = tab.previewFilePath ?? tab.rootPath ?? '~';
    result[tab.id] = (
      title: title,
      tooltip:
          '文件 · ${project != null && project.isNotEmpty ? "$project · " : ""}$tooltipPath',
    );
  }

  // --- diff tabs ---
  final diffTabs = tabs.where((t) => t.kind == RightPanelTabKind.diff).toList();
  final diffBases = <String, String>{};
  for (final tab in diffTabs) {
    final customLabel = tab.diffLabel?.trim();
    if (tab.diffTargets.length > 1) {
      diffBases[tab.id] = (customLabel != null && customLabel.isNotEmpty)
          ? customLabel
          : 'Diff · ${tab.diffTargets.length} 仓库';
    } else if (tab.diffTargets.length == 1) {
      final only = tab.diffTargets.first;
      diffBases[tab.id] = (customLabel != null && customLabel.isNotEmpty)
          ? customLabel
          : 'Diff · ${only.displayName}';
    } else {
      final location = _locationLabel(tab);
      diffBases[tab.id] = location == 'Git Diff'
          ? 'Git Diff'
          : 'Diff · $location';
    }
  }
  for (final tab in diffTabs) {
    final base = diffBases[tab.id]!;
    final conflict = diffTabs.any(
      (other) => other.id != tab.id && diffBases[other.id] == base,
    );
    final title = conflict ? '$base #${tab.ordinal}' : base;
    String tooltip;
    if (tab.diffTargets.length > 1) {
      final lines = tab.diffTargets
          .map((t) {
            final spec = t.branchSpecLabel;
            return spec != null && spec.isNotEmpty
                ? '• ${t.displayName} ($spec): ${t.repoPath}'
                : '• ${t.displayName}: ${t.repoPath}';
          })
          .join('\n');
      tooltip = 'Git Diff (${tab.diffTargets.length} 仓库)\n$lines';
    } else if (tab.diffTargets.length == 1) {
      final t = tab.diffTargets.first;
      final spec = t.branchSpecLabel;
      tooltip = spec != null && spec.isNotEmpty
          ? 'Git Diff · ${t.displayName} ($spec) · ${t.repoPath}'
          : 'Git Diff · ${t.displayName} · ${t.repoPath}';
    } else {
      final project = tab.projectName?.trim();
      final tooltipPath = tab.rootPath ?? '~';
      tooltip =
          'Git Diff · ${project != null && project.isNotEmpty ? "$project · " : ""}$tooltipPath';
    }
    result[tab.id] = (title: title, tooltip: tooltip);
  }

  // --- terminal tabs ---
  final terminalTabs = tabs
      .where((t) => t.kind == RightPanelTabKind.terminal)
      .toList();
  final bases = <String, String>{};
  final contexts = <String, String>{};
  for (final tab in terminalTabs) {
    final contextLabel = _locationLabel(tab);
    contexts[tab.id] = contextLabel;
    final custom = tab.customTitle?.trim();
    if (custom != null && custom.isNotEmpty) {
      bases[tab.id] = custom;
    } else {
      final osc = tab.oscTitle?.trim();
      bases[tab.id] = osc != null && osc.isNotEmpty ? osc : contextLabel;
    }
  }
  for (final tab in terminalTabs) {
    final base = bases[tab.id]!;
    final contextLabel = contexts[tab.id]!;
    final conflict = terminalTabs.any(
      (other) =>
          other.id != tab.id &&
          (bases[other.id] == base || contexts[other.id] == contextLabel),
    );
    final title = conflict ? '$base #${tab.ordinal}' : base;
    final osc = tab.oscTitle?.trim();
    result[tab.id] = (
      title: title,
      tooltip:
          '终端 #${tab.ordinal} · ${tab.rootPath ?? "~"}${osc != null && osc.isNotEmpty ? " · $osc" : ""}',
    );
  }

  // --- preview tabs ---
  final previewTabs = tabs
      .where((t) => t.kind == RightPanelTabKind.preview)
      .toList();
  final previewBases = <String, String>{};
  for (final tab in previewTabs) {
    final loc = _locationLabel(tab);
    final server = tab.previewServerName?.trim();
    if (server != null && server.isNotEmpty) {
      previewBases[tab.id] = '预览 · $server';
    } else if (loc != '预览') {
      previewBases[tab.id] = '预览 · $loc';
    } else {
      previewBases[tab.id] = '预览';
    }
  }
  for (final tab in previewTabs) {
    final base = previewBases[tab.id]!;
    final conflict = previewTabs.any(
      (other) => other.id != tab.id && previewBases[other.id] == base,
    );
    final title = conflict ? '$base #${tab.ordinal}' : base;
    final urlPart = tab.previewUrl?.trim();
    result[tab.id] = (
      title: title,
      tooltip:
          '预览 · ${tab.projectName ?? tab.rootPath ?? "~"}${urlPart != null && urlPart.isNotEmpty ? " · $urlPart" : ""}',
    );
  }

  // --- contextual & active context ---
  for (final tab in tabs) {
    if (tab.kind == RightPanelTabKind.plan) {
      result[tab.id] = (title: '计划产出', tooltip: '计划产出与任务（核心产物、步骤报告与任务列表）');
    } else if (tab.kind == RightPanelTabKind.ticket) {
      final tid = tab.ticketId?.trim();
      result[tab.id] = (
        title: (tid != null && tid.isNotEmpty) ? tid : '工单详情',
        tooltip: (tid != null && tid.isNotEmpty) ? '工单详情 · $tid' : '工单详情',
      );
    } else if (tab.kind == RightPanelTabKind.context) {
      result[tab.id] = (title: '当前上下文', tooltip: '当前上下文（Token 水位与会话上下文）');
    }
  }
  return result;
}

/// Owns the Right Dock tab list. Dynamic tabs are reset when the Hub
/// disconnects or the active Hub changes; terminal/file resources behind the
/// closed tabs are released through [onTabClosed] / [onReset].
class RightDockCubit extends Cubit<RightDockState> {
  final void Function(RightPanelTab tab)? onTabClosed;
  final void Function(List<RightPanelTab> closedTabs)? onReset;
  late final HubSyncCoordinator _sync;
  int _nextSerial = 1;
  int _nextTerminalOrdinal = 1;
  int _nextFilesOrdinal = 1;
  int _nextDiffOrdinal = 1;
  int _nextPreviewOrdinal = 1;
  int? _lastSyncedPlanId;

  RightDockCubit({
    required ConnectionSessionPort connection,
    this.onTabClosed,
    this.onReset,
  }) : super(RightDockState.initial()) {
    _sync = HubSyncCoordinator(
      sessionPort: connection,
      onSync: (session, {required bool fresh}) {},
      onReset: _handleConnectionReset,
    );
  }

  void _handleConnectionReset() {
    final closed = state.tabs.toList();
    _lastSyncedPlanId = null;
    if (closed.isEmpty && state.activeTabId.isEmpty) {
      return;
    }
    emit(RightDockState.initial());
    if (closed.isNotEmpty) {
      onReset?.call(closed);
      for (final tab in closed) {
        onTabClosed?.call(tab);
      }
    }
  }

  void selectTab(String id) {
    if (state.tabById(id) == null) return;
    if (state.activeTabId == id) return;
    emit(state.copyWith(activeTabId: id));
  }

  /// Ensures the on-demand Active Context tab exists and activates it.
  RightPanelTab openContextTab() {
    final existing = state.tabById(RightPanelTab.contextId);
    if (existing != null) {
      if (state.activeTabId != existing.id) {
        emit(state.copyWith(activeTabId: existing.id));
      }
      return existing;
    }
    final tab = RightPanelTab.context();
    final insertAt = state.tabs.indexWhere((t) => !t.isContextual);
    final nextTabs = [...state.tabs];
    if (insertAt < 0) {
      nextTabs.add(tab);
    } else {
      nextTabs.insert(insertAt, tab);
    }
    emit(state.copyWith(tabs: nextTabs, activeTabId: tab.id));
    return tab;
  }

  void selectContext() => openContextTab();

  /// Synchronizes the contextual `计划产出与任务` tab with the active plan
  /// detail view. Entering a plan (or switching to another plan) opens and
  /// activates the tab; leaving plan detail removes it.
  void syncPlanContext({required int? planId}) {
    if (planId == null) {
      _lastSyncedPlanId = null;
      final existing = state.tabById(RightPanelTab.planIdConst);
      if (existing == null) return;
      _removeTabWithoutCallback(RightPanelTab.planIdConst);
      return;
    }

    final changedPlan = _lastSyncedPlanId != planId;
    _lastSyncedPlanId = planId;
    final existing = state.tabById(RightPanelTab.planIdConst);
    if (existing != null) {
      if (existing.planId == planId && !changedPlan) return;
      final updated = existing.copyWith(planId: planId);
      final nextTabs = [
        for (final t in state.tabs)
          if (t.id == updated.id) updated else t,
      ];
      emit(
        state.copyWith(
          tabs: nextTabs,
          activeTabId: changedPlan ? updated.id : state.activeTabId,
        ),
      );
      return;
    }
    if (!changedPlan) return;
    openPlanTab(planId: planId, activate: true);
  }

  RightPanelTab openPlanTab({required int planId, bool activate = true}) {
    final existing = state.tabById(RightPanelTab.planIdConst);
    if (existing != null) {
      final updated = existing.copyWith(planId: planId);
      emit(
        state.copyWith(
          tabs: [
            for (final t in state.tabs)
              if (t.id == updated.id) updated else t,
          ],
          activeTabId: activate ? updated.id : state.activeTabId,
        ),
      );
      return updated;
    }
    final tab = RightPanelTab.plan(planId);
    final nextTabs = [tab, ...state.tabs];
    emit(
      state.copyWith(
        tabs: nextTabs,
        activeTabId: activate || state.activeTabId.isEmpty
            ? tab.id
            : state.activeTabId,
      ),
    );
    return tab;
  }

  RightPanelTab openTicketTab(String ticketId, {bool activate = true}) {
    final trimmed = ticketId.trim();
    final existing = state.tabById(RightPanelTab.ticketIdConst);
    if (existing != null) {
      final updated = existing.copyWith(ticketId: trimmed);
      emit(
        state.copyWith(
          tabs: [
            for (final t in state.tabs)
              if (t.id == updated.id) updated else t,
          ],
          activeTabId: activate ? updated.id : state.activeTabId,
        ),
      );
      return updated;
    }
    final tab = RightPanelTab.ticket(trimmed);
    final planIdx = state.tabs.indexWhere(
      (t) => t.kind == RightPanelTabKind.plan,
    );
    final nextTabs = [...state.tabs];
    nextTabs.insert(planIdx >= 0 ? planIdx + 1 : 0, tab);
    emit(
      state.copyWith(
        tabs: nextTabs,
        activeTabId: activate || state.activeTabId.isEmpty
            ? tab.id
            : state.activeTabId,
      ),
    );
    return tab;
  }

  void closeTicketTab() {
    if (state.tabById(RightPanelTab.ticketIdConst) == null) return;
    _removeTabWithoutCallback(RightPanelTab.ticketIdConst);
  }

  void _removeTabWithoutCallback(String id) {
    final index = state.tabs.indexWhere((t) => t.id == id);
    if (index < 0) return;
    final nextTabs = state.tabs.where((t) => t.id != id).toList();
    var nextActive = state.activeTabId;
    if (state.activeTabId == id) {
      if (nextTabs.isEmpty) {
        nextActive = '';
      } else if (index < nextTabs.length) {
        nextActive = nextTabs[index].id;
      } else {
        nextActive = nextTabs.last.id;
      }
    }
    emit(state.copyWith(tabs: nextTabs, activeTabId: nextActive));
  }

  RightPanelTab? openFilesTab({String? rootPath, String? projectName}) {
    if (!state.canAddFilesTab) return null;
    final ordinal = _nextFilesOrdinal++;
    final tab = RightPanelTab(
      id: 'files-${_nextSerial++}',
      kind: RightPanelTabKind.files,
      rootPath: rootPath,
      projectName: projectName,
      ordinal: ordinal,
    );
    emit(state.copyWith(tabs: [...state.tabs, tab], activeTabId: tab.id));
    return tab;
  }

  String _diffSignature(List<GitDiffTarget> targets, String? fallbackRoot) {
    if (targets.isNotEmpty) {
      final keys = targets.map((t) => t.dedupeKey).toList()..sort();
      return keys.join('\n');
    }
    final trimmed = fallbackRoot?.trim().replaceAll(RegExp(r'/+$'), '') ?? '';
    if (trimmed.isEmpty) return '';
    return '$trimmed\x00working\x00\x00\x00';
  }

  RightPanelTab? openDiffTab({
    String? rootPath,
    String? projectName,
    List<GitDiffTarget>? targets,
    String? label,
    int? planId,
    String? ticketId,
    String? focusFilePath,
    int? highlightStartLine,
    int? highlightEndLine,
  }) {
    final trimmedRoot = rootPath?.trim();
    final effectiveRoot = (trimmedRoot != null && trimmedRoot.isNotEmpty)
        ? trimmedRoot
        : '';
    final trimmedProject = projectName?.trim();
    final effectiveProject =
        (trimmedProject != null && trimmedProject.isNotEmpty)
        ? trimmedProject
        : '';
    final trimmedFocusFile = focusFilePath?.trim();
    final effectiveFocusFile =
        (trimmedFocusFile != null && trimmedFocusFile.isNotEmpty)
        ? trimmedFocusFile
        : null;
    final effectiveHighlightStart =
        (highlightStartLine != null && highlightStartLine > 0)
        ? highlightStartLine
        : null;
    final effectiveHighlightEnd = effectiveHighlightStart != null
        ? ((highlightEndLine != null &&
                  highlightEndLine >= effectiveHighlightStart)
              ? highlightEndLine
              : effectiveHighlightStart)
        : null;
    final effectiveTargets = <GitDiffTarget>[];
    final seenKeys = <String>{};
    if (targets != null && targets.isNotEmpty) {
      for (final t in targets) {
        if (t.repoPath.trim().isEmpty) continue;
        final k = t.dedupeKey;
        if (seenKeys.add(k)) effectiveTargets.add(t);
      }
    } else if (effectiveRoot.isNotEmpty) {
      effectiveTargets.add(
        GitDiffTarget(
          label: effectiveProject.isNotEmpty ? effectiveProject : null,
          repoPath: effectiveRoot,
          scope: 'working',
        ),
      );
    }
    final primaryRoot = effectiveTargets.isNotEmpty
        ? effectiveTargets.first.repoPath
        : effectiveRoot;
    final hasRoot = primaryRoot.isNotEmpty;
    final hasProject = effectiveProject.isNotEmpty;
    final sig = _diffSignature(effectiveTargets, primaryRoot);
    final trimmedLabel = label?.trim();
    final effectiveLabel = (trimmedLabel != null && trimmedLabel.isNotEmpty)
        ? trimmedLabel
        : null;
    RightPanelTab? reusableFallback;
    for (final t in state.tabs) {
      if (t.kind != RightPanelTabKind.diff) continue;
      reusableFallback ??= t;
      final existingSig = _diffSignature(t.diffTargets, t.rootPath);
      final sameSignature = sig.isNotEmpty && existingSig == sig;
      final sameProject =
          !hasRoot &&
          sig.isEmpty &&
          hasProject &&
          t.projectName?.trim() == effectiveProject;
      final sameRootWhenFocusing =
          effectiveFocusFile != null &&
          hasRoot &&
          (t.rootPath?.trim() == primaryRoot ||
              t.diffTargets.any((dt) => dt.repoPath.trim() == primaryRoot));
      if (sameSignature || sameProject || sameRootWhenFocusing) {
        final updated = t.copyWith(
          rootPath: hasRoot ? primaryRoot : t.rootPath,
          projectName: hasProject ? effectiveProject : t.projectName,
          diffTargets: effectiveTargets.isNotEmpty && !sameRootWhenFocusing
              ? effectiveTargets
              : t.diffTargets,
          diffLabel: effectiveLabel,
          clearDiffLabel: effectiveLabel == null && t.diffLabel == null,
          diffPlanId: planId,
          diffTicketId: ticketId,
          previewFilePath: effectiveFocusFile,
          clearPreviewFilePath: effectiveFocusFile == null,
          highlightStartLine: effectiveHighlightStart,
          highlightEndLine: effectiveHighlightEnd,
          clearHighlight: effectiveHighlightStart == null,
          openSeq: t.openSeq + 1,
        );
        emit(
          state.copyWith(
            tabs: [
              for (final x in state.tabs)
                if (x.id == t.id) updated else x,
            ],
            activeTabId: updated.id,
          ),
        );
        return updated;
      }
    }
    if (!hasRoot && !hasProject && reusableFallback != null) {
      final t = reusableFallback;
      final updated = t.copyWith(
        previewFilePath: effectiveFocusFile,
        clearPreviewFilePath: effectiveFocusFile == null,
        highlightStartLine: effectiveHighlightStart,
        highlightEndLine: effectiveHighlightEnd,
        clearHighlight: effectiveHighlightStart == null,
        openSeq: t.openSeq + 1,
      );
      emit(
        state.copyWith(
          tabs: [
            for (final x in state.tabs)
              if (x.id == t.id) updated else x,
          ],
          activeTabId: updated.id,
        ),
      );
      return updated;
    }
    if (!state.canAddDiffTab) return null;
    final ordinal = _nextDiffOrdinal++;
    final tab = RightPanelTab(
      id: 'diff-${_nextSerial++}',
      kind: RightPanelTabKind.diff,
      rootPath: hasRoot ? primaryRoot : null,
      projectName: hasProject ? effectiveProject : null,
      diffTargets: effectiveTargets,
      diffLabel: effectiveLabel,
      diffPlanId: planId,
      diffTicketId: ticketId,
      previewFilePath: effectiveFocusFile,
      highlightStartLine: effectiveHighlightStart,
      highlightEndLine: effectiveHighlightEnd,
      openSeq: effectiveFocusFile != null ? 1 : 0,
      ordinal: ordinal,
    );
    emit(state.copyWith(tabs: [...state.tabs, tab], activeTabId: tab.id));
    return tab;
  }

  /// Opens a file preview in the Right Dock, reusing an existing files tab
  /// that already previews [path] or belongs to the same project/root, and
  /// incrementing `openSeq` so repeated jumps to different line numbers
  /// re-trigger scroll + highlight.
  RightPanelTab? openFilePreview({
    required String path,
    String? projectName,
    String? rootPath,
    int? startLine,
    int? endLine,
  }) {
    final normalizedPath = path.trim();
    if (normalizedPath.isEmpty) return null;
    final effectiveEnd = startLine != null ? (endLine ?? startLine) : null;
    final parentDir = () {
      final idx = normalizedPath.lastIndexOf('/');
      return idx > 0 ? normalizedPath.substring(0, idx) : null;
    }();
    final effectiveRoot = rootPath?.trim().isNotEmpty == true
        ? rootPath!.trim()
        : parentDir;

    RightPanelTab? target;
    for (final t in state.tabs) {
      if (t.kind == RightPanelTabKind.files &&
          t.previewFilePath == normalizedPath) {
        target = t;
        break;
      }
    }
    if (target == null &&
        projectName != null &&
        projectName.trim().isNotEmpty) {
      for (final t in state.tabs) {
        if (t.kind == RightPanelTabKind.files && t.projectName == projectName) {
          target = t;
          break;
        }
      }
    }

    if (target != null) {
      final updated = target.copyWith(
        rootPath: effectiveRoot ?? target.rootPath,
        projectName: projectName ?? target.projectName,
        previewFilePath: normalizedPath,
        highlightStartLine: startLine,
        highlightEndLine: effectiveEnd,
        clearHighlight: startLine == null,
        openSeq: target.openSeq + 1,
      );
      emit(
        state.copyWith(
          tabs: [
            for (final t in state.tabs)
              if (t.id == target.id) updated else t,
          ],
          activeTabId: updated.id,
        ),
      );
      return updated;
    }

    if (!state.canAddFilesTab) {
      // Reuse the last files tab if at tab capacity.
      final fallback = state.tabs.lastWhere(
        (t) => t.kind == RightPanelTabKind.files,
        orElse: () => state.tabs.first,
      );
      if (fallback.kind != RightPanelTabKind.files) return null;
      final updated = fallback.copyWith(
        rootPath: effectiveRoot ?? fallback.rootPath,
        projectName: projectName ?? fallback.projectName,
        previewFilePath: normalizedPath,
        highlightStartLine: startLine,
        highlightEndLine: effectiveEnd,
        clearHighlight: startLine == null,
        openSeq: fallback.openSeq + 1,
      );
      emit(
        state.copyWith(
          tabs: [
            for (final t in state.tabs)
              if (t.id == fallback.id) updated else t,
          ],
          activeTabId: updated.id,
        ),
      );
      return updated;
    }

    final ordinal = _nextFilesOrdinal++;
    final tab = RightPanelTab(
      id: 'files-${_nextSerial++}',
      kind: RightPanelTabKind.files,
      rootPath: effectiveRoot,
      projectName: projectName,
      previewFilePath: normalizedPath,
      highlightStartLine: startLine,
      highlightEndLine: effectiveEnd,
      openSeq: 1,
      ordinal: ordinal,
    );
    emit(state.copyWith(tabs: [...state.tabs, tab], activeTabId: tab.id));
    return tab;
  }

  RightPanelTab? openDirectory({required String path, String? projectName}) {
    final normalized = path.trim();
    if (normalized.isEmpty) return null;
    for (final t in state.tabs) {
      if (t.kind == RightPanelTabKind.files && t.rootPath == normalized) {
        final updated = t.copyWith(
          clearPreviewFilePath: true,
          clearHighlight: true,
          openSeq: t.openSeq + 1,
        );
        emit(
          state.copyWith(
            tabs: [
              for (final x in state.tabs)
                if (x.id == t.id) updated else x,
            ],
            activeTabId: updated.id,
          ),
        );
        return updated;
      }
    }
    return openFilesTab(rootPath: normalized, projectName: projectName);
  }

  RightPanelTab? openTerminalTab({
    String? cwd,
    String? projectName,
    String? runCommand,
  }) {
    final trimmedCmd = runCommand?.trim();
    final hasCommand = trimmedCmd != null && trimmedCmd.isNotEmpty;
    if (hasCommand && cwd != null && cwd.trim().isNotEmpty) {
      final normalizedCwd = cwd.trim();
      for (final t in state.tabs) {
        if (t.kind == RightPanelTabKind.terminal &&
            t.rootPath?.trim() == normalizedCwd) {
          final updated = t.copyWith(
            pendingCommand: trimmedCmd,
            pendingCommandSeq: t.pendingCommandSeq + 1,
          );
          emit(
            state.copyWith(
              tabs: [
                for (final x in state.tabs)
                  if (x.id == t.id) updated else x,
              ],
              activeTabId: updated.id,
            ),
          );
          return updated;
        }
      }
    }
    if (!state.canAddTerminalTab) return null;
    final ordinal = _nextTerminalOrdinal++;
    final tab = RightPanelTab(
      id: 'terminal-${_nextSerial++}',
      kind: RightPanelTabKind.terminal,
      rootPath: cwd,
      projectName: projectName,
      pendingCommand: hasCommand ? trimmedCmd : null,
      pendingCommandSeq: hasCommand ? 1 : 0,
      ordinal: ordinal,
    );
    emit(state.copyWith(tabs: [...state.tabs, tab], activeTabId: tab.id));
    return tab;
  }

  RightPanelTab? openPreviewTab({
    String? rootPath,
    String? projectName,
    String? url,
    String? serverName,
  }) {
    final normalizedRoot = rootPath?.trim();
    final normalizedProject = projectName?.trim();
    final normalizedUrl = (url != null && isLoopbackPreviewUrl(url))
        ? url.trim()
        : null;
    final normalizedServer = serverName?.trim();

    for (final t in state.tabs) {
      if (t.kind != RightPanelTabKind.preview) continue;
      final sameRoot =
          normalizedRoot != null &&
          normalizedRoot.isNotEmpty &&
          t.rootPath?.trim() == normalizedRoot;
      final sameProject =
          normalizedProject != null &&
          normalizedProject.isNotEmpty &&
          t.projectName?.trim() == normalizedProject;
      if (sameRoot || sameProject) {
        final updated = t.copyWith(
          rootPath: (normalizedRoot != null && normalizedRoot.isNotEmpty)
              ? normalizedRoot
              : t.rootPath,
          projectName:
              (normalizedProject != null && normalizedProject.isNotEmpty)
              ? normalizedProject
              : t.projectName,
          previewUrl: normalizedUrl ?? t.previewUrl,
          previewServerName:
              (normalizedServer != null && normalizedServer.isNotEmpty)
              ? normalizedServer
              : t.previewServerName,
          openSeq: t.openSeq + 1,
        );
        emit(
          state.copyWith(
            tabs: [
              for (final x in state.tabs)
                if (x.id == t.id) updated else x,
            ],
            activeTabId: updated.id,
          ),
        );
        return updated;
      }
    }

    if (!state.canAddPreviewTab) return null;
    final ordinal = _nextPreviewOrdinal++;
    final tab = RightPanelTab(
      id: 'preview-${_nextSerial++}',
      kind: RightPanelTabKind.preview,
      rootPath: (normalizedRoot != null && normalizedRoot.isNotEmpty)
          ? normalizedRoot
          : null,
      projectName: (normalizedProject != null && normalizedProject.isNotEmpty)
          ? normalizedProject
          : null,
      previewUrl: normalizedUrl,
      previewServerName:
          (normalizedServer != null && normalizedServer.isNotEmpty)
          ? normalizedServer
          : null,
      openSeq: 1,
      ordinal: ordinal,
    );
    emit(state.copyWith(tabs: [...state.tabs, tab], activeTabId: tab.id));
    return tab;
  }

  void closeTab(String id) {
    final tab = state.tabById(id);
    if (tab == null || tab.pinned) return;
    final index = state.tabs.indexWhere((t) => t.id == id);
    final nextTabs = state.tabs.where((t) => t.id != id).toList();
    var nextActive = state.activeTabId;
    if (state.activeTabId == id) {
      if (nextTabs.isEmpty) {
        nextActive = '';
      } else if (index < nextTabs.length) {
        nextActive = nextTabs[index].id;
      } else {
        nextActive = nextTabs.last.id;
      }
    }
    emit(state.copyWith(tabs: nextTabs, activeTabId: nextActive));
    onTabClosed?.call(tab);
  }

  void updateTab(
    String id, {
    String? rootPath,
    String? projectName,
    String? previewFilePath,
    bool clearPreviewFilePath = false,
    String? oscTitle,
    bool clearOscTitle = false,
    String? terminalSessionId,
  }) {
    final tab = state.tabById(id);
    if (tab == null) return;
    final updated = tab.copyWith(
      rootPath: rootPath,
      projectName: projectName,
      previewFilePath: previewFilePath,
      clearPreviewFilePath: clearPreviewFilePath,
      oscTitle: oscTitle,
      clearOscTitle: clearOscTitle,
      terminalSessionId: terminalSessionId,
    );
    emit(
      state.copyWith(
        tabs: [
          for (final t in state.tabs)
            if (t.id == id) updated else t,
        ],
      ),
    );
  }

  /// Renames a terminal tab; empty or null clears the custom title, restoring
  /// automatic naming (OSC title / context label).
  void renameTab(String id, String? customTitle) {
    final tab = state.tabById(id);
    if (tab == null) return;
    final trimmed = customTitle?.trim();
    final normalized = trimmed == null || trimmed.isEmpty ? null : trimmed;
    final updated = tab.copyWith(
      customTitle: normalized,
      clearCustomTitle: normalized == null,
    );
    emit(
      state.copyWith(
        tabs: [
          for (final t in state.tabs)
            if (t.id == id) updated else t,
        ],
      ),
    );
  }

  @override
  Future<void> close() async {
    await _sync.dispose();
    return super.close();
  }
}
