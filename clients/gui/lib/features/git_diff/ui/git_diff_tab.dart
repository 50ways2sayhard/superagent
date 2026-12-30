import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/models/fs_models.dart';
import '../../../core/models/governance_models.dart';
import '../../../core/models/hook_models.dart';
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
import '../../plans/state/plans_bloc.dart';
import '../../shell/state/right_dock_cubit.dart';
import '../../shell/state/shell_layout_cubit.dart';
import '../../shell/ui/dialogs/directory_picker_dialog.dart';
import '../../tickets/state/ticket_detail_bloc.dart';
import '../state/diff_parser.dart';
import '../state/git_diff_cubit.dart';
import '../state/review_comment.dart';
import 'git_pr_action_bar.dart';
import 'inline_review_widgets.dart';

/// Responsive breakpoint matching `docs/RIGHT_DOCK_PRD.md:L90`.
const double kGitDiffWideBreakpoint = 640.0;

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
  final bool Function(String message, {DiffPromptKind kind})? onSendReviewBatch;
  final Future<bool> Function(Uri uri)? onLaunchUrl;
  final ExternalEditorPort externalEditor;

  const GitDiffTab({
    super.key,
    required this.tab,
    required this.layout,
    required this.gov,
    this.onQuoteFromFile,
    this.onSendReviewBatch,
    this.onLaunchUrl,
    this.externalEditor = const PlatformExternalEditorPort(),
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

class _GitDiffTabState extends State<GitDiffTab> {
  late final GitDiffCubit _cubit;
  final ScrollController _filesScrollController = ScrollController();
  final ScrollController _diffVerticalScrollController = ScrollController();
  final ScrollController _diffHorizontalScrollController = ScrollController();
  final FocusNode _tabFocusNode = FocusNode(debugLabel: 'shell.gitDiff.focus');
  bool _narrowShowingDiff = false;
  _ActiveCommentAnchor? _editingAnchor;
  int _editingCardCount = 0;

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
        initialTargets: widget.tab.diffTargets.isNotEmpty
            ? widget.tab.diffTargets
            : null,
        planId: widget.tab.diffPlanId,
        ticketId: widget.tab.diffTicketId,
        localProjects: _localProjects,
      ),
    );
  }

  @override
  void didUpdateWidget(covariant GitDiffTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    final seqChanged = widget.tab.openSeq != oldWidget.tab.openSeq;
    final nextTargets = widget.tab.diffTargets;
    final prevTargets = oldWidget.tab.diffTargets;
    final targetsChanged = nextTargets != prevTargets;
    if (nextTargets.isNotEmpty && (targetsChanged || seqChanged)) {
      unawaited(
        _cubit.applyTargets(
          nextTargets,
          planId: widget.tab.diffPlanId,
          ticketId: widget.tab.diffTicketId,
        ),
      );
      return;
    }
    final nextRoot = widget.tab.rootPath?.trim();
    if (nextRoot != null &&
        nextRoot.isNotEmpty &&
        (nextRoot != oldWidget.tab.rootPath?.trim() || seqChanged) &&
        nextRoot != _cubit.state.rootPath) {
      unawaited(_cubit.setRootPath(nextRoot));
    }
  }

  @override
  void dispose() {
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
      delivered = sender(message, kind: DiffPromptKind.reviewBatch);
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
    final uncommittedCount = status.effectiveUncommittedCount;
    if (uncommittedCount == 0) {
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
      uncommittedCount: uncommittedCount,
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
    widget.onSendReviewBatch?.call(prompt, kind: DiffPromptKind.ciFixRequest);
  }

  Future<void> _handleClearReviewComments(GitDiffState state) async {
    if (state.reviewComments.isEmpty) return;
    final commentCount = state.reviewComments.length;
    final fileCount = state.reviewCommentFileCount;
    final repoCount = state.reviewCommentRepoCount;
    final scopeSummary = repoCount > 1
        ? '$repoCount 个仓库、$fileCount 个文件'
        : '$fileCount 个文件';
    final confirmed = await showConfirmActionDialog(
      context,
      title: '清空暂存的评审意见？',
      description:
          '将清空当前已暂存的 $commentCount 条评审意见（涉及 $scopeSummary）。清空后可在 5 秒内撤销。',
      confirmLabel: '清空',
      cancelLabel: '取消',
      destructive: true,
      confirmButtonKey: const Key('shell.gitDiff.confirmClearReviewButton'),
    );
    if (!confirmed || !mounted || _cubit.isClosed) return;
    final currentComments = List<ReviewCommentDraft>.of(
      _cubit.state.reviewComments,
    );
    if (currentComments.isEmpty) return;
    final clearedRoot = _cubit.state.rootPath;
    final clearedScope = _cubit.state.scope;
    _cubit.clearReviewComments();
    if (_editingAnchor != null) {
      setState(() => _editingAnchor = null);
    }
    ActionToastScope.maybeOf(context)?.showUndo(
      message: '已清空 ${currentComments.length} 条评审意见',
      onUndo: () {
        if (_cubit.isClosed) return;
        _cubit.restoreReviewComments(
          currentComments,
          rootPath: clearedRoot,
          scope: clearedScope,
        );
      },
    );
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

  Future<String?> _pickHostDirectory({String? initialPath}) async {
    final fs = context
        .read<ConnectionBloc>()
        .currentSession
        .repositories
        ?.workspaceFs;
    if (fs == null) return null;
    return showDirectoryPickerDialog(
      context: context,
      listDirectories: fs.listDirectories,
      initialPath: initialPath,
    );
  }

  List<GitDiffTarget> _agentDiffPresets(BuildContext context) {
    final out = <GitDiffTarget>[];
    final seen = <String>{};
    void addAll(Iterable<GitDiffTarget> items) {
      for (final t in items) {
        if (t.repoPath.trim().isEmpty) continue;
        if (seen.add(t.dedupeKey)) out.add(t);
      }
    }

    final planDetail = context.read<PlansBloc?>()?.state.detail;
    if (planDetail != null) addAll(planDetail.diffTargets);
    final detailState = context.read<TicketDetailBloc?>()?.state;
    if (detailState != null) {
      for (final d in detailState.deliverables) {
        addAll(d.diffTargets);
      }
    }
    return out;
  }

  List<PlanTargetView> _planWorkspaceTargets(BuildContext context) {
    final planDetail = context.read<PlansBloc?>()?.state.detail;
    if (planDetail == null) return const [];
    return planDetail.targets
        .where((t) => t.kind == 'workspace' && t.path.trim().isNotEmpty)
        .toList();
  }

  Widget _buildRefPickerButton(
    BuildContext context, {
    required Key buttonKey,
    required String semanticLabel,
    required String placeholder,
    required String? currentValue,
    required GitDiffTargetEntry entry,
    required ValueChanged<String> onSelected,
  }) {
    final tokens = context.visualTokens;
    final display = (currentValue != null && currentValue.trim().isNotEmpty)
        ? currentValue.trim()
        : placeholder;
    return FPopover(
      popoverAnchor: Alignment.topLeft,
      childAnchor: Alignment.bottomLeft,
      spacing: const FPortalSpacing(4),
      hideRegion: FPopoverHideRegion.excludeChild,
      popoverBuilder: (menuContext, controller) => _BranchPickerMenuBody(
        entryId: entry.id,
        cubit: _cubit,
        currentValue: currentValue,
        label: semanticLabel,
        onSelect: (ref) {
          unawaited(controller.hide());
          onSelected(ref);
        },
      ),
      builder: (ctx, controller, _) => FocusableInteractiveControl(
        key: buttonKey,
        semanticLabel: '$semanticLabel：$display',
        onTap: () {
          if (entry.refs == null && !entry.refsLoading) {
            unawaited(_cubit.loadRefs(entry.id));
          }
          controller.toggle();
        },
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
        child: Container(
          constraints: const BoxConstraints(maxWidth: 180),
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
          decoration: BoxDecoration(
            color: tokens.canvas,
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
            border: Border.all(color: tokens.borderSubtle),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                FLucideIcons.gitBranch,
                size: 12,
                color: tokens.textSecondary,
              ),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  display,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: _monoStyle(
                    ctx,
                    fontSize: 11.5,
                    color: (currentValue != null && currentValue.isNotEmpty)
                        ? tokens.textPrimary
                        : tokens.textTertiary,
                  ),
                ),
              ),
              const SizedBox(width: 3),
              Icon(
                FLucideIcons.chevronDown,
                size: 12,
                color: tokens.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCompareBar(
    BuildContext context,
    GitDiffState state,
    GitDiffTargetEntry activeEntry,
  ) {
    final tokens = context.visualTokens;
    final theme = context.theme;
    final currentTarget =
        activeEntry.status?.targetRef ?? activeEntry.target.targetRef;
    final currentSource =
        activeEntry.status?.sourceRef ?? activeEntry.target.sourceRef;
    final isExternal = !_localProjects.any(
      (p) => (p.path?.trim() ?? '') == activeEntry.effectiveRepoPath,
    );
    return Container(
      key: const Key('shell.gitDiff.compareBar'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: tokens.panel,
        border: Border(bottom: BorderSide(color: tokens.hairline)),
      ),
      child: Wrap(
        spacing: 6,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          _buildRefPickerButton(
            context,
            buttonKey: const Key('shell.gitDiff.targetRefButton'),
            semanticLabel: '目标分支',
            placeholder: '选择目标分支',
            currentValue: currentTarget,
            entry: activeEntry,
            onSelected: (ref) =>
                unawaited(_cubit.updateActiveCompare(targetRef: ref)),
          ),
          Icon(FLucideIcons.arrowLeft, size: 13, color: tokens.textTertiary),
          _buildRefPickerButton(
            context,
            buttonKey: const Key('shell.gitDiff.sourceRefButton'),
            semanticLabel: '源分支',
            placeholder: 'HEAD',
            currentValue: currentSource,
            entry: activeEntry,
            onSelected: (ref) =>
                unawaited(_cubit.updateActiveCompare(sourceRef: ref)),
          ),
          AppIconButton(
            key: const Key('shell.gitDiff.swapRefsButton'),
            semanticLabel: '交换源分支和目标分支',
            variant: FButtonVariant.ghost,
            size: FButtonSizeVariant.xs,
            onPress: () => unawaited(_cubit.swapCompareRefs()),
            child: const Icon(FLucideIcons.arrowLeftRight, size: 13),
          ),
          Container(
            key: const Key('shell.gitDiff.compareModeToggle'),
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
                  key: const Key('shell.gitDiff.compareMode.threeDot'),
                  label: '... 三点',
                  active: activeEntry.compareMode == GitCompareMode.threeDot,
                  onTap: () => unawaited(
                    _cubit.updateActiveCompare(
                      compareMode: GitCompareMode.threeDot,
                    ),
                  ),
                ),
                _ModeSegmentButton(
                  key: const Key('shell.gitDiff.compareMode.twoDot'),
                  label: '.. 两点',
                  active: activeEntry.compareMode == GitCompareMode.twoDot,
                  onTap: () => unawaited(
                    _cubit.updateActiveCompare(
                      compareMode: GitCompareMode.twoDot,
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (isExternal && activeEntry.effectiveRepoPath.isNotEmpty)
            AppTooltip(
              message: activeEntry.effectiveRepoPath,
              child: Container(
                constraints: const BoxConstraints(maxWidth: 220),
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                decoration: BoxDecoration(
                  color: tokens.hover,
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  activeEntry.effectiveRepoPath,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.typography.body.xs.copyWith(
                    fontFamily: 'monospace',
                    fontSize: 10.5,
                    color: tokens.textSecondary,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isAdmin = context.watch<ConnectionBloc?>()?.state.user?.admin == true;
    final activeTicket = context.watch<TicketDetailBloc?>()?.state.ticket;
    final plansState = context.watch<PlansBloc?>()?.state;
    final layoutState = context.watch<ShellLayoutCubit?>()?.state;
    final viewingPlans =
        layoutState?.section == NavSection.work &&
        layoutState?.boardViewMode == 'plans';
    return BlocProvider<GitDiffCubit>.value(
      value: _cubit,
      child: BlocBuilder<GitDiffCubit, GitDiffState>(
        builder: (context, state) {
          final reviewTarget = resolveDiffReviewTarget(
            diffPlanId: state.planId ?? widget.tab.diffPlanId,
            activePlanDetail: plansState?.detail,
            knownPlans: plansState?.plans ?? const [],
            viewingPlans: viewingPlans,
            activeTicket: activeTicket,
          );
          final activeEntry = state.activeEntry;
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
                        _buildToolbar(
                          context,
                          state,
                          isWide: isWide,
                          isAdmin: isAdmin,
                        ),
                        if (activeEntry != null &&
                            activeEntry.scope == GitDiffScope.compare)
                          _buildCompareBar(context, state, activeEntry),
                        if (state.status?.isGitRepo == true &&
                            activeEntry != null)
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
                            isCrossBranchReadOnly:
                                activeEntry.isCrossBranchReadOnly,
                            compareSpecLabel: activeEntry.diffContextLabel,
                            externalPrUrl: activeEntry.target.prUrl,
                            workingTreeDirty:
                                state.status?.workingTreeDirty == true,
                            onCommitOrPush: () =>
                                unawaited(_handleCommitOrPush(state)),
                            onCreatePr: () => unawaited(_handleCreatePr(state)),
                            onOpenPr: () {
                              final url = state.prStatus?.pr?.url;
                              if (url != null && url.isNotEmpty) {
                                unawaited(_openExternalUrl(url));
                              }
                            },
                            onOpenExternalPr:
                                activeEntry.target.prUrl != null &&
                                    activeEntry.target.prUrl!.isNotEmpty
                                ? () => unawaited(
                                    _openExternalUrl(activeEntry.target.prUrl!),
                                  )
                                : null,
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
                            repoCount: state.reviewCommentRepoCount,
                            fileCount: state.reviewCommentFileCount,
                            targetLabel: reviewTarget.label,
                            onSubmit: _submitReviewBatch,
                            onClear: () =>
                                unawaited(_handleClearReviewComments(state)),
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
    required bool isAdmin,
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
    final activeEntry = state.activeEntry;
    final repoButtonLabel = state.entries.length > 1
        ? '${activeEntry?.target.displayName ?? 'Git Diff'} (${state.entries.length})'
        : (activeEntry?.target.displayName ?? '选择仓库');

    return Container(
      key: const Key('shell.gitDiff.toolbar'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: tokens.panel,
        border: Border(bottom: BorderSide(color: tokens.hairline)),
      ),
      child: Row(
        children: [
          // Repo / Preset selector
          FPopoverMenu(
            menuAnchor: Alignment.topLeft,
            childAnchor: Alignment.bottomLeft,
            spacing: const FPortalSpacing(4),
            menuBuilder: (menuContext, controller, _) {
              final presets = _agentDiffPresets(context);
              final planTargets = _planWorkspaceTargets(context);
              final groups = <FItemGroup>[];
              if (presets.isNotEmpty) {
                groups.add(
                  FItemGroup(
                    divider: FItemDivider.none,
                    children: [
                      if (presets.length > 1)
                        FItem(
                          key: const Key('shell.gitDiff.preset.all'),
                          prefix: const Icon(FLucideIcons.layers, size: 14),
                          title: Text('全部变更 (${presets.length} 个仓库)'),
                          onPress: () {
                            controller.hide();
                            unawaited(_cubit.applyTargets(presets));
                          },
                        ),
                      for (var i = 0; i < presets.length; i++)
                        FItem(
                          key: Key('shell.gitDiff.preset.$i'),
                          prefix: const Icon(FLucideIcons.fileDiff, size: 14),
                          title: Text(presets[i].displayName),
                          subtitle: presets[i].branchSpecLabel != null
                              ? Text(presets[i].branchSpecLabel!)
                              : Text(presets[i].repoPath),
                          onPress: () {
                            controller.hide();
                            unawaited(_cubit.applyTargets([presets[i]]));
                          },
                        ),
                    ],
                  ),
                );
              }
              if (planTargets.isNotEmpty) {
                groups.add(
                  FItemGroup(
                    divider: FItemDivider.none,
                    children: [
                      for (final t in planTargets)
                        FItem(
                          key: Key('shell.gitDiff.planTarget.${t.key}'),
                          prefix: const Icon(FLucideIcons.folderGit2, size: 14),
                          title: Text(t.key),
                          subtitle: Text(t.path),
                          onPress: () {
                            controller.hide();
                            unawaited(_cubit.setRootPath(t.path));
                          },
                        ),
                    ],
                  ),
                );
              }
              if (_localProjects.isNotEmpty) {
                groups.add(
                  FItemGroup(
                    divider: FItemDivider.none,
                    children: [
                      for (final p in _localProjects)
                        FItem(
                          key: Key('shell.gitDiff.project.${p.name}'),
                          prefix: Icon(
                            state.rootPath == p.path?.trim()
                                ? FLucideIcons.check
                                : FLucideIcons.folder,
                            size: 14,
                          ),
                          title: Text(p.name),
                          onPress: () {
                            controller.hide();
                            final path = p.path?.trim();
                            if (path != null && path.isNotEmpty) {
                              unawaited(_cubit.setRootPath(path));
                            }
                          },
                        ),
                    ],
                  ),
                );
              }
              if (isAdmin) {
                groups.add(
                  FItemGroup(
                    divider: FItemDivider.none,
                    children: [
                      FItem(
                        key: const Key('shell.gitDiff.pickRepoDir'),
                        prefix: const Icon(FLucideIcons.folderOpen, size: 14),
                        title: const Text('选择其他目录…'),
                        onPress: () async {
                          unawaited(controller.hide());
                          final picked = await _pickHostDirectory(
                            initialPath: state.rootPath,
                          );
                          if (picked != null && picked.trim().isNotEmpty) {
                            await _cubit.setRootPath(picked.trim());
                          }
                        },
                      ),
                      FItem(
                        key: const Key('shell.gitDiff.addRepoDir'),
                        prefix: const Icon(FLucideIcons.plus, size: 14),
                        title: const Text('添加对比仓库…'),
                        onPress: () async {
                          unawaited(controller.hide());
                          final picked = await _pickHostDirectory(
                            initialPath: state.rootPath,
                          );
                          if (picked != null && picked.trim().isNotEmpty) {
                            await _cubit.addTarget(
                              GitDiffTarget(
                                repoPath: picked.trim(),
                                scope: 'working',
                              ),
                            );
                          }
                        },
                      ),
                    ],
                  ),
                );
              }
              return groups;
            },
            builder: (ctx, controller, _) => FocusableInteractiveControl(
              key: const Key('shell.gitDiff.repoSelector'),
              semanticLabel: '切换仓库：$repoButtonLabel',
              onTap: controller.toggle,
              borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
              child: Container(
                constraints: const BoxConstraints(maxWidth: 160),
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 5),
                decoration: BoxDecoration(
                  color: tokens.canvas,
                  borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
                  border: Border.all(color: tokens.borderSubtle),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      FLucideIcons.folderGit2,
                      size: 13,
                      color: tokens.textSecondary,
                    ),
                    const SizedBox(width: 4),
                    Flexible(
                      child: Text(
                        repoButtonLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.typography.body.xs.copyWith(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          color: tokens.textPrimary,
                        ),
                      ),
                    ),
                    const SizedBox(width: 3),
                    Icon(
                      FLucideIcons.chevronDown,
                      size: 12,
                      color: tokens.textSecondary,
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 6),
          // Scope selector (Working Tree vs Base Branch vs Compare Refs)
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

    if (!state.isMultiRepo) {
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
        final subtitle = state.scope == GitDiffScope.compare
            ? '指定分支对比没有差异。'
            : state.scope == GitDiffScope.base
            ? '与基线分支相比没有差异。'
            : '工作区干净，修改文件后会显示在这里。';
        return _DiffEmptyState(
          key: const Key('shell.gitDiff.noChanges'),
          icon: FLucideIcons.checkCheck,
          title: '暂无变更',
          subtitle: subtitle,
        );
      }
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
    final selectedPath = state.selectedFilePath;
    final activeEntryId = state.activeEntry?.id ?? '';

    if (state.isMultiRepo) {
      var totalFiles = 0;
      for (final e in state.entries) {
        totalFiles += e.status?.files.length ?? 0;
      }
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
                '变更仓库 (${state.entries.length}) · $totalFiles 文件',
                style: theme.typography.body.xs.copyWith(
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                  color: tokens.textSecondary,
                ),
              ),
            ),
            Expanded(
              child: ListView(
                controller: _filesScrollController,
                padding: const EdgeInsets.all(6),
                children: [
                  for (final entry in state.entries)
                    _buildRepoGroupSection(
                      context,
                      state,
                      entry,
                      isWide: isWide,
                      activeEntryId: activeEntryId,
                      selectedPath: selectedPath,
                    ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    final files = state.status?.files ?? const <GitChangedFileView>[];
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
                    .commentsForFile(file.path, targetKey: activeEntryId)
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
                      unawaited(
                        _cubit.selectFile(file.path, targetId: activeEntryId),
                      );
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

  Widget _buildRepoGroupSection(
    BuildContext context,
    GitDiffState state,
    GitDiffTargetEntry entry, {
    required bool isWide,
    required String activeEntryId,
    required String? selectedPath,
  }) {
    final tokens = context.visualTokens;
    final theme = context.theme;
    final status = entry.status;
    final files = status?.files ?? const <GitChangedFileView>[];
    final isActiveRepo = entry.id == activeEntryId;
    final branchHint = entry.target.branchSpecLabel ?? entry.effectiveBranch;
    final statusErr = entry.statusError;
    final repoCommentCount = state.reviewComments
        .where((c) => c.targetKey == entry.id)
        .length;

    return Padding(
      key: Key('shell.gitDiff.repoSection.${entry.id}'),
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          FocusableInteractiveControl(
            semanticLabel: '切换仓库分组 ${entry.target.displayName}',
            onTap: () => _cubit.toggleTargetCollapsed(entry.id),
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
              decoration: BoxDecoration(
                color: isActiveRepo ? tokens.hover : Colors.transparent,
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
              ),
              child: Row(
                children: [
                  Icon(
                    entry.collapsed
                        ? FLucideIcons.chevronRight
                        : FLucideIcons.chevronDown,
                    size: 13,
                    color: tokens.textSecondary,
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          entry.target.displayName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.typography.body.xs.copyWith(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: tokens.textPrimary,
                          ),
                        ),
                        if (branchHint != null && branchHint.isNotEmpty)
                          Text(
                            branchHint,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.typography.body.xs.copyWith(
                              fontFamily: 'monospace',
                              fontSize: 9.5,
                              color: tokens.textTertiary,
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (repoCommentCount > 0) ...[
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
                        '$repoCommentCount',
                        style: theme.typography.body.xs.copyWith(
                          fontSize: 9.5,
                          fontWeight: FontWeight.w600,
                          color: tokens.actionFg,
                        ),
                      ),
                    ),
                    const SizedBox(width: 3),
                  ],
                  AppIconButton(
                    key: Key('shell.gitDiff.removeRepo.${entry.id}'),
                    semanticLabel: '移出仓库 ${entry.target.displayName}',
                    variant: FButtonVariant.ghost,
                    size: FButtonSizeVariant.xs,
                    onPress: () => unawaited(_cubit.removeTarget(entry.id)),
                    child: Icon(
                      FLucideIcons.x,
                      size: 11,
                      color: tokens.textTertiary,
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (!entry.collapsed) ...[
            if (entry.statusLoading && status == null)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: Center(
                  child: SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 1.5),
                  ),
                ),
              )
            else if (statusErr != null && status == null)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        statusErr,
                        style: theme.typography.body.xs.copyWith(
                          fontSize: 10.5,
                          color: tokens.dangerText,
                        ),
                      ),
                    ),
                    AppIconButton(
                      semanticLabel: '重试加载 ${entry.target.displayName}',
                      variant: FButtonVariant.ghost,
                      size: FButtonSizeVariant.xs,
                      onPress: () =>
                          unawaited(_cubit.loadStatus(targetId: entry.id)),
                      child: const Icon(FLucideIcons.refreshCw, size: 12),
                    ),
                  ],
                ),
              )
            else if (status != null && !status.isGitRepo)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                child: Text(
                  '非 Git 仓库',
                  style: theme.typography.body.xs.copyWith(
                    fontSize: 10.5,
                    color: tokens.textTertiary,
                  ),
                ),
              )
            else if (files.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                child: Text(
                  '暂无变更',
                  style: theme.typography.body.xs.copyWith(
                    fontSize: 10.5,
                    color: tokens.textTertiary,
                  ),
                ),
              )
            else
              for (final file in files)
                Padding(
                  padding: const EdgeInsets.only(left: 10, bottom: 2),
                  child: _ChangedFileTile(
                    key: Key('shell.gitDiff.file.${entry.id}.${file.path}'),
                    file: file,
                    active: isActiveRepo && file.path == selectedPath,
                    commentCount: state
                        .commentsForFile(file.path, targetKey: entry.id)
                        .length,
                    onTap: () {
                      setState(() => _editingAnchor = null);
                      unawaited(
                        _cubit.selectFile(file.path, targetId: entry.id),
                      );
                      if (!isWide) {
                        setState(() => _narrowShowingDiff = true);
                      }
                    },
                  ),
                ),
          ],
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
                  FocusableInteractiveControl(
                    key: const Key('shell.gitDiff.quoteToChatButton'),
                    semanticLabel: state.hasLineSelection
                        ? '引用已选 ${state.selectedLines.length} 行到对话'
                        : '引用到对话',
                    onTap: () => _quoteSelectedOrActiveDiff(state),
                    borderRadius: BorderRadius.circular(
                      AppVisualTokens.radiusXs,
                    ),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: state.hasLineSelection
                            ? tokens.active
                            : tokens.canvas,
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
                            state.hasLineSelection
                                ? '引用 (${state.selectedLines.length})'
                                : '引用到对话',
                            style: theme.typography.body.xs.copyWith(
                              fontSize: 11,
                              fontWeight: FontWeight.w500,
                              color: tokens.textPrimary,
                            ),
                          ),
                        ],
                      ),
                    ),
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

  Widget _buildUnifiedDiffView(
    BuildContext context,
    GitDiffState state, {
    required String language,
    required CodeHighlightPalette palette,
    required TextStyle baseStyle,
  }) {
    final tokens = context.visualTokens;
    final filePath = state.activeDiff?.filePath ?? state.selectedFilePath ?? '';
    // Hoist loop-invariant nullable anchor fields before the loop to avoid
    // Dart 3.13.7 AOT LICM speculative null dereference.
    final activeAnchor = _editingAnchor;
    final anchorFlatIndex =
        activeAnchor != null && activeAnchor.filePath == filePath
        ? activeAnchor.flatIndex
        : null;
    final anchorLineLabel = activeAnchor?.lineLabel ?? '';
    final anchorStartLine = activeAnchor?.startLine ?? 1;
    final anchorEndLine = activeAnchor?.endLine ?? 1;
    final anchorSide = activeAnchor?.side ?? 'new';
    final anchorHunkHeader = activeAnchor?.hunkHeader ?? '';
    final anchorCodeSnippet = activeAnchor?.codeSnippet ?? '';
    final rows = <Widget>[];
    for (final hunk in state.hunks) {
      rows.add(_HunkHeaderRow(header: hunk.header, baseStyle: baseStyle));
      for (final line in hunk.lines) {
        final selected = state.isLineSelected(line.flatIndex);
        final side = line.kind == DiffLineKind.removed ? 'old' : 'new';
        final lineNum = side == 'old'
            ? (line.oldLine ?? line.primaryLineNumber)
            : (line.newLine ?? line.primaryLineNumber);
        rows.add(
          _UnifiedDiffLineRow(
            key: Key('shell.gitDiff.line.${line.flatIndex}'),
            line: line,
            selected: selected,
            language: language,
            palette: palette,
            baseStyle: baseStyle,
            tokens: tokens,
            onTap: () {
              final shift = HardwareKeyboard.instance.isShiftPressed;
              _cubit.toggleLineSelection(line.flatIndex, extendRange: shift);
            },
            onAddComment: () =>
                _openCommentEditor(state, hunk, line, side: side),
          ),
        );
        if (lineNum != null) {
          final drafts = state.commentsForLine(
            filePath,
            lineNumber: lineNum,
            side: side,
          );
          for (final draft in drafts) {
            rows.add(
              InlineReviewCommentCard(
                key: ValueKey('comment.${draft.id}'),
                draft: draft,
                onSaveEdit: (body) =>
                    _cubit.updateReviewComment(draft.id, body),
                onDelete: () => _cubit.deleteReviewComment(draft.id),
                onEditingChanged: _handleCardEditingChanged,
              ),
            );
          }
        }
        if (anchorFlatIndex == line.flatIndex) {
          rows.add(
            InlineReviewCommentEditor(
              lineLabel: anchorLineLabel,
              onCancel: () {
                setState(() => _editingAnchor = null);
                _tabFocusNode.requestFocus();
              },
              onSubmit: (body) {
                _cubit.addReviewComment(
                  filePath: filePath,
                  startLine: anchorStartLine,
                  endLine: anchorEndLine,
                  side: anchorSide,
                  hunkHeader: anchorHunkHeader,
                  codeSnippet: anchorCodeSnippet,
                  body: body,
                );
                setState(() => _editingAnchor = null);
                _tabFocusNode.requestFocus();
              },
            ),
          );
        }
      }
    }

    return Scrollbar(
      controller: _diffVerticalScrollController,
      child: SingleChildScrollView(
        key: const Key('shell.gitDiff.unifiedScroll'),
        controller: _diffVerticalScrollController,
        child: SingleChildScrollView(
          controller: _diffHorizontalScrollController,
          scrollDirection: Axis.horizontal,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 420),
            child: IntrinsicWidth(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: rows,
              ),
            ),
          ),
        ),
      ),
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
    // Hoist loop-invariant nullable anchor fields before the loop to avoid
    // Dart 3.13.7 AOT LICM speculative null dereference.
    final activeAnchor = _editingAnchor;
    final anchorFlatIndex =
        activeAnchor != null && activeAnchor.filePath == filePath
        ? activeAnchor.flatIndex
        : null;
    final anchorLineLabel = activeAnchor?.lineLabel ?? '';
    final anchorStartLine = activeAnchor?.startLine ?? 1;
    final anchorEndLine = activeAnchor?.endLine ?? 1;
    final anchorSide = activeAnchor?.side ?? 'new';
    final anchorHunkHeader = activeAnchor?.hunkHeader ?? '';
    final anchorCodeSnippet = activeAnchor?.codeSnippet ?? '';
    final rows = <Widget>[];
    for (final hunk in state.hunks) {
      rows.add(_HunkHeaderRow(header: hunk.header, baseStyle: baseStyle));
      for (final pair in buildSplitDiffRows(hunk)) {
        final left = pair.left;
        final right = pair.right;
        rows.add(
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: _SplitHalfCell(
                    line: left,
                    showOldNumber: true,
                    selected:
                        left != null && state.isLineSelected(left.flatIndex),
                    language: language,
                    palette: palette,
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
                            state,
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
                    selected:
                        right != null && state.isLineSelected(right.flatIndex),
                    language: language,
                    palette: palette,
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
                            state,
                            hunk,
                            right,
                            side: 'new',
                          ),
                  ),
                ),
              ],
            ),
          ),
        );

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
              rows.add(
                InlineReviewCommentCard(
                  key: ValueKey('comment.${draft.id}'),
                  draft: draft,
                  onSaveEdit: (body) =>
                      _cubit.updateReviewComment(draft.id, body),
                  onDelete: () => _cubit.deleteReviewComment(draft.id),
                  onEditingChanged: _handleCardEditingChanged,
                ),
              );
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
              rows.add(
                InlineReviewCommentCard(
                  key: ValueKey('comment.${draft.id}'),
                  draft: draft,
                  onSaveEdit: (body) =>
                      _cubit.updateReviewComment(draft.id, body),
                  onDelete: () => _cubit.deleteReviewComment(draft.id),
                  onEditingChanged: _handleCardEditingChanged,
                ),
              );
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
        if (matchesLeft || matchesRight) {
          rows.add(
            InlineReviewCommentEditor(
              lineLabel: anchorLineLabel,
              onCancel: () {
                setState(() => _editingAnchor = null);
                _tabFocusNode.requestFocus();
              },
              onSubmit: (body) {
                _cubit.addReviewComment(
                  filePath: filePath,
                  startLine: anchorStartLine,
                  endLine: anchorEndLine,
                  side: anchorSide,
                  hunkHeader: anchorHunkHeader,
                  codeSnippet: anchorCodeSnippet,
                  body: body,
                );
                setState(() => _editingAnchor = null);
                _tabFocusNode.requestFocus();
              },
            ),
          );
        }
      }
    }

    return Scrollbar(
      controller: _diffVerticalScrollController,
      child: SingleChildScrollView(
        key: const Key('shell.gitDiff.splitScroll'),
        controller: _diffVerticalScrollController,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: rows,
        ),
      ),
    );
  }
}

class _BranchPickerMenuBody extends StatefulWidget {
  final String entryId;
  final GitDiffCubit cubit;
  final String? currentValue;
  final String label;
  final ValueChanged<String> onSelect;

  const _BranchPickerMenuBody({
    required this.entryId,
    required this.cubit,
    required this.currentValue,
    required this.label,
    required this.onSelect,
  });

  @override
  State<_BranchPickerMenuBody> createState() => _BranchPickerMenuBodyState();
}

class _BranchPickerMenuBodyState extends State<_BranchPickerMenuBody> {
  final TextEditingController _controller = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final theme = context.theme;
    return BlocBuilder<GitDiffCubit, GitDiffState>(
      bloc: widget.cubit,
      builder: (ctx, state) {
        final entry = state.entryById(widget.entryId);
        final refs = entry?.refs;
        final loading = entry?.refsLoading ?? false;
        final q = _query.trim().toLowerCase();
        final locals = (refs?.localBranches ?? const <String>[])
            .where((b) => q.isEmpty || b.toLowerCase().contains(q))
            .take(30)
            .toList();
        final remotes = (refs?.remoteBranches ?? const <String>[])
            .where((b) => q.isEmpty || b.toLowerCase().contains(q))
            .take(30)
            .toList();
        final exactMatch =
            locals.contains(_query.trim()) || remotes.contains(_query.trim());

        return SizedBox(
          width: 240,
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Semantics(
                  label: '搜索或输入${widget.label}',
                  child: FTextField(
                    key: Key('shell.gitDiff.refInput.${widget.label}'),
                    control: FTextFieldControl.managed(
                      controller: _controller,
                      onChange: (v) => setState(() => _query = v.text),
                    ),
                    hint: '搜索分支或输入 commit SHA…',
                    onSubmit: (v) {
                      final trimmed = v.trim();
                      if (trimmed.isNotEmpty) widget.onSelect(trimmed);
                    },
                  ),
                ),
                const SizedBox(height: 6),
                if (_query.trim().isNotEmpty && !exactMatch)
                  FocusableInteractiveControl(
                    semanticLabel: '使用引用 ${_query.trim()}',
                    onTap: () => widget.onSelect(_query.trim()),
                    borderRadius: BorderRadius.circular(4),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 5,
                      ),
                      child: Text(
                        '使用「${_query.trim()}」',
                        style: theme.typography.body.xs.copyWith(
                          color: tokens.textPrimary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                if (loading && refs == null)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 12),
                    child: Center(
                      child: SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 1.5),
                      ),
                    ),
                  )
                else
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 220),
                    child: SingleChildScrollView(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (locals.isNotEmpty) ...[
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 3,
                              ),
                              child: Text(
                                '本地分支',
                                style: theme.typography.body.xs.copyWith(
                                  fontSize: 10,
                                  color: tokens.textTertiary,
                                ),
                              ),
                            ),
                            for (final b in locals)
                              _refItemRow(
                                context,
                                ref: b,
                                selected: b == widget.currentValue,
                              ),
                          ],
                          if (remotes.isNotEmpty) ...[
                            Padding(
                              padding: const EdgeInsets.fromLTRB(6, 6, 6, 3),
                              child: Text(
                                '远程分支',
                                style: theme.typography.body.xs.copyWith(
                                  fontSize: 10,
                                  color: tokens.textTertiary,
                                ),
                              ),
                            ),
                            for (final b in remotes)
                              _refItemRow(
                                context,
                                ref: b,
                                selected: b == widget.currentValue,
                              ),
                          ],
                          if (locals.isEmpty && remotes.isEmpty && !loading)
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 8,
                              ),
                              child: Text(
                                '无匹配分支，可直接回车使用输入的引用。',
                                style: theme.typography.body.xs.copyWith(
                                  fontSize: 11,
                                  color: tokens.textTertiary,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _refItemRow(
    BuildContext context, {
    required String ref,
    required bool selected,
  }) {
    final tokens = context.visualTokens;
    final theme = context.theme;
    return FocusableInteractiveControl(
      semanticLabel: ref,
      selected: selected,
      onTap: () => widget.onSelect(ref),
      borderRadius: BorderRadius.circular(4),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        child: Row(
          children: [
            Icon(
              selected ? FLucideIcons.check : FLucideIcons.gitBranch,
              size: 12,
              color: selected ? tokens.textPrimary : tokens.textTertiary,
            ),
            const SizedBox(width: 5),
            Expanded(
              child: Text(
                ref,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.typography.body.xs.copyWith(
                  fontFamily: 'monospace',
                  fontSize: 11,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                  color: tokens.textPrimary,
                ),
              ),
            ),
          ],
        ),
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
  final bool selected;
  final String language;
  final CodeHighlightPalette palette;
  final TextStyle baseStyle;
  final AppVisualTokens tokens;
  final VoidCallback onTap;
  final VoidCallback onAddComment;

  const _UnifiedDiffLineRow({
    super.key,
    required this.line,
    required this.selected,
    required this.language,
    required this.palette,
    required this.baseStyle,
    required this.tokens,
    required this.onTap,
    required this.onAddComment,
  });

  @override
  State<_UnifiedDiffLineRow> createState() => _UnifiedDiffLineRowState();
}

class _UnifiedDiffLineRowState extends State<_UnifiedDiffLineRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final line = widget.line;
    final selected = widget.selected;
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

    final spans = highlightCodeLine(
      line.content,
      language: widget.language,
      baseStyle: baseStyle,
      palette: widget.palette,
    );

    final showPlus = _hovered || selected;

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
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
                    if (showPlus)
                      Positioned(
                        left: 3,
                        child: _GutterAddCommentButton(
                          key: Key(
                            'shell.gitDiff.addComment.${line.flatIndex}',
                          ),
                          onTap: widget.onAddComment,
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
              Padding(
                padding: const EdgeInsets.only(right: 16),
                child: Text.rich(TextSpan(children: spans), softWrap: false),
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
  final bool selected;
  final String language;
  final CodeHighlightPalette palette;
  final TextStyle baseStyle;
  final AppVisualTokens tokens;
  final VoidCallback? onTap;
  final VoidCallback? onAddComment;

  const _SplitHalfCell({
    required this.line,
    required this.showOldNumber,
    required this.selected,
    required this.language,
    required this.palette,
    required this.baseStyle,
    required this.tokens,
    required this.onTap,
    required this.onAddComment,
  });

  @override
  State<_SplitHalfCell> createState() => _SplitHalfCellState();
}

class _SplitHalfCellState extends State<_SplitHalfCell> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final current = widget.line;
    final tokens = widget.tokens;
    final baseStyle = widget.baseStyle;
    if (current == null) {
      return ColoredBox(color: tokens.panel.withValues(alpha: 0.5));
    }

    final bgColor = switch (current.kind) {
      DiffLineKind.added => tokens.diffAddedSurface,
      DiffLineKind.removed => tokens.diffRemovedSurface,
      DiffLineKind.context => Colors.transparent,
    };
    final effectiveBg = widget.selected
        ? Color.alphaBlend(tokens.active.withValues(alpha: 0.6), bgColor)
        : bgColor;
    final lineNumber = widget.showOldNumber ? current.oldLine : current.newLine;
    final numColor = switch (current.kind) {
      DiffLineKind.added => tokens.diffAddedMarker,
      DiffLineKind.removed => tokens.diffRemovedMarker,
      DiffLineKind.context => tokens.textTertiary,
    };
    final spans = highlightCodeLine(
      current.content,
      language: widget.language,
      baseStyle: baseStyle,
      palette: widget.palette,
    );
    final showPlus =
        (_hovered || widget.selected) && widget.onAddComment != null;

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: FocusableInteractiveControl(
        behavior: HitTestBehavior.opaque,
        borderRadius: BorderRadius.zero,
        selected: widget.selected,
        onTap: widget.onTap,
        child: Container(
          decoration: BoxDecoration(
            color: effectiveBg,
            border: widget.selected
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
                    if (showPlus)
                      Positioned(
                        left: 2,
                        child: _GutterAddCommentButton(
                          key: Key(
                            'shell.gitDiff.splitAddComment.${widget.showOldNumber ? 'L' : 'R'}.${current.flatIndex}',
                          ),
                          onTap: widget.onAddComment!,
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
                      TextSpan(children: spans),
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
