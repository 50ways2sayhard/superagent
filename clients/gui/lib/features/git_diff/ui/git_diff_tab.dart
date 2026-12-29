import 'dart:async';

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
import '../../../core/widgets/app_icon_button.dart';
import '../../../core/widgets/app_tooltip.dart';
import '../../../core/widgets/focusable_interactive_control.dart';
import '../../../core/widgets/quote_intent_scope.dart';
import '../../connect/state/connection_bloc.dart';
import '../../file_browser/ui/code_syntax_highlighter.dart';
import '../../governance/state/governance_bloc.dart';
import '../../shell/state/right_dock_cubit.dart';
import '../../shell/state/shell_layout_cubit.dart';
import '../state/diff_parser.dart';
import '../state/git_diff_cubit.dart';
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
  final void Function(String message)? onSendReviewBatch;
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
      startLine == endLine ? 'Line $startLine' : 'Lines $startLine-$endLine';
}

class _GitDiffTabState extends State<GitDiffTab> {
  late final GitDiffCubit _cubit;
  final ScrollController _filesScrollController = ScrollController();
  final ScrollController _diffVerticalScrollController = ScrollController();
  final ScrollController _diffHorizontalScrollController = ScrollController();
  final FocusNode _tabFocusNode = FocusNode(debugLabel: 'shell.gitDiff.focus');
  bool _narrowShowingDiff = false;
  _ActiveCommentAnchor? _editingAnchor;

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
    if (launcher != null) {
      await launcher(uri);
    } else {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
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
    // the draft to the full selected line range.
    if (state.hasLineSelection && state.isLineSelected(line.flatIndex)) {
      final selected = state.selectedLines;
      final nums = selected
          .map((l) => l.primaryLineNumber)
          .whereType<int>()
          .toList();
      if (nums.isNotEmpty) {
        nums.sort();
        startLine = nums.first;
        endLine = nums.last;
        snippet = selected.map((l) => '${l.marker}${l.content}').join('\n');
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
    final message = _cubit.takeReviewBatchMessage();
    if (message.isEmpty) return;
    setState(() => _editingAnchor = null);
    final sender = widget.onSendReviewBatch;
    if (sender != null) {
      sender(message);
      return;
    }
    // Fallback when embedded standalone without onSendReviewBatch.
    final fallbackFile =
        _cubit.state.activeDiff?.absolutePath ??
        _cubit.state.selectedFilePath ??
        '';
    widget.onQuoteFromFile?.call(
      message,
      filePath: fallbackFile,
      projectName: _projectNameForPath(fallbackFile),
    );
  }

  Future<void> _handleCommitOrPush(GitDiffState state) async {
    final status = state.status;
    if (status == null) return;
    final branch = status.branch ?? state.prStatus?.branch ?? 'HEAD';
    if (status.files.isEmpty) {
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
    );
    if (input == null || !mounted) return;
    await _cubit.commitAndPush(
      message: input.message,
      stageAll: input.stageAll,
      push: input.push,
    );
  }

  Future<void> _handleCreatePr(GitDiffState state) async {
    final branch = state.status?.branch ?? state.prStatus?.branch ?? 'feature';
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

  void _handleFixChecks(GitDiffState state) {
    final pr = state.prStatus?.pr;
    if (pr == null) return;
    final failing = pr.checks.where((c) => c.isFailing).toList();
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
    final sender = widget.onSendReviewBatch;
    if (sender != null) {
      sender(prompt);
    }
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
    return BlocProvider<GitDiffCubit>.value(
      value: _cubit,
      child: BlocBuilder<GitDiffCubit, GitDiffState>(
        builder: (context, state) {
          return LayoutBuilder(
            builder: (context, constraints) {
              final isWide = constraints.maxWidth >= kGitDiffWideBreakpoint;
              final effectiveMode = isWide
                  ? state.viewMode
                  : GitDiffViewMode.unified;
              return CallbackShortcuts(
                bindings: {
                  const SingleActivator(
                    LogicalKeyboardKey.enter,
                    meta: true,
                  ): () {
                    if (state.reviewComments.isNotEmpty &&
                        _editingAnchor == null) {
                      _submitReviewBatch();
                    }
                  },
                  const SingleActivator(
                    LogicalKeyboardKey.enter,
                    control: true,
                  ): () {
                    if (state.reviewComments.isNotEmpty &&
                        _editingAnchor == null) {
                      _submitReviewBatch();
                    }
                  },
                },
                child: Focus(
                  focusNode: _tabFocusNode,
                  autofocus: true,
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
                            mutationBusy: state.mutationBusy,
                            mutationError: state.mutationError,
                            mutationNotice: state.mutationNotice,
                            onCommitOrPush: () =>
                                unawaited(_handleCommitOrPush(state)),
                            onCreatePr: () => unawaited(_handleCreatePr(state)),
                            onOpenPr: () {
                              final url = state.prStatus?.pr?.url;
                              if (url != null && url.isNotEmpty) {
                                unawaited(_openExternalUrl(url));
                              }
                            },
                            onFixChecks: () => _handleFixChecks(state),
                            onMergePr: () => unawaited(_handleMergePr(state)),
                            onDismissFeedback: _cubit.dismissMutationFeedback,
                          ),
                        Expanded(
                          child: _buildBody(
                            context,
                            state,
                            isWide: isWide,
                            effectiveMode: effectiveMode,
                          ),
                        ),
                        if (state.reviewComments.isNotEmpty)
                          StickyReviewBar(
                            commentCount: state.reviewComments.length,
                            fileCount: state.reviewCommentFileCount,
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
        ? 'Base: ${state.status!.baseRef}'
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
                        unawaited(_cubit.setScope(scope));
                      },
                    ),
                ],
              ),
            ],
            builder: (ctx, controller, _) => InkWell(
              key: const Key('shell.gitDiff.scopeButton'),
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
                    label: 'Unified',
                    active: state.viewMode == GitDiffViewMode.unified,
                    onTap: () => _cubit.setViewMode(GitDiffViewMode.unified),
                  ),
                  _ModeSegmentButton(
                    key: const Key('shell.gitDiff.mode.split'),
                    label: 'Split',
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
              label: 'Refresh',
              onTap: state.statusLoading ? null : () => _cubit.refreshAll(),
            )
          else
            AppIconButton(
              key: const Key('shell.gitDiff.refreshButton'),
              semanticLabel: 'Refresh git diff',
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
                label: 'Open in IDE',
                onTap: () => _openInIde(ideTarget),
              )
            else
              AppIconButton(
                key: const Key('shell.gitDiff.openInIdeButton'),
                semanticLabel: 'Open in IDE',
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
  }) {
    final root = state.rootPath;
    if (root == null || root.isEmpty) {
      return const _DiffEmptyState(
        key: Key('shell.gitDiff.noProject'),
        icon: FLucideIcons.folderGit2,
        title: 'No local project selected',
        subtitle: 'Configure or select a local project to inspect git diffs.',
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
        title: 'Unable to load git status',
        subtitle: statusError,
        actionLabel: 'Retry',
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
        title: 'Not a Git repository',
        subtitle: 'This directory does not contain a Git repository.',
      );
    }

    if (status.files.isEmpty) {
      final subtitle = state.scope == GitDiffScope.base
          ? 'No differences found against the base branch.'
          : 'Working tree is clean. Modified files will appear here.';
      return _DiffEmptyState(
        key: const Key('shell.gitDiff.noChanges'),
        icon: FLucideIcons.checkCheck,
        title: 'No changes to display',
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
              'Changed Files (${files.length})',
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
                    semanticLabel: 'Back to changed files',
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
                              'Truncated (512 KiB)',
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
                if (state.scope == GitDiffScope.working && file != null) ...[
                  AppTooltip(
                    message: file.staged ? 'Unstage file' : 'Stage file',
                    excludeFromSemantics: true,
                    child: FocusableInteractiveControl(
                      key: const Key('shell.gitDiff.stageFileButton'),
                      semanticLabel: file.staged
                          ? 'Unstage file'
                          : 'Stage file',
                      onTap: state.mutationBusy
                          ? null
                          : () {
                              if (file.staged && !file.unstaged) {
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
                          file.staged && !file.unstaged ? 'Unstage' : 'Stage',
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
                    semanticLabel: 'Revert file changes',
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
                  InkWell(
                    key: const Key('shell.gitDiff.quoteToChatButton'),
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
                                ? 'Quote (${state.selectedLines.length})'
                                : 'Quote to Chat',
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
                    semanticLabel: 'Open file in IDE',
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
        title: 'Unable to load diff',
        subtitle: diffError,
        actionLabel: 'Retry',
        onAction: state.selectedFilePath != null
            ? () => _cubit.loadDiff(state.selectedFilePath!)
            : null,
      );
    }

    final diff = state.activeDiff;
    if (diff == null) {
      return const _DiffEmptyState(
        icon: FLucideIcons.fileDiff,
        title: 'Select a file',
        subtitle: 'Choose a changed file from the list to inspect its diff.',
      );
    }

    if (diff.binary) {
      return const _DiffEmptyState(
        key: Key('shell.gitDiff.binaryNotice'),
        icon: FLucideIcons.fileCode,
        title: 'Binary file',
        subtitle: 'Binary file diff preview is not available.',
      );
    }

    if (state.hunks.isEmpty) {
      return const _DiffEmptyState(
        icon: FLucideIcons.fileDiff,
        title: 'No textual changes',
        subtitle: 'File has no line-level diff hunks to display.',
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
                draft: draft,
                onSaveEdit: (body) =>
                    _cubit.updateReviewComment(draft.id, body),
                onDelete: () => _cubit.deleteReviewComment(draft.id),
              ),
            );
          }
        }
        final anchor = _editingAnchor;
        if (anchor != null &&
            anchor.filePath == filePath &&
            anchor.flatIndex == line.flatIndex) {
          rows.add(
            InlineReviewCommentEditor(
              lineLabel: anchor.lineLabel,
              onCancel: () {
                setState(() => _editingAnchor = null);
                _tabFocusNode.requestFocus();
              },
              onSubmit: (body) {
                _cubit.addReviewComment(
                  filePath: anchor.filePath,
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
                  draft: draft,
                  onSaveEdit: (body) =>
                      _cubit.updateReviewComment(draft.id, body),
                  onDelete: () => _cubit.deleteReviewComment(draft.id),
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
                  draft: draft,
                  onSaveEdit: (body) =>
                      _cubit.updateReviewComment(draft.id, body),
                  onDelete: () => _cubit.deleteReviewComment(draft.id),
                ),
              );
            }
          }
        }

        final anchor = _editingAnchor;
        final matchesLeft =
            anchor != null &&
            left != null &&
            anchor.filePath == filePath &&
            anchor.flatIndex == left.flatIndex;
        final matchesRight =
            anchor != null &&
            right != null &&
            anchor.filePath == filePath &&
            anchor.flatIndex == right.flatIndex;
        if (matchesLeft || matchesRight) {
          rows.add(
            InlineReviewCommentEditor(
              lineLabel: anchor.lineLabel,
              onCancel: () {
                setState(() => _editingAnchor = null);
                _tabFocusNode.requestFocus();
              },
              onSubmit: (body) {
                _cubit.addReviewComment(
                  filePath: anchor.filePath,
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
    return InkWell(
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
    return InkWell(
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
      message: 'Add inline comment',
      excludeFromSemantics: true,
      child: FocusableInteractiveControl(
        semanticLabel: 'Add inline comment',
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
