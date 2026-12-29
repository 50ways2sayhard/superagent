import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/models/fs_models.dart';
import '../../../core/models/governance_models.dart';
import '../../../core/platform/external_editor.dart';
import '../../../core/platform/system_fonts.dart';
import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/widgets/action_feedback.dart';
import '../../../core/widgets/app_icon_button.dart';
import '../../../core/widgets/app_tooltip.dart';
import '../../../core/widgets/focusable_interactive_control.dart';
import '../../../core/widgets/quote_intent_scope.dart';
import '../../connect/state/connection_bloc.dart';
import '../../file_browser/ui/code_syntax_highlighter.dart';
import '../../governance/state/governance_bloc.dart';
import '../../shell/state/right_dock_cubit.dart';
import '../../shell/state/shell_layout_cubit.dart';
import '../../tickets/state/ticket_detail_bloc.dart';
import '../state/diff_parser.dart';
import '../state/git_diff_cubit.dart';
import '../state/review_comment.dart';
import 'git_pr_action_bar.dart';
import 'inline_review_widgets.dart';

/// Responsive breakpoint matching `docs/RIGHT_DOCK_PRD.md:L90`.
const double kGitDiffWideBreakpoint = 640.0;

/// Fixed horizontal chrome width in `_UnifiedDiffLineRow`:
/// old gutter (46) + divider (1) + new gutter (40) + divider (1) + marker (20) + right padding (16).
const double _kUnifiedLineChromeWidth = 124.0;

/// Signature matching [highlightCodeLine] for injectable syntax highlighting.
typedef DiffLineHighlighter = List<TextSpan> Function(
  String line, {
  required String language,
  required TextStyle baseStyle,
  required CodeHighlightPalette palette,
});

/// Built-in Git Diff & PR Review tab hosted inside the Right Dock `IndexedStack`.
class GitDiffTab extends StatefulWidget {
  final RightPanelTab tab;
  final ShellLayoutState layout;
  final GovernanceState gov;
  final void Function(
    String selectedText, {
    required String filePath,
    String? projectName,
  })?
  onQuoteFromFile;
  final bool Function(String message)? onSendReviewBatch;
  final Future<bool> Function(Uri uri)? onLaunchUrl;
  final ExternalEditorPort externalEditor;
  @visibleForTesting
  final DiffLineHighlighter? highlightLine;
  @visibleForTesting
  final VoidCallback? onDiffLineBuilt;

  const GitDiffTab({
    super.key,
    required this.tab,
    required this.layout,
    required this.gov,
    this.onQuoteFromFile,
    this.onSendReviewBatch,
    this.onLaunchUrl,
    this.externalEditor = const PlatformExternalEditorPort(),
    @visibleForTesting this.highlightLine,
    @visibleForTesting this.onDiffLineBuilt,
  });

  @override
  State<GitDiffTab> createState() => _GitDiffTabState();
}

class _ActiveCommentAnchor {
  final String filePath;
  final int flatIndex;
  final int startLine;
  final int endLine;
  final String side;
  final String hunkHeader;
  final String codeSnippet;

  const _ActiveCommentAnchor({
    required this.filePath,
    required this.flatIndex,
    required this.startLine,
    required this.endLine,
    required this.side,
    required this.hunkHeader,
    required this.codeSnippet,
  });

  String get lineLabel =>
      startLine == endLine ? '第 $startLine 行' : '第 $startLine-$endLine 行';
}

class _DiffHighlightCache {
  List<DiffHunk>? _hunks;
  String? _language;
  TextStyle? _baseStyle;
  CodeHighlightPalette? _palette;
  DiffLineHighlighter? _highlighter;
  final Map<String, List<TextSpan>> _spansByContent = {};

  void sync({
    required List<DiffHunk> hunks,
    required String language,
    required TextStyle baseStyle,
    required CodeHighlightPalette palette,
    required DiffLineHighlighter highlighter,
  }) {
    if (identical(_hunks, hunks) &&
        _language == language &&
        _baseStyle == baseStyle &&
        _palette == palette &&
        _highlighter == highlighter) {
      return;
    }
    _spansByContent.clear();
    _hunks = hunks;
    _language = language;
    _baseStyle = baseStyle;
    _palette = palette;
    _highlighter = highlighter;
  }

  List<TextSpan> spansFor(String content) {
    final cached = _spansByContent[content];
    if (cached != null) return cached;
    final computed = (_highlighter ?? highlightCodeLine)(
      content,
      language: _language ?? 'plain',
      baseStyle: _baseStyle ?? const TextStyle(),
      palette: _palette ?? CodeHighlightPalette.forBrightness(Brightness.light),
    );
    _spansByContent[content] = computed;
    return computed;
  }

  void clear() {
    _spansByContent.clear();
    _hunks = null;
  }
}

sealed class _UnifiedDiffItem {
  const _UnifiedDiffItem();
}

final class _UnifiedHunkHeaderItem extends _UnifiedDiffItem {
  final String header;

  const _UnifiedHunkHeaderItem(this.header);
}

final class _UnifiedDiffLineItem extends _UnifiedDiffItem {
  final DiffHunk hunk;
  final DiffLine line;
  final String side;

  const _UnifiedDiffLineItem({
    required this.hunk,
    required this.line,
    required this.side,
  });
}

final class _UnifiedCommentCardItem extends _UnifiedDiffItem {
  final ReviewCommentDraft draft;

  const _UnifiedCommentCardItem(this.draft);
}

final class _UnifiedCommentEditorItem extends _UnifiedDiffItem {
  final _ActiveCommentAnchor anchor;

  const _UnifiedCommentEditorItem(this.anchor);
}

sealed class _SplitDiffItem {
  const _SplitDiffItem();
}

final class _SplitHunkHeaderItem extends _SplitDiffItem {
  final String header;

  const _SplitHunkHeaderItem(this.header);
}

final class _SplitDiffPairItem extends _SplitDiffItem {
  final DiffHunk hunk;
  final SplitDiffRow pair;

  const _SplitDiffPairItem({required this.hunk, required this.pair});
}

final class _SplitCommentCardItem extends _SplitDiffItem {
  final ReviewCommentDraft draft;

  const _SplitCommentCardItem(this.draft);
}

final class _SplitCommentEditorItem extends _SplitDiffItem {
  final _ActiveCommentAnchor anchor;

  const _SplitCommentEditorItem(this.anchor);
}

class _GitDiffTabState extends State<GitDiffTab> {
  late final GitDiffCubit _cubit;
  final ScrollController _filesScrollController = ScrollController();
  final ScrollController _diffVerticalScrollController = ScrollController();
  final ScrollController _diffHorizontalScrollController = ScrollController();
  final FocusNode _tabFocusNode = FocusNode(debugLabel: 'shell.gitDiff.focus');
  final _DiffHighlightCache _highlightCache = _DiffHighlightCache();
  bool _narrowShowingDiff = false;
  _ActiveCommentAnchor? _editingAnchor;
  int _editingCardCount = 0;

  List<DiffHunk>? _measuredHunks;
  TextStyle? _measuredBaseStyle;
  TextScaler? _measuredTextScaler;
  TextDirection? _measuredTextDirection;
  double _cachedUnifiedMaxLineWidth = 0.0;

  List<DiffHunk>? _unifiedItemsHunks;
  List<ReviewCommentDraft>? _unifiedItemsComments;
  String? _unifiedItemsFilePath;
  _ActiveCommentAnchor? _unifiedItemsAnchor;
  List<_UnifiedDiffItem> _cachedUnifiedItems = const [];

  List<DiffHunk>? _splitItemsHunks;
  List<List<SplitDiffRow>>? _splitItemsRows;
  List<ReviewCommentDraft>? _splitItemsComments;
  String? _splitItemsFilePath;
  _ActiveCommentAnchor? _splitItemsAnchor;
  List<_SplitDiffItem> _cachedSplitItems = const [];

  void _handleCardEditingChanged(bool editing) {
    _editingCardCount = (_editingCardCount + (editing ? 1 : -1)).clamp(0, 999);
  }

