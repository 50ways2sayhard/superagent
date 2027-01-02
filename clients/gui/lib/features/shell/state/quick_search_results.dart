import 'package:equatable/equatable.dart';

import '../../../core/models/hub_models.dart';
import '../../plans/state/plan_search_query.dart';
import '../../tickets/state/artifact_search_query.dart';
import '../../tickets/state/ticket_search_query.dart';

enum QuickSearchResultKind { command, ticket, plan, deliverable, applyToWork }

enum QuickSearchCommandId {
  toggleRightDock('toggle_right_dock'),
  newTerminalTab('new_terminal_tab'),
  openPreviewTab('open_preview_tab'),
  focusComposer('focus_composer'),
  showShortcuts('show_shortcuts'),
  toggleTheme('toggle_theme'),
  toggleSidebar('toggle_sidebar'),
  openSettings('open_settings'),
  createTicket('create_ticket');

  final String key;

  const QuickSearchCommandId(this.key);
}

class QuickSearchCommand extends Equatable {
  final QuickSearchCommandId id;
  final String title;
  final String? subtitle;
  final String? shortcutHint;
  final List<String> keywords;

  const QuickSearchCommand({
    required this.id,
    required this.title,
    this.subtitle,
    this.shortcutHint,
    this.keywords = const [],
  });

  @override
  List<Object?> get props => [id, title, subtitle, shortcutHint, keywords];
}

List<QuickSearchCommand> defaultShellQuickSearchCommands({
  bool isMacOs = false,
  bool canCreateTerminal = true,
}) {
  String mod(String mac, String other) => isMacOs ? mac : other;
  return [
    QuickSearchCommand(
      id: QuickSearchCommandId.toggleRightDock,
      title: '切换右侧工作区',
      subtitle: '展开或收起右侧工作区面板',
      shortcutHint: mod('⌘⌥B', 'Ctrl+Alt+B'),
      keywords: const [
        'dock',
        'right',
        'inspector',
        'panel',
        '右侧',
        '工作区',
        '面板',
      ],
    ),
    if (canCreateTerminal)
      QuickSearchCommand(
        id: QuickSearchCommandId.newTerminalTab,
        title: '新建终端标签',
        subtitle: '在右侧工作区打开新终端',
        shortcutHint: mod('⌘J', 'Ctrl+J'),
        keywords: const ['terminal', 'shell', 'pty', 'console', '终端', '命令行'],
      ),
    const QuickSearchCommand(
      id: QuickSearchCommandId.openPreviewTab,
      title: '打开预览',
      subtitle: '在右侧工作区打开本地服务预览',
      keywords: [
        'preview',
        'browser',
        'web',
        'localhost',
        'dev',
        '预览',
        '本地服务',
        '浏览器',
      ],
    ),
    QuickSearchCommand(
      id: QuickSearchCommandId.focusComposer,
      title: '聚焦主会话输入框',
      subtitle: '跳转到对话并聚焦输入胶囊',
      shortcutHint: mod('⌘L', 'Ctrl+L'),
      keywords: const ['composer', 'chat', 'input', 'focus', '对话', '输入框', '聚焦'],
    ),
    QuickSearchCommand(
      id: QuickSearchCommandId.showShortcuts,
      title: '快捷键速查',
      subtitle: '查看所有全局与看板快捷键',
      shortcutHint: mod('⌘/', 'Ctrl+/'),
      keywords: const [
        'shortcuts',
        'keyboard',
        'help',
        'cheatsheet',
        '快捷键',
        '帮助',
        '速查',
      ],
    ),
    const QuickSearchCommand(
      id: QuickSearchCommandId.toggleTheme,
      title: '切换浅色 / 深色主题',
      subtitle: '在浅色与深色外观之间切换',
      keywords: [
        'theme',
        'dark',
        'light',
        'appearance',
        '主题',
        '深色',
        '浅色',
        '外观',
      ],
    ),
    QuickSearchCommand(
      id: QuickSearchCommandId.toggleSidebar,
      title: '切换左侧边栏',
      subtitle: '展开或收起左侧导航栏',
      shortcutHint: mod('⌘\\', 'Ctrl+\\'),
      keywords: const ['sidebar', 'nav', 'fold', 'left', '侧边栏', '导航'],
    ),
    QuickSearchCommand(
      id: QuickSearchCommandId.openSettings,
      title: '打开设置',
      subtitle: '前往项目、模型、角色与外观设置',
      shortcutHint: mod('⌘,', 'Ctrl+,'),
      keywords: const ['settings', 'preferences', 'config', '设置', '偏好'],
    ),
    const QuickSearchCommand(
      id: QuickSearchCommandId.createTicket,
      title: '新建任务',
      subtitle: '打开新建任务弹窗并分配执行器',
      keywords: ['new', 'create', 'task', 'ticket', '新建', '任务', '工单'],
    ),
  ];
}