  bool _hasActiveTextInputFocus() {
    final focusCtx = FocusManager.instance.primaryFocus?.context;
    if (focusCtx == null) return false;
    if (focusCtx.widget is EditableText) return true;
    return focusCtx.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  List<ProjectView> get _localProjects => widget.gov.projects
      .where((p) => p.isLocal && (p.path?.trim().isNotEmpty ?? false))
      .toList();

  @override
  void initState() {
    super.initState();
    _cubit = GitDiffCubit(sessionPort: context.read<ConnectionBloc>());
    unawaited(
      _cubit.initialize(
        initialRoot: widget.tab.rootPath,
        localProjects: _localProjects,
      ),
    );
  }

  @override
  void didUpdateWidget(covariant GitDiffTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nextRoot = widget.tab.rootPath?.trim();
    if (nextRoot != null &&
        nextRoot.isNotEmpty &&
        nextRoot != oldWidget.tab.rootPath?.trim() &&
        nextRoot != _cubit.state.rootPath) {
      unawaited(_cubit.setRootPath(nextRoot));
    }
  }

  @override
  void dispose() {
    _highlightCache.clear();
    _filesScrollController.dispose();
    _diffVerticalScrollController.dispose();
    _diffHorizontalScrollController.dispose();
    _tabFocusNode.dispose();
    unawaited(_cubit.close());
    super.dispose();
  }

  String? _projectNameForPath(String path) {
    final explicit = widget.tab.projectName?.trim();
    if (explicit != null && explicit.isNotEmpty) return explicit;
    for (final p in _localProjects) {
      final root = p.path?.trim();
      if (root != null &&
          root.isNotEmpty &&
          (path == root || path.startsWith('$root/'))) {
        return p.name;
      }
    }
    return null;
  }

  Future<void> _openInIde(String? path) async {
    final target = path?.trim();
    if (target == null || target.isEmpty) return;
    await widget.externalEditor.openInIde(target);
  }

  Future<void> _openExternalUrl(String rawUrl) async {
    final uri = Uri.tryParse(rawUrl.trim());
    if (uri == null || (uri.scheme != 'https' && uri.scheme != 'http')) return;
    final launcher = widget.onLaunchUrl;
    var launched = false;
    try {
      launched = launcher != null
          ? await launcher(uri)
          : await launchUrl(uri, mode: LaunchMode.externalApplication);
    } on PlatformException {
      launched = false;
    }
    if (!launched) {
      await Clipboard.setData(ClipboardData(text: uri.toString()));
      if (mounted) {
        ActionToastScope.maybeOf(context)?.showInfo('无法打开浏览器，已复制链接');
      }
    }
  }

  void _openCommentEditor(
    GitDiffState state,
    DiffHunk hunk,
    DiffLine line, {
    required String side,
  }) {
    final filePath = state.activeDiff?.filePath ?? state.selectedFilePath;
    if (filePath == null || filePath.isEmpty) return;

    final lineNum = side == 'old'
        ? (line.oldLine ?? line.primaryLineNumber ?? 1)
        : (line.newLine ?? line.primaryLineNumber ?? 1);
    var startLine = lineNum;
    var endLine = lineNum;
    var snippet = '${line.marker}${line.content}';

    // If the clicked line is part of an active multi-line selection, anchor
    // the draft to the selected lines on the same side so endLine always
    // matches a rendered diff row.
    if (state.hasLineSelection && state.isLineSelected(line.flatIndex)) {
      final matching = state.selectedLines.where((l) {
        if (side == 'old') {
          return l.kind == DiffLineKind.removed && l.oldLine != null;
        }
        return l.kind != DiffLineKind.removed && l.newLine != null;
      }).toList();
      final nums = matching
          .map((l) => side == 'old' ? l.oldLine! : l.newLine!)
          .toList();
      if (nums.isNotEmpty) {
        nums.sort();
        startLine = nums.first;
        endLine = nums.last;
        snippet = matching.map((l) => '${l.marker}${l.content}').join('\n');
      }
    }

    setState(() {
      _editingAnchor = _ActiveCommentAnchor(
        filePath: filePath,
        flatIndex: line.flatIndex,
        startLine: startLine,
        endLine: endLine,
        side: side,
        hunkHeader: hunk.header,
        codeSnippet: snippet,
      );
    });
  }

  void _submitReviewBatch() {
    final message = _cubit.formatReviewBatch();
    if (message.isEmpty) return;
    var delivered = false;
    final sender = widget.onSendReviewBatch;
    if (sender != null) {
      delivered = sender(message);
    } else if (widget.onQuoteFromFile != null) {
      // Fallback when embedded standalone without onSendReviewBatch.
      final fallbackFile =
          _cubit.state.activeDiff?.absolutePath ??
          _cubit.state.selectedFilePath ??
          '';
      widget.onQuoteFromFile!(
        message,
        filePath: fallbackFile,
        projectName: _projectNameForPath(fallbackFile),
      );
      delivered = true;
    }
    if (delivered) {
      _cubit.clearReviewComments();
      if (mounted) {
        setState(() => _editingAnchor = null);
      }
    }
  }

  Future<void> _handleCommitOrPush(GitDiffState state) async {
    final status = state.status;
    if (status == null) return;
    final detached = state.isDetachedHead;
    final branch = state.effectiveBranch ?? 'HEAD';
    if (status.files.isEmpty) {
      if (detached) return;
      final confirmed = await showPushConfirmDialog(context, branch: branch);
      if (confirmed && mounted) {
        await _cubit.pushBranch(branch: branch);
      }
      return;
    }
    final input = await showCommitAndPushDialog(
      context,
      branch: branch,
      uncommittedCount: status.files.length,
      isDetachedHead: detached,
    );
    if (input == null || !mounted) return;
    await _cubit.commitAndPush(
      message: input.message,
      stageAll: input.stageAll,
      push: detached ? false : input.push,
    );
  }

  Future<void> _handleCreatePr(GitDiffState state) async {
    final branch = state.effectiveBranch ?? 'feature';
    final input = await showCreatePrDialog(
      context,
      branch: branch,
      defaultBaseRef: state.status?.baseRef,
    );
    if (input == null || !mounted) return;
    await _cubit.createPr(
      title: input.title,
      body: input.body,
      baseRef: input.baseRef,
      draft: input.draft,
    );
  }

  Future<void> _handleMergePr(GitDiffState state) async {
    final pr = state.prStatus?.pr;
    if (pr == null) return;
    final input = await showMergePrConfirmDialog(context, pr: pr);
    if (input == null || !mounted) return;
    await _cubit.mergePr(
      prNumber: pr.number,
      method: input.method,
      deleteBranch: input.deleteBranch,
    );
  }

  Future<void> _handleFixChecks(GitDiffState state) async {
    final pr = state.prStatus?.pr;
    if (pr == null) return;
    final failing = pr.checks.where((c) => c.isFailing).toList();
    final summaryNames = failing.isEmpty
        ? 'PR #${pr.number} 存在失败的 CI 检查'
        : failing.map((c) => c.name).join('、');
    final confirmed = await showConfirmActionDialog(
      context,
      title: '发送 CI 修复请求？',
      description: '将向当前任务或工作台发送以下失败检查并请求排查修复：$summaryNames',
      confirmLabel: '发送修复请求',
      cancelLabel: '取消',
    );
    if (!confirmed || !mounted) return;
    final lines = failing.isEmpty
        ? '- Some CI checks are failing on PR #${pr.number}'
        : failing
              .map(
                (c) =>
                    '- **${c.name}** (${c.status})${c.detailsUrl != null ? ': ${c.detailsUrl}' : ''}',
              )
              .join('\n');
    final prompt =
        'Please investigate and fix the failing CI checks on PR #${pr.number} (${pr.url}):\n$lines';
    widget.onSendReviewBatch?.call(prompt);
  }

  Future<void> _handleRevertFile(String filePath) async {
    final confirmed = await showRevertFileConfirmDialog(
      context,
      filePath: filePath,
    );
    if (confirmed && mounted) {
      await _cubit.revertFile(filePath);
    }
  }

  void _quoteSelectedOrActiveDiff(GitDiffState state) {
    final onQuote = widget.onQuoteFromFile;
    final diff = state.activeDiff;
    if (onQuote == null || diff == null) return;
    var lines = state.selectedLines;
    if (lines.isEmpty && state.hunks.isNotEmpty) {
      final firstHunk = state.hunks.first;
      final changed = firstHunk.lines
          .where((l) => l.kind != DiffLineKind.context)
          .take(20)
          .toList();
      lines = changed.isNotEmpty ? changed : firstHunk.lines.take(20).toList();
    }
    final excerpt = formatDiffSelectionQuote(lines);
    if (excerpt.isEmpty) return;
    final filePath = diff.absolutePath.isNotEmpty
        ? diff.absolutePath
        : diff.filePath;
    onQuote(
      excerpt,
      filePath: filePath,
      projectName: _projectNameForPath(filePath),
    );
  }

  TextStyle _monoStyle(BuildContext context, {double? fontSize, Color? color}) {
    final tokens = context.visualTokens;
    return buildMonoTextStyle(
      fontFamilyOverride: widget.layout.monoFontFamily,
      fontSize: fontSize ?? widget.layout.monoFontSize,
      height: 1.45,
      color: color ?? tokens.textPrimary,
    ).copyWith(fontFeatures: const [FontFeature.tabularFigures()]);
  }

  @override
  Widget build(BuildContext context) {
    final isAdmin = context.select<ConnectionBloc?, bool>(
      (b) => b?.state.user?.admin == true,
    );
    final reviewTargetLabel = context.select<TicketDetailBloc?, String>((b) {
      final activeTicket = b?.state.ticket;
      if (activeTicket != null && !activeTicket.phase.isInactive) {
        final ticketLabel = activeTicket.shortName.isNotEmpty
            ? activeTicket.shortName
            : activeTicket.id;
        return '发送到任务 $ticketLabel';
      }
      return '插入工作台输入框';
    });
    return BlocProvider<GitDiffCubit>.value(
      value: _cubit,
      child: BlocBuilder<GitDiffCubit, GitDiffState>(
        buildWhen: (prev, curr) =>
            prev.rootPath != curr.rootPath ||
            prev.scope != curr.scope ||
            prev.viewMode != curr.viewMode ||
            prev.statusLoading != curr.statusLoading ||
            prev.statusError != curr.statusError ||
            prev.status != curr.status ||
            prev.selectedFilePath != curr.selectedFilePath ||
            prev.diffLoading != curr.diffLoading ||
            prev.diffError != curr.diffError ||
            prev.activeDiff != curr.activeDiff ||
            !identical(prev.hunks, curr.hunks) ||
            !identical(prev.reviewComments, curr.reviewComments) ||
            prev.prLoading != curr.prLoading ||
            prev.prStatus != curr.prStatus ||
            prev.prError != curr.prError ||
            prev.mutationBusy != curr.mutationBusy ||
            prev.mutationError != curr.mutationError ||
            prev.mutationNotice != curr.mutationNotice,
        builder: (context, state) {
          return LayoutBuilder(
            builder: (context, constraints) {
              final isWide = constraints.maxWidth >= kGitDiffWideBreakpoint;
              final effectiveMode = isWide
                  ? state.viewMode
                  : GitDiffViewMode.unified;
              void tryShortcutSubmit() {
                if (state.reviewComments.isNotEmpty &&
                    _editingAnchor == null &&
                    _editingCardCount == 0 &&
                    !_hasActiveTextInputFocus()) {
                  _submitReviewBatch();
                }
              }

              return CallbackShortcuts(
                bindings: {
                  const SingleActivator(LogicalKeyboardKey.enter, meta: true):
                      tryShortcutSubmit,
                  const SingleActivator(
                    LogicalKeyboardKey.enter,
                    control: true,
                  ): tryShortcutSubmit,
                },
                child: Focus(
                  focusNode: _tabFocusNode,
                  child: Material(
                    type: MaterialType.transparency,
                    child: Column(
                      key: const Key('shell.gitDiff.root'),
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _buildToolbar(context, state, isWide: isWide),
                        if (state.status?.isGitRepo == true)
                          GitPrActionBar(
                            status: state.status!,
                            prStatus: state.prStatus,
                            prLoading: state.prLoading,
                            prError: state.prError,
                            mutationBusy: state.mutationBusy,
                            mutationError: state.mutationError,
                            mutationNotice: state.mutationNotice,
                            canMutate: isAdmin,
                            isDetachedHead: state.isDetachedHead,
                            onCommitOrPush: () =>
                                unawaited(_handleCommitOrPush(state)),
                            onCreatePr: () => unawaited(_handleCreatePr(state)),
                            onOpenPr: () {
                              final url = state.prStatus?.pr?.url;
                              if (url != null && url.isNotEmpty) {
                                unawaited(_openExternalUrl(url));
                              }
                            },
                            onFixChecks: () =>
                                unawaited(_handleFixChecks(state)),
                            onMergePr: () => unawaited(_handleMergePr(state)),
                            onDismissFeedback: _cubit.dismissMutationFeedback,
                          ),
                        Expanded(
                          child: _buildBody(
                            context,
                            state,
                            isWide: isWide,
                            effectiveMode: effectiveMode,
                            canMutate: isAdmin,
                          ),
                        ),
                        if (state.reviewComments.isNotEmpty)
                          StickyReviewBar(
                            commentCount: state.reviewComments.length,
                            fileCount: state.reviewCommentFileCount,
                            targetLabel: reviewTargetLabel,
                            onSubmit: _submitReviewBatch,
                            onClear: _cubit.clearReviewComments,
                          ),
                      ],
                    ),
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }

  Widget _buildToolbar(
    BuildContext context,
    GitDiffState state, {
    required bool isWide,
  }) {
    final tokens = context.visualTokens;
    final theme = context.theme;
    final ideTarget =
        state.selectedFile?.absolutePath ??
        state.status?.repoRoot ??
        state.rootPath;

    final scopeLabel =
        state.scope == GitDiffScope.base && state.status?.baseRef != null
        ? '基线: ${state.status!.baseRef}'
        : state.scope.label;

    return Container(
      key: const Key('shell.gitDiff.toolbar'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: tokens.panel,
        border: Border(bottom: BorderSide(color: tokens.hairline)),
      ),
      child: Row(
        children: [
          // Scope selector (Working Tree vs Base Branch)
          FPopoverMenu(
            menuAnchor: Alignment.topLeft,
            childAnchor: Alignment.bottomLeft,
            spacing: const FPortalSpacing(4),
            menuBuilder: (menuContext, controller, _) => [
              FItemGroup(
                divider: FItemDivider.none,
                children: [
                  for (final scope in GitDiffScope.values)
                    FItem(
                      key: Key('shell.gitDiff.scope.${scope.wireValue}'),
                      prefix: Icon(
                        scope == state.scope
                            ? FLucideIcons.check
                            : FLucideIcons.gitBranch,
                        size: 14,
                      ),
                      title: Text(scope.label),
                      onPress: () {
                        controller.hide();
                        if (_editingAnchor != null) {
                          setState(() => _editingAnchor = null);
                        }
                        unawaited(_cubit.setScope(scope));
                      },
                    ),
                ],
              ),
            ],
            builder: (ctx, controller, _) => FocusableInteractiveControl(
              key: const Key('shell.gitDiff.scopeButton'),
              semanticLabel: '切换对比范围：$scopeLabel',
              onTap: controller.toggle,
              borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                decoration: BoxDecoration(
                  color: tokens.canvas,
                  borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
                  border: Border.all(color: tokens.borderSubtle),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      scopeLabel,
                      style: theme.typography.body.xs.copyWith(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                        color: tokens.textPrimary,
                      ),
                    ),
                    const SizedBox(width: 4),
                    Icon(
                      FLucideIcons.chevronDown,
                      size: 13,
                      color: tokens.textSecondary,
                    ),
                  ],
                ),
              ),
            ),
          ),
          const Spacer(),
          // Unified | Split toggle (only shown at >= 640px)
          if (isWide) ...[
            Container(
              key: const Key('shell.gitDiff.viewModeToggle'),
              padding: const EdgeInsets.all(2),
              decoration: BoxDecoration(
                color: tokens.hover,
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
                border: Border.all(color: tokens.hairline),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _ModeSegmentButton(
                    key: const Key('shell.gitDiff.mode.unified'),
                    label: '统一',
                    active: state.viewMode == GitDiffViewMode.unified,
                    onTap: () => _cubit.setViewMode(GitDiffViewMode.unified),
                  ),
                  _ModeSegmentButton(
                    key: const Key('shell.gitDiff.mode.split'),
                    label: '分栏',
                    active: state.viewMode == GitDiffViewMode.split,
                    onTap: () => _cubit.setViewMode(GitDiffViewMode.split),
                  ),
                ],
              ),
            ),
            const Spacer(),
          ],
          // Refresh action
          if (isWide)
            _ToolbarTextButton(
              key: const Key('shell.gitDiff.refreshButton'),
              icon: FLucideIcons.refreshCw,
              label: '刷新',
              onTap: state.statusLoading ? null : () => _cubit.refreshAll(),
            )
          else
            AppIconButton(
              key: const Key('shell.gitDiff.refreshButton'),
              semanticLabel: '刷新 Git 变更',
              variant: FButtonVariant.ghost,
              size: FButtonSizeVariant.xs,
              onPress: state.statusLoading ? null : () => _cubit.refreshAll(),
              child: const Icon(FLucideIcons.refreshCw, size: 14),
            ),
          // Open in IDE action (desktop builds)
          if (widget.externalEditor.isSupported &&
              ideTarget != null &&
              ideTarget.isNotEmpty) ...[
            const SizedBox(width: 4),
            if (isWide)
              _ToolbarTextButton(
                key: const Key('shell.gitDiff.openInIdeButton'),
                icon: FLucideIcons.externalLink,
                label: '在 IDE 中打开',
                onTap: () => _openInIde(ideTarget),
              )
            else
              AppIconButton(
                key: const Key('shell.gitDiff.openInIdeButton'),
                semanticLabel: '在 IDE 中打开',
                variant: FButtonVariant.ghost,
                size: FButtonSizeVariant.xs,
                onPress: () => _openInIde(ideTarget),
                child: const Icon(FLucideIcons.externalLink, size: 14),
              ),
          ],
        ],
      ),
    );
  }

  Widget _buildBody(
    BuildContext context,
    GitDiffState state, {
    required bool isWide,
    required GitDiffViewMode effectiveMode,
    required bool canMutate,
  }) {
    final root = state.rootPath;
    if (root == null || root.isEmpty) {
      return const _DiffEmptyState(
        key: Key('shell.gitDiff.noProject'),
        icon: FLucideIcons.folderGit2,
        title: '未选择本地项目',
        subtitle: '请先配置或选择一个本地项目以查看 Git 变更。',
      );
    }

    if (state.statusLoading && state.status == null) {
      return const Center(
        key: Key('shell.gitDiff.loading'),
        child: SizedBox(
          width: 20,
          height: 20,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    }

    final statusError = state.statusError;
    if (statusError != null && state.status == null) {
      return _DiffEmptyState(
        key: const Key('shell.gitDiff.error'),
        icon: FLucideIcons.triangleAlert,
        title: '无法加载 Git 状态',
        subtitle: statusError,
        actionLabel: '重试',
        onAction: () => _cubit.loadStatus(),
      );
    }

    final status = state.status;
    if (status == null) {
      return const SizedBox.shrink();
    }

    if (!status.isGitRepo) {
      return const _DiffEmptyState(
        key: Key('shell.gitDiff.notGitRepo'),
        icon: FLucideIcons.folderGit2,
        title: '非 Git 仓库',
        subtitle: '当前目录不包含 Git 仓库。',
      );
    }

    if (status.files.isEmpty) {
      final subtitle = state.scope == GitDiffScope.base
          ? '与基线分支相比没有差异。'
          : '工作区干净，修改文件后会显示在这里。';
      return _DiffEmptyState(
        key: const Key('shell.gitDiff.noChanges'),
        icon: FLucideIcons.checkCheck,
        title: '暂无变更',
        subtitle: subtitle,
      );
    }

    if (isWide) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: 210,
            child: _buildFilesSidebar(context, state, isWide: true),
          ),
          Container(width: 1, color: context.visualTokens.hairline),
          Expanded(
            child: _buildDiffPane(
              context,
              state,
              isWide: true,
              effectiveMode: effectiveMode,
              canMutate: canMutate,
            ),
          ),
        ],
      );
    }

    if (_narrowShowingDiff && state.selectedFilePath != null) {
      return _buildDiffPane(
        context,
        state,
        isWide: false,
        effectiveMode: GitDiffViewMode.unified,
        canMutate: canMutate,
      );
    }
    return _buildFilesSidebar(context, state, isWide: false);
  }

  Widget _buildFilesSidebar(
    BuildContext context,
    GitDiffState state, {
    required bool isWide,
  }) {
    final tokens = context.visualTokens;
    final theme = context.theme;
    final files = state.status?.files ?? const <GitChangedFileView>[];
    final selectedPath = state.selectedFilePath;

    return ColoredBox(
      key: const Key('shell.gitDiff.fileList'),
      color: tokens.panel,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: tokens.hairline)),
            ),
            child: Text(
              '变更文件 (${files.length})',
              style: theme.typography.body.xs.copyWith(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: tokens.textSecondary,
              ),
            ),
          ),
          Expanded(
            child: ListView.builder(
              controller: _filesScrollController,
              padding: const EdgeInsets.all(6),
              itemCount: files.length,
              itemBuilder: (ctx, index) {
                final file = files[index];
                final active = file.path == selectedPath;
                final fileCommentCount = state
                    .commentsForFile(file.path)
                    .length;
                return Padding(
                  padding: const EdgeInsets.only(bottom: 2),
                  child: _ChangedFileTile(
                    key: Key('shell.gitDiff.file.${file.path}'),
                    file: file,
                    active: active,
                    commentCount: fileCommentCount,
                    onTap: () {
                      setState(() => _editingAnchor = null);
                      unawaited(_cubit.selectFile(file.path));
                      if (!isWide) {
                        setState(() => _narrowShowingDiff = true);
                      }
                    },
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDiffPane(
    BuildContext context,
    GitDiffState state, {
    required bool isWide,
    required GitDiffViewMode effectiveMode,
    required bool canMutate,
  }) {
    final tokens = context.visualTokens;
    final theme = context.theme;
    final file = state.selectedFile;
    final diff = state.activeDiff;
    final displayPath = file?.fileName ?? state.selectedFilePath ?? '';
    final fullPath =
        diff?.absolutePath ?? file?.absolutePath ?? state.selectedFilePath;
    final addedCount = diff?.added ?? file?.added ?? 0;
    final removedCount = diff?.removed ?? file?.removed ?? 0;
    final canUnstage = file != null && file.staged && !file.unstaged;

    return ColoredBox(
      key: const Key('shell.gitDiff.diffPane'),
      color: tokens.canvas,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Slim file header
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: tokens.panel,
              border: Border(bottom: BorderSide(color: tokens.hairline)),
            ),
            child: Row(
              children: [
                if (!isWide) ...[
                  AppIconButton(
                    key: const Key('shell.gitDiff.narrowBackButton'),
                    semanticLabel: '返回变更文件列表',
                    variant: FButtonVariant.ghost,
                    size: FButtonSizeVariant.xs,
                    onPress: () => setState(() => _narrowShowingDiff = false),
                    child: const Icon(FLucideIcons.arrowLeft, size: 14),
                  ),
                  const SizedBox(width: 4),
                ],
                Expanded(
                  child: AppTooltip(
                    message: file?.path ?? displayPath,
                    child: Row(
                      children: [
                        Flexible(
                          child: Text(
                            displayPath,
                            style: _monoStyle(
                              context,
                              fontSize: 12,
                              color: tokens.textPrimary,
                            ).copyWith(fontWeight: FontWeight.w500),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          '+$addedCount',
                          style: _monoStyle(
                            context,
                            fontSize: 11,
                            color: tokens.diffAddedMarker,
                          ),
                        ),
                        const SizedBox(width: 5),
                        Text(
                          '-$removedCount',
                          style: _monoStyle(
                            context,
                            fontSize: 11,
                            color: tokens.diffRemovedMarker,
                          ),
                        ),
                        if (diff?.truncated == true) ...[
                          const SizedBox(width: 6),
                          Container(
                            key: const Key('shell.gitDiff.truncatedBadge'),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 5,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: tokens.statusWarningSurface,
                              borderRadius: BorderRadius.circular(4),
                              border: Border.all(
                                color: tokens.statusWarningBorder,
                              ),
                            ),
                            child: Text(
                              '已截断 (512 KiB)',
                              style: theme.typography.body.xs.copyWith(
                                fontSize: 10,
                                color: tokens.statusWarning,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                if (canMutate &&
                    state.scope == GitDiffScope.working &&
                    file != null) ...[
                  AppTooltip(
                    message: canUnstage ? '取消暂存文件' : '暂存文件',
                    excludeFromSemantics: true,
                    child: FocusableInteractiveControl(
                      key: const Key('shell.gitDiff.stageFileButton'),
                      semanticLabel: canUnstage ? '取消暂存文件' : '暂存文件',
                      onTap: state.mutationBusy
                          ? null
                          : () {
                              if (canUnstage) {
                                unawaited(
                                  _cubit.unstageFiles(filePaths: [file.path]),
                                );
                              } else {
                                unawaited(
                                  _cubit.stageFiles(filePaths: [file.path]),
                                );
                              }
                            },
                      borderRadius: BorderRadius.circular(
                        AppVisualTokens.radiusXs,
                      ),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: tokens.canvas,
                          borderRadius: BorderRadius.circular(
                            AppVisualTokens.radiusXs,
                          ),
                          border: Border.all(color: tokens.borderSubtle),
                        ),
                        child: Text(
                          canUnstage ? '取消暂存' : '暂存',
                          style: theme.typography.body.xs.copyWith(
                            fontSize: 11,
                            fontWeight: FontWeight.w500,
                            color: tokens.textPrimary,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  AppIconButton(
                    key: const Key('shell.gitDiff.revertFileButton'),
                    semanticLabel: '撤回文件修改',
                    variant: FButtonVariant.ghost,
                    size: FButtonSizeVariant.xs,
                    onPress: state.mutationBusy
                        ? null
                        : () => unawaited(_handleRevertFile(file.path)),
                    child: Icon(
                      FLucideIcons.undo2,
                      size: 13,
                      color: tokens.dangerText,
                    ),
                  ),
                  const SizedBox(width: 4),
                ],
                if (widget.onQuoteFromFile != null &&
                    diff != null &&
                    !diff.binary &&
                    state.hunks.isNotEmpty)
                  BlocSelector<GitDiffCubit, GitDiffState, int>(
                    selector: (s) => s.selectedLineCount,
                    builder: (context, selectedCount) {
                      final hasSelection = selectedCount > 0;
                      return FocusableInteractiveControl(
                        key: const Key('shell.gitDiff.quoteToChatButton'),
                        semanticLabel: hasSelection
                            ? '引用已选 $selectedCount 行到对话'
                            : '引用到对话',
                        onTap: () => _quoteSelectedOrActiveDiff(_cubit.state),
                        borderRadius: BorderRadius.circular(
                          AppVisualTokens.radiusXs,
                        ),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: hasSelection ? tokens.active : tokens.canvas,
                            borderRadius: BorderRadius.circular(
                              AppVisualTokens.radiusXs,
                            ),
                            border: Border.all(color: tokens.borderSubtle),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                FLucideIcons.quote,
                                size: 13,
                                color: tokens.textPrimary,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                hasSelection ? '引用 ($selectedCount)' : '引用到对话',
                                style: theme.typography.body.xs.copyWith(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w500,
                                  color: tokens.textPrimary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                if (widget.externalEditor.isSupported &&
                    fullPath != null &&
                    fullPath.isNotEmpty) ...[
                  const SizedBox(width: 4),
                  AppIconButton(
                    key: const Key('shell.gitDiff.fileOpenInIdeButton'),
                    semanticLabel: '在 IDE 中打开文件',
                    variant: FButtonVariant.ghost,
                    size: FButtonSizeVariant.xs,
                    onPress: () => _openInIde(fullPath),
                    child: const Icon(FLucideIcons.externalLink, size: 14),
                  ),
                ],
              ],
            ),
          ),
          Expanded(
            child: QuoteIntentScope(
              handleQuote: (selectedText, {target}) {
                final p = fullPath;
                if (p == null || p.isEmpty) return;
                widget.onQuoteFromFile?.call(
                  selectedText,
                  filePath: p,
                  projectName: _projectNameForPath(p),
                );
              },
              child: _buildDiffContent(
                context,
                state,
                effectiveMode: effectiveMode,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDiffContent(
    BuildContext context,
    GitDiffState state, {
    required GitDiffViewMode effectiveMode,
  }) {
    if (state.diffLoading) {
      return const Center(
        child: SizedBox(
          width: 20,
          height: 20,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    }

    final diffError = state.diffError;
    if (diffError != null) {
      return _DiffEmptyState(
        icon: FLucideIcons.triangleAlert,
        title: '无法加载差异',
        subtitle: diffError,
        actionLabel: '重试',
        onAction: state.selectedFilePath != null
            ? () => _cubit.loadDiff(state.selectedFilePath!)
            : null,
      );
    }

    final diff = state.activeDiff;
    if (diff == null) {
      return const _DiffEmptyState(
        icon: FLucideIcons.fileDiff,
        title: '选择文件',
        subtitle: '从左侧列表中选择一个变更文件以查看差异。',
      );
    }

    if (diff.binary) {
      return const _DiffEmptyState(
        key: Key('shell.gitDiff.binaryNotice'),
        icon: FLucideIcons.fileCode,
        title: '二进制文件',
        subtitle: '暂不支持预览二进制文件差异。',
      );
    }

    if (state.hunks.isEmpty) {
      return const _DiffEmptyState(
        icon: FLucideIcons.fileDiff,
        title: '无文本变更',
        subtitle: '该文件没有可展示的行级文本差异。',
      );
    }

    final language = detectCodeLanguage(diff.filePath);
    final palette = CodeHighlightPalette.forBrightness(
      Theme.of(context).brightness,
    );
    final baseStyle = _monoStyle(context);

    if (effectiveMode == GitDiffViewMode.split) {
      return _buildSplitDiffView(
        context,
        state,
        language: language,
        palette: palette,
        baseStyle: baseStyle,
      );
    }
    return _buildUnifiedDiffView(
      context,
      state,
      language: language,
      palette: palette,
      baseStyle: baseStyle,
    );
  }

  static int _estimatedVisualLength(String text) {
    var weight = 0;
    for (var i = 0; i < text.length; i++) {
      final code = text.codeUnitAt(i);
      if (code == 0x09) {
        weight += 4;
      } else if (code > 0x7F) {
        weight += 2;
      } else {
        weight += 1;
      }
    }
    return weight;
  }

  double _ensureUnifiedMaxLineWidth({
    required List<DiffHunk> hunks,
    required TextStyle baseStyle,
    required TextScaler textScaler,
    required TextDirection textDirection,
  }) {
    if (identical(_measuredHunks, hunks) &&
        _measuredBaseStyle == baseStyle &&
        _measuredTextScaler == textScaler &&
        _measuredTextDirection == textDirection) {
      return _cachedUnifiedMaxLineWidth;
    }

    var totalLines = 0;
    for (final hunk in hunks) {
      totalLines += hunk.lines.length;
    }

    final candidates = <String>[];
    if (totalLines <= 128) {
      for (final hunk in hunks) {
        for (final line in hunk.lines) {
          if (line.content.isNotEmpty) {
            candidates.add(line.content);
          }
        }
      }
    } else {
      // Keep top candidates by weighted visual length (weighting wide/CJK
      // characters as 2 columns) plus longest raw string so TextPainter
      // measures the true widest line in O(1) layout calls.
      const maxCandidates = 16;
      final top = <(int, String)>[];
      var maxRawLen = 0;
      String? maxRawContent;
      for (final hunk in hunks) {
        for (final line in hunk.lines) {
          final content = line.content;
          if (content.isEmpty) continue;
          if (content.length > maxRawLen) {
            maxRawLen = content.length;
            maxRawContent = content;
          }
          final w = _estimatedVisualLength(content);
          if (top.length < maxCandidates) {
            top.add((w, content));
            if (top.length == maxCandidates) {
              top.sort((a, b) => a.$1.compareTo(b.$1));
            }
          } else if (w > top.first.$1) {
            top[0] = (w, content);
            var idx = 0;
            while (idx + 1 < top.length && top[idx].$1 > top[idx + 1].$1) {
              final tmp = top[idx];
              top[idx] = top[idx + 1];
              top[idx + 1] = tmp;
              idx++;
            }
          }
        }
      }
      for (final entry in top) {
        candidates.add(entry.$2);
      }
      if (maxRawContent != null && !candidates.contains(maxRawContent)) {
        candidates.add(maxRawContent);
      }
    }

    var maxCodeWidth = 0.0;
    final painter = TextPainter(
      textDirection: textDirection,
      textScaler: textScaler,
      maxLines: 1,
    );
    try {
      for (final text in candidates) {
        painter.text = TextSpan(text: text, style: baseStyle);
        painter.layout();
        if (painter.width > maxCodeWidth) {
          maxCodeWidth = painter.width;
        }
      }
    } finally {
      painter.dispose();
    }

    _measuredHunks = hunks;
    _measuredBaseStyle = baseStyle;
    _measuredTextScaler = textScaler;
    _measuredTextDirection = textDirection;
    _cachedUnifiedMaxLineWidth =
        _kUnifiedLineChromeWidth + maxCodeWidth.ceilToDouble() + 4.0;
    return _cachedUnifiedMaxLineWidth;
  }

  static double _splitRowHeight(TextStyle baseStyle, TextScaler textScaler) {
    final scaledFontSize = textScaler.scale(baseStyle.fontSize ?? 12.0);
    final lineHeight = scaledFontSize * (baseStyle.height ?? 1.45);
    return math.max(20.0, lineHeight).ceilToDouble() + 2.0;
  }

  List<_UnifiedDiffItem> _ensureUnifiedItems(
    GitDiffState state,
    String filePath,
  ) {
    final activeAnchor = _editingAnchor;
    if (identical(_unifiedItemsHunks, state.hunks) &&
        identical(_unifiedItemsComments, state.reviewComments) &&
        _unifiedItemsFilePath == filePath &&
        identical(_unifiedItemsAnchor, activeAnchor)) {
      return _cachedUnifiedItems;
    }

    // Hoist loop-invariant nullable anchor fields before the loop to avoid
    // Dart 3.13.7 AOT LICM speculative null dereference.
    final anchorFlatIndex =
        activeAnchor != null && activeAnchor.filePath == filePath
        ? activeAnchor.flatIndex
        : null;
    final items = <_UnifiedDiffItem>[];
    for (final hunk in state.hunks) {
      items.add(_UnifiedHunkHeaderItem(hunk.header));
      for (final line in hunk.lines) {
        final side = line.kind == DiffLineKind.removed ? 'old' : 'new';
        final lineNum = side == 'old'
            ? (line.oldLine ?? line.primaryLineNumber)
            : (line.newLine ?? line.primaryLineNumber);
        items.add(_UnifiedDiffLineItem(hunk: hunk, line: line, side: side));
        if (lineNum != null) {
          final drafts = state.commentsForLine(
            filePath,
            lineNumber: lineNum,
            side: side,
          );
          for (final draft in drafts) {
            items.add(_UnifiedCommentCardItem(draft));
          }
        }
        if (anchorFlatIndex == line.flatIndex && activeAnchor != null) {
          items.add(_UnifiedCommentEditorItem(activeAnchor));
        }
      }
    }

    _unifiedItemsHunks = state.hunks;
    _unifiedItemsComments = state.reviewComments;
    _unifiedItemsFilePath = filePath;
    _unifiedItemsAnchor = activeAnchor;
    _cachedUnifiedItems = items;
    return items;
  }

  List<_SplitDiffItem> _ensureSplitItems(GitDiffState state, String filePath) {
    final activeAnchor = _editingAnchor;
    if (identical(_splitItemsHunks, state.hunks) &&
        identical(_splitItemsRows, state.splitRowsByHunk) &&
        identical(_splitItemsComments, state.reviewComments) &&
        _splitItemsFilePath == filePath &&
        identical(_splitItemsAnchor, activeAnchor)) {
      return _cachedSplitItems;
    }

    // Hoist loop-invariant nullable anchor fields before the loop to avoid
    // Dart 3.13.7 AOT LICM speculative null dereference.
    final anchorFlatIndex =
        activeAnchor != null && activeAnchor.filePath == filePath
        ? activeAnchor.flatIndex
        : null;
    final splitRowsByHunk = state.splitRowsByHunk;
    final items = <_SplitDiffItem>[];
    for (var hunkIndex = 0; hunkIndex < state.hunks.length; hunkIndex++) {
      final hunk = state.hunks[hunkIndex];
      items.add(_SplitHunkHeaderItem(hunk.header));
      final pairs = hunkIndex < splitRowsByHunk.length
          ? splitRowsByHunk[hunkIndex]
          : buildSplitDiffRows(hunk);
      for (final pair in pairs) {
        final left = pair.left;
        final right = pair.right;
        items.add(_SplitDiffPairItem(hunk: hunk, pair: pair));

        // Render saved inline review comments anchored to either side of this row.
        final seenIds = <String>{};
        if (left != null &&
            left.kind == DiffLineKind.removed &&
            left.oldLine != null) {
          for (final draft in state.commentsForLine(
            filePath,
            lineNumber: left.oldLine!,
            side: 'old',
          )) {
            if (seenIds.add(draft.id)) {
              items.add(_SplitCommentCardItem(draft));
            }
          }
        }
        if (right != null && right.newLine != null) {
          for (final draft in state.commentsForLine(
            filePath,
            lineNumber: right.newLine!,
            side: 'new',
          )) {
            if (seenIds.add(draft.id)) {
              items.add(_SplitCommentCardItem(draft));
            }
          }
        }

        final matchesLeft =
            anchorFlatIndex != null &&
            left != null &&
            anchorFlatIndex == left.flatIndex;
        final matchesRight =
            anchorFlatIndex != null &&
            right != null &&
            anchorFlatIndex == right.flatIndex;
        if ((matchesLeft || matchesRight) && activeAnchor != null) {
          items.add(_SplitCommentEditorItem(activeAnchor));
        }
      }
    }

    _splitItemsHunks = state.hunks;
    _splitItemsRows = state.splitRowsByHunk;
    _splitItemsComments = state.reviewComments;
    _splitItemsFilePath = filePath;
    _splitItemsAnchor = activeAnchor;
    _cachedSplitItems = items;
    return items;
  }

  Widget _buildUnifiedDiffView(
    BuildContext context,
    GitDiffState state, {
    required String language,
    required CodeHighlightPalette palette,
    required TextStyle baseStyle,
  }) {
    final tokens = context.visualTokens;
    final filePath = state.activeDiff?.filePath ?? state.selectedFilePath ?? '';
    _highlightCache.sync(
      hunks: state.hunks,
      language: language,
      baseStyle: baseStyle,
      palette: palette,
      highlighter: widget.highlightLine ?? highlightCodeLine,
    );
    final items = _ensureUnifiedItems(state, filePath);
    final textScaler = MediaQuery.textScalerOf(context);
    final textDirection = Directionality.of(context);
    final maxLineWidth = _ensureUnifiedMaxLineWidth(
      hunks: state.hunks,
      baseStyle: baseStyle,
      textScaler: textScaler,
      textDirection: textDirection,
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final viewportWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : 420.0;
        final contentWidth = math.max(viewportWidth, maxLineWidth);
        return Scrollbar(
          controller: _diffVerticalScrollController,
          notificationPredicate: (n) => n.metrics.axis == Axis.vertical,
          child: SingleChildScrollView(
            controller: _diffHorizontalScrollController,
            scrollDirection: Axis.horizontal,
            child: SizedBox(
              width: contentWidth,
              child: ListView.builder(
                key: const Key('shell.gitDiff.unifiedScroll'),
                controller: _diffVerticalScrollController,
                itemCount: items.length,
                findChildIndexCallback: (key) {
                  if (key is ValueKey<String> &&
                      key.value.startsWith('comment.')) {
                    final id = key.value.substring('comment.'.length);
                    for (var i = 0; i < items.length; i++) {
                      final item = items[i];
                      if (item is _UnifiedCommentCardItem &&
                          item.draft.id == id) {
                        return i;
                      }
                    }
                  }
                  return null;
                },
                itemBuilder: (context, index) {
                  final item = items[index];
                  return switch (item) {
                    _UnifiedHunkHeaderItem(:final header) => _HunkHeaderRow(
                      header: header,
                      baseStyle: baseStyle,
                    ),
                    _UnifiedDiffLineItem(
                      :final hunk,
                      :final line,
                      :final side,
                    ) =>
                      () {
                        widget.onDiffLineBuilt?.call();
                        return _UnifiedDiffLineRow(
                          key: Key('shell.gitDiff.line.${line.flatIndex}'),
                          line: line,
                          spans: _highlightCache.spansFor(line.content),
                          baseStyle: baseStyle,
                          tokens: tokens,
                          onTap: () {
                            final shift =
                                HardwareKeyboard.instance.isShiftPressed;
                            _cubit.toggleLineSelection(
                              line.flatIndex,
                              extendRange: shift,
                            );
                          },
                          onAddComment: () => _openCommentEditor(
                            _cubit.state,
                            hunk,
                            line,
                            side: side,
                          ),
                        );
                      }(),
                    _UnifiedCommentCardItem(:final draft) =>
                      InlineReviewCommentCard(
                        key: ValueKey('comment.${draft.id}'),
                        draft: draft,
                        onSaveEdit: (body) =>
                            _cubit.updateReviewComment(draft.id, body),
                        onDelete: () => _cubit.deleteReviewComment(draft.id),
                        onEditingChanged: _handleCardEditingChanged,
                      ),
                    _UnifiedCommentEditorItem(:final anchor) =>
                      InlineReviewCommentEditor(
                        lineLabel: anchor.lineLabel,
                        onCancel: () {
                          setState(() => _editingAnchor = null);
                          _tabFocusNode.requestFocus();
                        },
                        onSubmit: (body) {
                          _cubit.addReviewComment(
                            filePath: filePath,
                            startLine: anchor.startLine,
                            endLine: anchor.endLine,
                            side: anchor.side,
                            hunkHeader: anchor.hunkHeader,
                            codeSnippet: anchor.codeSnippet,
                            body: body,
                          );
                          setState(() => _editingAnchor = null);
                          _tabFocusNode.requestFocus();
                        },
                      ),
                  };
                },
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildSplitDiffView(
    BuildContext context,
    GitDiffState state, {
    required String language,
    required CodeHighlightPalette palette,
    required TextStyle baseStyle,
  }) {
    final tokens = context.visualTokens;
    final filePath = state.activeDiff?.filePath ?? state.selectedFilePath ?? '';
    _highlightCache.sync(
      hunks: state.hunks,
      language: language,
      baseStyle: baseStyle,
      palette: palette,
      highlighter: widget.highlightLine ?? highlightCodeLine,
    );
    final items = _ensureSplitItems(state, filePath);
    final rowHeight = _splitRowHeight(
      baseStyle,
      MediaQuery.textScalerOf(context),
    );

    return Scrollbar(
      controller: _diffVerticalScrollController,
      child: ListView.builder(
        key: const Key('shell.gitDiff.splitScroll'),
        controller: _diffVerticalScrollController,
        itemCount: items.length,
        findChildIndexCallback: (key) {
          if (key is ValueKey<String> && key.value.startsWith('comment.')) {
            final id = key.value.substring('comment.'.length);
            for (var i = 0; i < items.length; i++) {
              final item = items[i];
              if (item is _SplitCommentCardItem && item.draft.id == id) {
                return i;
              }
            }
          }
          return null;
        },
        itemBuilder: (context, index) {
          final item = items[index];
          return switch (item) {
            _SplitHunkHeaderItem(:final header) => _HunkHeaderRow(
              header: header,
              baseStyle: baseStyle,
            ),
            _SplitDiffPairItem(:final hunk, :final pair) => () {
              widget.onDiffLineBuilt?.call();
              final left = pair.left;
              final right = pair.right;
              return SizedBox(
                height: rowHeight,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: _SplitHalfCell(
                        line: left,
                        showOldNumber: true,
                        spans: left == null
                            ? const []
                            : _highlightCache.spansFor(left.content),
                        baseStyle: baseStyle,
                        tokens: tokens,
                        onTap: left == null
                            ? null
                            : () {
                                final shift =
                                    HardwareKeyboard.instance.isShiftPressed;
                                _cubit.toggleLineSelection(
                                  left.flatIndex,
                                  extendRange: shift,
                                );
                              },
                        onAddComment: left == null
                            ? null
                            : () => _openCommentEditor(
                                _cubit.state,
                                hunk,
                                left,
                                side: left.kind == DiffLineKind.removed
                                    ? 'old'
                                    : 'new',
                              ),
                      ),
                    ),
                    Container(width: 1, color: tokens.hairline),
                    Expanded(
                      child: _SplitHalfCell(
                        line: right,
                        showOldNumber: false,
                        spans: right == null
                            ? const []
                            : _highlightCache.spansFor(right.content),
                        baseStyle: baseStyle,
                        tokens: tokens,
                        onTap: right == null
                            ? null
                            : () {
                                final shift =
                                    HardwareKeyboard.instance.isShiftPressed;
                                _cubit.toggleLineSelection(
                                  right.flatIndex,
                                  extendRange: shift,
                                );
                              },
                        onAddComment: right == null
                            ? null
                            : () => _openCommentEditor(
                                _cubit.state,
                                hunk,
                                right,
                                side: 'new',
                              ),
                      ),
                    ),
                  ],
                ),
              );
            }(),
            _SplitCommentCardItem(:final draft) => InlineReviewCommentCard(
              key: ValueKey('comment.${draft.id}'),
              draft: draft,
              onSaveEdit: (body) => _cubit.updateReviewComment(draft.id, body),
              onDelete: () => _cubit.deleteReviewComment(draft.id),
              onEditingChanged: _handleCardEditingChanged,
            ),
            _SplitCommentEditorItem(:final anchor) => InlineReviewCommentEditor(
              lineLabel: anchor.lineLabel,
              onCancel: () {
                setState(() => _editingAnchor = null);
                _tabFocusNode.requestFocus();
              },
              onSubmit: (body) {
                _cubit.addReviewComment(
                  filePath: filePath,
                  startLine: anchor.startLine,
                  endLine: anchor.endLine,
                  side: anchor.side,
                  hunkHeader: anchor.hunkHeader,
                  codeSnippet: anchor.codeSnippet,
                  body: body,
                );
                setState(() => _editingAnchor = null);
                _tabFocusNode.requestFocus();
              },
            ),
          };
        },
      ),
    );
  }
}

class _ModeSegmentButton extends StatelessWidget {
  final String label;
  final bool active;
  final VoidCallback onTap;

  const _ModeSegmentButton({
    super.key,
    required this.label,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final theme = context.theme;
    return FocusableInteractiveControl(
      semanticLabel: label,
      selected: active,
      onTap: onTap,
      borderRadius: BorderRadius.circular(4),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
        decoration: BoxDecoration(
          color: active ? tokens.canvas : Colors.transparent,
          borderRadius: BorderRadius.circular(4),
        ),
        child: Text(
          label,
          style: theme.typography.body.xs.copyWith(
            fontSize: 11,
            fontWeight: active ? FontWeight.w600 : FontWeight.w500,
            color: active ? tokens.textPrimary : tokens.textSecondary,
          ),
        ),
      ),
    );
  }
}

class _ToolbarTextButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  const _ToolbarTextButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final theme = context.theme;
    return FocusableInteractiveControl(
      semanticLabel: label,
      onTap: onTap,
      borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 5),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 13, color: tokens.textSecondary),
            const SizedBox(width: 4),
            Text(
              label,
              style: theme.typography.body.xs.copyWith(
                fontSize: 12,
                color: tokens.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ChangedFileTile extends StatelessWidget {
  final GitChangedFileView file;
  final bool active;
  final int commentCount;
  final VoidCallback onTap;

  const _ChangedFileTile({
    super.key,
    required this.file,
    required this.active,
    this.commentCount = 0,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final theme = context.theme;
    final statusColor = switch (file.status) {
      'A' || '?' => tokens.diffAddedMarker,
      'D' => tokens.diffRemovedMarker,
      _ => tokens.textSecondary,
    };

    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        hoverColor: tokens.hover,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
          decoration: BoxDecoration(
            color: active ? tokens.active : Colors.transparent,
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      file.fileName,
                      style: theme.typography.body.xs.copyWith(
                        fontSize: 12,
                        fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                        color: active
                            ? tokens.textPrimary
                            : tokens.textSecondary,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    file.status,
                    style: theme.typography.body.xs.copyWith(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: statusColor,
                    ),
                  ),
                ],
              ),
              if (file.directoryPath != null) ...[
                const SizedBox(height: 1),
                Text(
                  file.directoryPath!,
                  style: theme.typography.body.xs.copyWith(
                    fontSize: 10,
                    color: tokens.textTertiary,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
              const SizedBox(height: 2),
              Row(
                children: [
                  if (file.binary)
                    Text(
                      'BIN',
                      style: theme.typography.body.xs.copyWith(
                        fontSize: 10,
                        color: tokens.textTertiary,
                      ),
                    )
                  else ...[
                    Text(
                      '+${file.added}',
                      style: theme.typography.body.xs.copyWith(
                        fontSize: 11,
                        color: tokens.diffAddedMarker,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      '-${file.removed}',
                      style: theme.typography.body.xs.copyWith(
                        fontSize: 11,
                        color: file.removed > 0
                            ? tokens.diffRemovedMarker
                            : tokens.textTertiary,
                      ),
                    ),
                  ],
                  if (commentCount > 0) ...[
                    const Spacer(),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: tokens.actionBg,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        '$commentCount',
                        style: theme.typography.body.xs.copyWith(
                          fontSize: 9.5,
                          fontWeight: FontWeight.w600,
                          color: tokens.actionFg,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HunkHeaderRow extends StatelessWidget {
  final String header;
  final TextStyle baseStyle;

  const _HunkHeaderRow({required this.header, required this.baseStyle});

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 3),
      color: tokens.panel,
      child: Row(
        children: [
          SizedBox(
            width: 40,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Text(
                '...',
                textAlign: TextAlign.right,
                maxLines: 1,
                softWrap: false,
                style: baseStyle.copyWith(
                  fontSize: (baseStyle.fontSize ?? 12) - 1,
                  color: tokens.textTertiary,
                ),
              ),
            ),
          ),
          Container(width: 1, height: 18, color: tokens.hairline),
          SizedBox(
            width: 40,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Text(
                '...',
                textAlign: TextAlign.right,
                maxLines: 1,
                softWrap: false,
                style: baseStyle.copyWith(
                  fontSize: (baseStyle.fontSize ?? 12) - 1,
                  color: tokens.textTertiary,
                ),
              ),
            ),
          ),
          Container(width: 1, height: 18, color: tokens.hairline),
          const SizedBox(width: 10),
          Flexible(
            child: Text(
              header,
              style: baseStyle.copyWith(color: tokens.textSecondary),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}

class _UnifiedDiffLineRow extends StatefulWidget {
  final DiffLine line;
  final List<TextSpan> spans;
  final TextStyle baseStyle;
  final AppVisualTokens tokens;
  final VoidCallback onTap;
  final VoidCallback onAddComment;

  const _UnifiedDiffLineRow({
    super.key,
    required this.line,
    required this.spans,
    required this.baseStyle,
    required this.tokens,
    required this.onTap,
    required this.onAddComment,
  });

  @override
  State<_UnifiedDiffLineRow> createState() => _UnifiedDiffLineRowState();
}

class _UnifiedDiffLineRowState extends State<_UnifiedDiffLineRow> {
  final ValueNotifier<bool> _hovered = ValueNotifier<bool>(false);

  @override
  void didUpdateWidget(covariant _UnifiedDiffLineRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.line.flatIndex != widget.line.flatIndex) {
      _hovered.value = false;
    }
  }

  @override
  void dispose() {
    _hovered.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final line = widget.line;
    final selected = context.select<GitDiffCubit, bool>(
      (c) => c.state.isLineSelected(line.flatIndex),
    );
    final tokens = widget.tokens;
    final baseStyle = widget.baseStyle;
    final bgColor = switch (line.kind) {
      DiffLineKind.added => tokens.diffAddedSurface,
      DiffLineKind.removed => tokens.diffRemovedSurface,
      DiffLineKind.context => Colors.transparent,
    };
    final effectiveBg = selected
        ? Color.alphaBlend(tokens.active.withValues(alpha: 0.6), bgColor)
        : bgColor;
    final markerColor = switch (line.kind) {
      DiffLineKind.added => tokens.diffAddedMarker,
      DiffLineKind.removed => tokens.diffRemovedMarker,
      DiffLineKind.context => tokens.textTertiary,
    };
    final oldNumStyle = baseStyle.copyWith(
      fontSize: (baseStyle.fontSize ?? 12) - 1,
      color: line.kind == DiffLineKind.removed
          ? tokens.diffRemovedMarker
          : tokens.textTertiary,
    );
    final newNumStyle = baseStyle.copyWith(
      fontSize: (baseStyle.fontSize ?? 12) - 1,
      color: line.kind == DiffLineKind.added
          ? tokens.diffAddedMarker
          : tokens.textTertiary,
    );

    return MouseRegion(
      onEnter: (_) => _hovered.value = true,
      onExit: (_) => _hovered.value = false,
      child: FocusableInteractiveControl(
        behavior: HitTestBehavior.opaque,
        borderRadius: BorderRadius.zero,
        selected: selected,
        onTap: widget.onTap,
        child: Container(
          decoration: BoxDecoration(
            color: effectiveBg,
            border: selected
                ? Border(left: BorderSide(color: tokens.textPrimary, width: 2))
                : null,
          ),
          padding: const EdgeInsets.symmetric(vertical: 1),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: selected ? 44 : 46,
                child: Stack(
                  alignment: Alignment.centerRight,
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      child: Text(
                        line.oldLine?.toString() ?? '',
                        textAlign: TextAlign.right,
                        style: oldNumStyle,
                      ),
                    ),
                    Positioned(
                      left: 3,
                      child: ValueListenableBuilder<bool>(
                        valueListenable: _hovered,
                        builder: (context, hovered, _) {
                          if (!hovered && !selected) {
                            return const SizedBox.shrink();
                          }
                          return _GutterAddCommentButton(
                            key: Key(
                              'shell.gitDiff.addComment.${line.flatIndex}',
                            ),
                            onTap: widget.onAddComment,
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
              Container(width: 1, height: 20, color: tokens.hairline),
              SizedBox(
                width: 40,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: Text(
                    line.newLine?.toString() ?? '',
                    textAlign: TextAlign.right,
                    style: newNumStyle,
                  ),
                ),
              ),
              Container(width: 1, height: 20, color: tokens.hairline),
              SizedBox(
                width: 20,
                child: Text(
                  line.marker,
                  textAlign: TextAlign.center,
                  style: baseStyle.copyWith(
                    color: markerColor,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(right: 16),
                  child: Text.rich(
                    TextSpan(children: widget.spans),
                    softWrap: false,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SplitHalfCell extends StatefulWidget {
  final DiffLine? line;
  final bool showOldNumber;
  final List<TextSpan> spans;
  final TextStyle baseStyle;
  final AppVisualTokens tokens;
  final VoidCallback? onTap;
  final VoidCallback? onAddComment;

  const _SplitHalfCell({
    required this.line,
    required this.showOldNumber,
    required this.spans,
    required this.baseStyle,
    required this.tokens,
    required this.onTap,
    required this.onAddComment,
  });

  @override
  State<_SplitHalfCell> createState() => _SplitHalfCellState();
}

class _SplitHalfCellState extends State<_SplitHalfCell> {
  final ValueNotifier<bool> _hovered = ValueNotifier<bool>(false);

  @override
  void didUpdateWidget(covariant _SplitHalfCell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.line?.flatIndex != widget.line?.flatIndex) {
      _hovered.value = false;
    }
  }

  @override
  void dispose() {
    _hovered.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final current = widget.line;
    final tokens = widget.tokens;
    final baseStyle = widget.baseStyle;
    final selected = context.select<GitDiffCubit, bool>(
      (c) => current != null && c.state.isLineSelected(current.flatIndex),
    );
    if (current == null) {
      return ColoredBox(color: tokens.panel.withValues(alpha: 0.5));
    }

    final bgColor = switch (current.kind) {
      DiffLineKind.added => tokens.diffAddedSurface,
      DiffLineKind.removed => tokens.diffRemovedSurface,
      DiffLineKind.context => Colors.transparent,
    };
    final effectiveBg = selected
        ? Color.alphaBlend(tokens.active.withValues(alpha: 0.6), bgColor)
        : bgColor;
    final lineNumber = widget.showOldNumber ? current.oldLine : current.newLine;
    final numColor = switch (current.kind) {
      DiffLineKind.added => tokens.diffAddedMarker,
      DiffLineKind.removed => tokens.diffRemovedMarker,
      DiffLineKind.context => tokens.textTertiary,
    };

    return MouseRegion(
      onEnter: (_) => _hovered.value = true,
      onExit: (_) => _hovered.value = false,
      child: FocusableInteractiveControl(
        behavior: HitTestBehavior.opaque,
        borderRadius: BorderRadius.zero,
        selected: selected,
        onTap: widget.onTap,
        child: Container(
          decoration: BoxDecoration(
            color: effectiveBg,
            border: selected
                ? Border(left: BorderSide(color: tokens.textPrimary, width: 2))
                : null,
          ),
          padding: const EdgeInsets.symmetric(vertical: 1),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 44,
                child: Stack(
                  alignment: Alignment.centerRight,
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 5),
                      child: Text(
                        lineNumber?.toString() ?? '',
                        textAlign: TextAlign.right,
                        style: baseStyle.copyWith(
                          fontSize: (baseStyle.fontSize ?? 12) - 1,
                          color: numColor,
                        ),
                      ),
                    ),
                    if (widget.onAddComment != null)
                      Positioned(
                        left: 2,
                        child: ValueListenableBuilder<bool>(
                          valueListenable: _hovered,
                          builder: (context, hovered, _) {
                            if (!hovered && !selected) {
                              return const SizedBox.shrink();
                            }
                            return _GutterAddCommentButton(
                              key: Key(
                                'shell.gitDiff.splitAddComment.${widget.showOldNumber ? 'L' : 'R'}.${current.flatIndex}',
                              ),
                              onTap: widget.onAddComment!,
                            );
                          },
                        ),
                      ),
                  ],
                ),
              ),
              Container(width: 1, height: 20, color: tokens.hairline),
              SizedBox(
                width: 16,
                child: Text(
                  current.marker,
                  textAlign: TextAlign.center,
                  style: baseStyle.copyWith(
                    color: numColor,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: Text.rich(
                      TextSpan(children: widget.spans),
                      softWrap: false,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _GutterAddCommentButton extends StatelessWidget {
  final VoidCallback onTap;

  const _GutterAddCommentButton({super.key, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    return AppTooltip(
      message: '添加行内评审意见',
      excludeFromSemantics: true,
      child: FocusableInteractiveControl(
        semanticLabel: '添加行内评审意见',
        onTap: onTap,
        borderRadius: BorderRadius.circular(3),
        child: Container(
          width: 16,
          height: 16,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: tokens.actionBg,
            borderRadius: BorderRadius.circular(3),
          ),
          child: Text(
            '+',
            style: TextStyle(
              fontSize: 12,
              height: 1.0,
              fontWeight: FontWeight.w700,
              color: tokens.actionFg,
            ),
          ),
        ),
      ),
    );
  }
}

class _DiffEmptyState extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final String? actionLabel;
  final VoidCallback? onAction;

  const _DiffEmptyState({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    this.actionLabel,
    this.onAction,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final theme = context.theme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 28, color: tokens.textTertiary),
            const SizedBox(height: 10),
            Text(
              title,
              style: theme.typography.body.md.copyWith(
                fontWeight: FontWeight.w600,
                color: tokens.textPrimary,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 4),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 280),
              child: Text(
                subtitle,
                style: theme.typography.body.xs.copyWith(
                  color: tokens.textSecondary,
                ),
                textAlign: TextAlign.center,
              ),
            ),
            if (actionLabel != null && onAction != null) ...[
              const SizedBox(height: 12),
              FButton(
                variant: FButtonVariant.outline,
                size: FButtonSizeVariant.xs,
                mainAxisSize: MainAxisSize.min,
                onPress: onAction,
                child: Text(actionLabel!),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