class QuickSearchItem extends Equatable {
  final QuickSearchResultKind kind;
  final String id;
  final String title;
  final String? subtitle;
  final String? badge;
  final bool matchedByBody;
  final QuickSearchCommand? command;
  final TicketSummary? ticket;
  final PlanSummary? plan;
  final DeliverableView? deliverable;

  const QuickSearchItem({
    required this.kind,
    required this.id,
    required this.title,
    this.subtitle,
    this.badge,
    this.matchedByBody = false,
    this.command,
    this.ticket,
    this.plan,
    this.deliverable,
  });

  @override
  List<Object?> get props => [
    kind,
    id,
    title,
    subtitle,
    badge,
    matchedByBody,
    command,
    ticket,
    plan,
    deliverable,
  ];
}

bool _matchesQuickSearchCommand(QuickSearchCommand command, String rawQuery) {
  final query = rawQuery.trim().toLowerCase();
  if (query.isEmpty) return true;
  final tokens = query
      .split(RegExp(r'\s+'))
      .where((t) => t.isNotEmpty)
      .toList();
  if (tokens.isEmpty) return true;
  final haystack = <String>[
    command.id.key,
    command.title,
    if (command.subtitle != null) command.subtitle!,
    if (command.shortcutHint != null) command.shortcutHint!,
    ...command.keywords,
  ].join(' ').toLowerCase();
  for (final token in tokens) {
    if (!haystack.contains(token)) return false;
  }
  return true;
}

QuickSearchItem _toCommandItem(QuickSearchCommand command) {
  return QuickSearchItem(
    kind: QuickSearchResultKind.command,
    id: 'command:${command.id.key}',
    title: command.title,
    subtitle: command.subtitle,
    badge: command.shortcutHint,
    command: command,
  );
}

/// Counter incremented each time [buildQuickSearchItems] runs.
/// Intended for test verification of memoization and rebuild scoping.
int debugQuickSearchBuildCount = 0;

/// Resets [debugQuickSearchBuildCount] to zero. Intended for tests.
void debugResetQuickSearchBuildCount() {
  debugQuickSearchBuildCount = 0;
}

/// Aggregates and filters commands, tickets, plans, and non-handoff
/// deliverables for the shell-level quick-search overlay, appending a quick
/// action to apply the query to the active Work view search bar.
List<QuickSearchItem> buildQuickSearchItems({
  required String query,
  required List<TicketSummary> tickets,
  required List<PlanSummary> plans,
  required List<DeliverableView> deliverables,
  List<DeliverableView> remoteDeliverables = const [],
  List<QuickSearchCommand> commands = const [],
  String activeWorkTargetLabel = '工作',
  int maxPerGroup = 8,
  int emptyLimitPerGroup = 5,
  int? nowMs,
}) {
  debugQuickSearchBuildCount++;
  final trimmed = query.trim();
  if (trimmed.startsWith('>')) {
    final commandQuery = trimmed.substring(1).trim();
    return commands
        .where((c) => _matchesQuickSearchCommand(c, commandQuery))
        .map(_toCommandItem)
        .toList();
  }

  final effectiveNowMs = nowMs ?? DateTime.now().millisecondsSinceEpoch;
  final limit = trimmed.isEmpty ? emptyLimitPerGroup : maxPerGroup;

  final ticketProjectById = deliverables.isEmpty && remoteDeliverables.isEmpty
      ? const <String, String>{}
      : buildTicketProjectMap(tickets);

  String? resolveProject(DeliverableView d) =>
      resolveDeliverableProject(d, ticketProjectById: ticketProjectById);

  final items = <QuickSearchItem>[];

  // 0. Executable commands matching non-empty query keywords
  if (trimmed.isNotEmpty && commands.isNotEmpty) {
    final matchedCommands = commands
        .where((c) => _matchesQuickSearchCommand(c, trimmed))
        .take(limit);
    for (final c in matchedCommands) {
      items.add(_toCommandItem(c));
    }
  }

  // 1. Tickets
  final parsedTicket = parseTicketSearchQuery(trimmed);
  final matchedTickets = tickets
      .where((t) {
        if (trimmed.isEmpty) return true;
        return matchesTicketSearchQuery(parsedTicket, t, nowMs: effectiveNowMs);
      })
      .take(limit);
  for (final t in matchedTickets) {
    final subtitleParts = <String>[
      t.id,
      if ((t.project?.trim() ?? '').isNotEmpty) t.project!.trim(),
      if ((t.role?.trim() ?? '').isNotEmpty) t.role!.trim(),
    ];
    items.add(
      QuickSearchItem(
        kind: QuickSearchResultKind.ticket,
        id: 'ticket:${t.id}',
        title: t.title.trim().isNotEmpty ? t.title.trim() : t.id,
        subtitle: subtitleParts.join(' · '),
        badge: t.phase.label,
        ticket: t,
      ),
    );
  }

  // 2. Plans
  final parsedPlan = parsePlanSearchQuery(trimmed);
  final matchedPlans = plans
      .where((p) {
        if (trimmed.isEmpty) return true;
        return matchesPlanSearchQuery(parsedPlan, p, nowMs: effectiveNowMs);
      })
      .take(limit);
  for (final p in matchedPlans) {
    final subtitleParts = <String>[
      '#${p.id}',
      if (p.slug.trim().isNotEmpty) p.slug.trim(),
      if ((p.project?.trim() ?? '').isNotEmpty) p.project!.trim(),
    ];
    items.add(
      QuickSearchItem(
        kind: QuickSearchResultKind.plan,
        id: 'plan:${p.id}',
        title: p.title.trim().isNotEmpty ? p.title.trim() : 'Plan #${p.id}',
        subtitle: subtitleParts.join(' · '),
        badge: p.status.label,
        plan: p,
      ),
    );
  }

  // 3. Deliverables (excluding internal handoffs)
  final parsedArtifact = parseArtifactSearchQuery(trimmed);
  final matchedDeliverables = trimmed.isEmpty
      ? deliverables
            .where((d) => d.kind != 'handoff')
            .take(limit)
            .map((d) => ArtifactSearchMatch(deliverable: d))
      : mergeArtifactSearchMatches(
          query: parsedArtifact,
          localArtifacts: deliverables,
          remoteArtifacts: remoteDeliverables,
          resolveProject: resolveProject,
        ).take(limit);
  for (final match in matchedDeliverables) {
    final d = match.deliverable;
    final resolvedProject = resolveProject(d);
    final subtitleParts = <String>[
      if (d.ticketId.trim().isNotEmpty) d.ticketId.trim(),
      if (resolvedProject != null && resolvedProject.isNotEmpty)
        resolvedProject,
      if ((d.role?.trim() ?? '').isNotEmpty) d.role!.trim(),
      if ((d.filePath?.trim() ?? '').isNotEmpty) d.filePath!.trim(),
    ];
    final title = (d.title?.trim().isNotEmpty ?? false)
        ? d.title!.trim()
        : (d.filePath?.trim().isNotEmpty ?? false)
        ? d.filePath!.trim()
        : '产物 #${d.reportId}';
    items.add(
      QuickSearchItem(
        kind: QuickSearchResultKind.deliverable,
        id: 'deliverable:${d.reportId}',
        title: title,
        subtitle: subtitleParts.isEmpty ? null : subtitleParts.join(' · '),
        badge: artifactKindDisplayLabel(artifactPrimaryKindOf(d)),
        matchedByBody: match.matchedByBody,
        deliverable: d,
      ),
    );
  }

  // 4. Quick action: apply query to active Work view search bar
  final actionTitle = trimmed.isEmpty
      ? '在「$activeWorkTargetLabel」搜索栏中筛选'
      : '在「$activeWorkTargetLabel」中筛选「$trimmed」';
  items.add(
    QuickSearchItem(
      kind: QuickSearchResultKind.applyToWork,
      id: 'action:applyToWork',
      title: actionTitle,
      subtitle: '跳转到工作视图并聚焦本地搜索栏',
    ),
  );

  return items;
}
