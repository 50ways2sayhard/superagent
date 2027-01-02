import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_theme.dart';

import 'package:superagent_ui/superagent_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/config/app_defaults.dart';
import '../../../core/models/fs_models.dart';
import '../../../core/models/governance_models.dart';
import '../../../core/models/hook_models.dart';
import '../../../core/models/plan_models.dart';
import '../../../core/models/ticket_models.dart';
import '../../../core/platform/external_editor.dart';
import '../../../core/platform/system_fonts.dart';
import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/utils/external_url.dart';
import '../../../core/widgets/accessible_popover.dart';
import '../../../core/widgets/action_feedback.dart';
import '../../../core/widgets/app_icon_button.dart';
import '../../../core/widgets/app_tooltip.dart';
import '../../../core/widgets/dock_toolbar.dart';
import '../../../core/widgets/focusable_interactive_control.dart';
import '../../../core/widgets/live_status_region.dart';
import '../../../core/widgets/quote_intent_scope.dart';
import '../../connect/state/connection_bloc.dart';
import '../../file_browser/ui/code_syntax_highlighter.dart';
import '../../plans/state/plans_bloc.dart';
import '../../shell/state/right_dock_cubit.dart';
import '../../shell/state/shell_layout_cubit.dart';
import '../../shell/ui/dialogs/directory_picker_dialog.dart';
import '../../tickets/state/ticket_board_cubit.dart';
import '../../tickets/state/ticket_detail_bloc.dart';
import '../state/diff_parser.dart';
import '../state/git_diff_cubit.dart';
import '../state/review_comment.dart';
import 'git_pr_action_bar.dart';
import 'inline_review_widgets.dart';
import 'pr_review_drawer.dart';

/// Responsive breakpoint matching `docs/RIGHT_DOCK_PRD.md:L90`.
const double kGitDiffWideBreakpoint = 640.0;

/// Formats a commit timestamp (epoch ms) into a compact relative label such as
/// `just now`, `12m ago`, `2h ago`, `3d ago`, `2mo ago`, or `1y ago`.
String formatRelativeCommitTime(int committedAtMs, {DateTime? now}) {
  if (committedAtMs <= 0) return '';
  final reference = now ?? DateTime.now();
  final diff = reference.millisecondsSinceEpoch - committedAtMs;
  if (diff < 60 * 1000) return 'just now';
  final minutes = diff ~/ (60 * 1000);
  if (minutes < 60) return '${minutes}m ago';
  final hours = minutes ~/ 60;
  if (hours < 24) return '${hours}h ago';
  final days = hours ~/ 24;
  if (days < 30) return '${days}d ago';
  final months = days ~/ 30;
  if (months < 12) return '${months}mo ago';
  final years = days ~/ 365;
  return '${years}y ago';
}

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
  final String? monoFontFamily;
  final double monoFontSize;
  final List<ProjectView> projects;
  final void Function(
    String selectedText, {
    required String filePath,
    String? projectName,
  })?
  onQuoteFromFile;
  final bool Function(String message, {DiffPromptKind kind})? onSendReviewBatch;
  final Future<bool> Function(Uri uri)? onLaunchUrl;
  final ExternalEditorPort externalEditor;
  final Duration? autoFixPollInterval;
  final AutoFixDispatchStore? autoFixStore;
  @visibleForTesting
  final DiffLineHighlighter? highlightLine;
  @visibleForTesting
  final VoidCallback? onDiffLineBuilt;

  const GitDiffTab({
    super.key,
    required this.tab,
    this.monoFontFamily,
    this.monoFontSize = defaultMonoFontSize,
    this.projects = const [],
    this.onQuoteFromFile,
    this.onSendReviewBatch,
    this.onLaunchUrl,
    this.externalEditor = const PlatformExternalEditorPort(),
    this.autoFixPollInterval,
    this.autoFixStore,
    @visibleForTesting this.highlightLine,
    @visibleForTesting this.onDiffLineBuilt,
  });

  @override
  State<GitDiffTab> createState() => _GitDiffTabState();
}

class _ActiveCommentAnchor {
  final String targetId;
  final String filePath;
  final int flatIndex;
  final int startLine;
  final int endLine;
  final String side;
  final String hunkHeader;
  final String codeSnippet;

  const _ActiveCommentAnchor({
    required this.targetId,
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

@visibleForTesting
class DiffHighlightCache {
  static const int defaultMaxEntries = 1024;

  final int maxEntries;
  List<DiffHunk>? _hunks;
  String? _language;
  TextStyle? _baseStyle;
  CodeHighlightPalette? _palette;
  DiffLineHighlighter? _highlighter;
  final Map<String, List<TextSpan>> _spansByContent = {};

  DiffHighlightCache({this.maxEntries = defaultMaxEntries});

  int get length => _spansByContent.length;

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
    final cached = _spansByContent.remove(content);
    if (cached != null) {
      _spansByContent[content] = cached;
      return cached;
    }
    final computed = (_highlighter ?? highlightCodeLine)(
      content,
      language: _language ?? 'plain',
      baseStyle: _baseStyle ?? const TextStyle(),
      palette: _palette ?? CodeHighlightPalette.forBrightness(Brightness.light),
    );
    if (maxEntries > 0) {
      while (_spansByContent.length >= maxEntries) {
        _spansByContent.remove(_spansByContent.keys.first);
      }
      _spansByContent[content] = computed;
    }
    return computed;
  }

  void clear() {
    _spansByContent.clear();
    _hunks = null;
    _language = null;
    _baseStyle = null;
    _palette = null;
    _highlighter = null;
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

final class _UnifiedPrReviewThreadItem extends _UnifiedDiffItem {
  final PrReviewThreadView thread;

  const _UnifiedPrReviewThreadItem(this.thread);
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

final class _SplitPrReviewThreadItem extends _SplitDiffItem {
  final PrReviewThreadView thread;

  const _SplitPrReviewThreadItem(this.thread);
}

class _GitDiffTabState extends State<GitDiffTab> {
  late final GitDiffCubit _cubit;
  final ScrollController _filesScrollController = ScrollController();
  final ScrollController _diffVerticalScrollController = ScrollController();
  final ScrollController _diffHorizontalScrollController = ScrollController();
  final FocusNode _tabFocusNode = FocusNode(debugLabel: 'shell.gitDiff.focus');
  final DiffHighlightCache _highlightCache = DiffHighlightCache();
  bool _narrowShowingDiff = false;
  String? _repoFilterId;
  bool _aiReviewBusy = false;
  _ActiveCommentAnchor? _editingAnchor;
  String _editorDraftText = '';
  final Map<String, String> _editingCardDrafts = {};
  final Map<String, String> _remoteThreadReplyDrafts = {};

  List<DiffHunk>? _measuredHunks;
  TextStyle? _measuredBaseStyle;
  TextScaler? _measuredTextScaler;
  TextDirection? _measuredTextDirection;
  double _cachedUnifiedMaxLineWidth = 0.0;

  TextStyle? _measuredSplitBaseStyle;
  TextScaler? _measuredSplitTextScaler;
  TextDirection? _measuredSplitTextDirection;
  double _cachedSplitRowHeight = 22.0;

  List<DiffHunk>? _unifiedItemsHunks;
  List<ReviewCommentDraft>? _unifiedItemsComments;
  PrReviewThreadsView? _unifiedItemsReviewThreads;
  String? _unifiedItemsFilePath;
  String? _unifiedItemsTargetId;
  _ActiveCommentAnchor? _unifiedItemsAnchor;
  List<_UnifiedDiffItem> _cachedUnifiedItems = const [];
  Map<String, int> _cachedUnifiedChildIndexByKey = const {};

  List<DiffHunk>? _splitItemsHunks;
  List<List<SplitDiffRow>>? _splitItemsRows;
  List<ReviewCommentDraft>? _splitItemsComments;
  PrReviewThreadsView? _splitItemsReviewThreads;
  String? _splitItemsFilePath;
  String? _splitItemsTargetId;
  _ActiveCommentAnchor? _splitItemsAnchor;
  List<_SplitDiffItem> _cachedSplitItems = const [];
  Map<String, int> _cachedSplitChildIndexByKey = const {};

  static String _commentEditorKeyValue(
    String targetKey,
    _ActiveCommentAnchor anchor,
  ) =>
      'commentEditor.$targetKey.${anchor.filePath}.${anchor.flatIndex}.${anchor.side}';

  void _clearEditorDraft() {
    _editingAnchor = null;
    _editorDraftText = '';
  }

  void _clearFileEditState() {
    _clearEditorDraft();
    _editingCardDrafts.clear();
  }

  void _resetFileEditStateIfNeeded() {
    if (_editingAnchor != null || _editingCardDrafts.isNotEmpty) {
      setState(_clearFileEditState);
    }
  }

  void _handleCardEditingChanged(
    String commentId,
    bool editing,
    String fallbackBody,
  ) {
    if (editing) {
      _editingCardDrafts.putIfAbsent(commentId, () => fallbackBody);
    } else {
      _editingCardDrafts.remove(commentId);
    }
  }

  bool _hasEditingCard(GitDiffState state) => _editingCardDrafts.keys.any(
    (id) => state.reviewComments.any((c) => c.id == id),
  );

  void _clearDiffViewCachesIfEmpty(GitDiffState state) {
    if (state.hunks.isEmpty && !state.diffLoading) {
      _clearDiffViewCaches();
    }
  }

  void _clearDiffViewCaches() {
    _highlightCache.clear();
    _measuredHunks = null;
    _cachedUnifiedMaxLineWidth = 0.0;
    _unifiedItemsHunks = null;
    _unifiedItemsComments = null;
    _unifiedItemsReviewThreads = null;
    _unifiedItemsFilePath = null;
    _unifiedItemsTargetId = null;
    _unifiedItemsAnchor = null;
    _cachedUnifiedItems = const [];
    _cachedUnifiedChildIndexByKey = const {};
    _splitItemsHunks = null;
    _splitItemsRows = null;
    _splitItemsComments = null;
    _splitItemsReviewThreads = null;
    _splitItemsFilePath = null;
    _splitItemsTargetId = null;
    _splitItemsAnchor = null;
    _cachedSplitItems = const [];
    _cachedSplitChildIndexByKey = const {};
  }

  bool _hasActiveTextInputFocus() {
    final focusCtx = FocusManager.instance.primaryFocus?.context;
    if (focusCtx == null) return false;
    if (focusCtx.widget is EditableText) return true;
    return focusCtx.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  List<ProjectView> get _localProjects => widget.projects
      .where((p) => p.isLocal && (p.path?.trim().isNotEmpty ?? false))
      .toList();

  Duration? _resolveProductionAutoFixPollInterval() {
    bool hasPollInterval<T>(Duration? Function(T bloc) getter) {
      try {
        final bloc = context.read<T?>();
        return bloc != null && getter(bloc) != null;
      } catch (_) {
        return false;
      }
    }

    if (hasPollInterval<TicketDetailBloc>((b) => b.pollInterval) ||
        hasPollInterval<PlansBloc>((b) => b.pollInterval)) {
      return AppDefaults.defaultAutoFixPollInterval;
    }
    return null;
  }

  @override
  void initState() {
    super.initState();
    _cubit = GitDiffCubit(
      sessionPort: context.read<ConnectionBloc>(),
      autoFixPollInterval:
          widget.autoFixPollInterval ?? _resolveProductionAutoFixPollInterval(),
      autoFixStore:
          widget.autoFixStore ?? SharedPreferencesAutoFixDispatchStore(),
      onAutoFixDispatch: _handleAutoFixDispatch,
    );
    unawaited(_initializeAndFocusIfNeeded());
  }

  void _handleAutoFixDispatch(
    List<PrReviewThreadView> threads, {
    required String prompt,
    int? prNumber,
    String? repoPath,
  }) {
    if (prompt.trim().isEmpty) return;
    widget.onSendReviewBatch?.call(prompt, kind: DiffPromptKind.reviewBatch);
  }

  void _handleSendPrThreadToAgent(
    GitDiffState state,
    PrReviewThreadView thread,
  ) {
    final prompt = formatPrReviewThreadPrompt(
      thread,
      repoPath: state.activeEntry?.effectiveRepoPath,
      prNumber: state.prStatus?.pr?.number ?? state.reviewThreads?.prNumber,
      prUrl: state.prStatus?.pr?.url ?? state.reviewThreads?.prUrl,
    );
    if (prompt.isEmpty) return;
    final sender = widget.onSendReviewBatch;
    if (sender != null) {
      sender(prompt, kind: DiffPromptKind.reviewBatch);
    } else if (widget.onQuoteFromFile != null) {
      widget.onQuoteFromFile!(
        prompt,
        filePath: thread.path,
        projectName: _projectNameForPath(thread.path),
      );
    }
  }

  void _handleFixReviews(GitDiffState state) {
    final unresolved = (state.reviewThreads?.threads ?? const [])
        .where((t) => t.isUnresolvedActive)
        .toList();
    if (unresolved.isEmpty) return;
    final prompt = formatPrReviewBatchPrompt(
      unresolved,
      repoPath: state.activeEntry?.effectiveRepoPath,
      prNumber: state.prStatus?.pr?.number ?? state.reviewThreads?.prNumber,
      prUrl: state.prStatus?.pr?.url ?? state.reviewThreads?.prUrl,
    );
    if (prompt.isEmpty) return;
    widget.onSendReviewBatch?.call(prompt, kind: DiffPromptKind.reviewBatch);
  }

  Future<void> _handleJumpToReviewThread(
    PrReviewThreadView thread, {
    required bool isWide,
  }) async {
    if (!isWide) {
      _cubit.toggleReviewDrawer(open: false);
      if (mounted && !_narrowShowingDiff) {
        setState(() => _narrowShowingDiff = true);
      }
    }
    await _cubit.jumpToReviewThread(thread);
    if (!mounted || _cubit.isClosed) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _cubit.isClosed) return;
      _scrollToHighlightedLine();
    });
  }

  Future<void> _initializeAndFocusIfNeeded() async {
    await _cubit.initialize(
      initialRoot: widget.tab.rootPath,
      initialTargets: widget.tab.diffTargets.isNotEmpty
          ? widget.tab.diffTargets
          : null,
      planId: widget.tab.diffPlanId,
      ticketId: widget.tab.diffTicketId,
      localProjects: _localProjects,
    );
    if (!mounted || _cubit.isClosed) return;
    await _focusTabFileAndLines();
  }

  Future<void> _focusTabFileAndLines() async {
    final filePath = widget.tab.previewFilePath?.trim();
    if (filePath == null || filePath.isEmpty) return;
    if (mounted && !_narrowShowingDiff) {
      setState(() => _narrowShowingDiff = true);
    }
    await _cubit.focusFileAndLines(
      filePath: filePath,
      startLine: widget.tab.highlightStartLine,
      endLine: widget.tab.highlightEndLine,
    );
    if (!mounted || _cubit.isClosed) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _cubit.isClosed) return;
      _scrollToHighlightedLine();
    });
  }

  void _scrollToHighlightedLine() {
    if (!_diffVerticalScrollController.hasClients) return;
    final state = _cubit.state;
    if (state.highlightedStartLine == null) return;
    int? matchIndex;
    if (_cachedUnifiedItems.isNotEmpty &&
        state.viewMode == GitDiffViewMode.unified) {
      for (var i = 0; i < _cachedUnifiedItems.length; i++) {
        final item = _cachedUnifiedItems[i];
        if (item is _UnifiedDiffLineItem &&
            state.isLineHighlighted(item.line)) {
          matchIndex = i;
          break;
        }
      }
    } else if (_cachedSplitItems.isNotEmpty) {
      for (var i = 0; i < _cachedSplitItems.length; i++) {
        final item = _cachedSplitItems[i];
        if (item is _SplitDiffPairItem) {
          final left = item.pair.left;
          final right = item.pair.right;
          if ((left != null && state.isLineHighlighted(left)) ||
              (right != null && state.isLineHighlighted(right))) {
            matchIndex = i;
            break;
          }
        }
      }
    }
    if (matchIndex == null) return;
    final rowHeight = state.viewMode == GitDiffViewMode.unified
        ? AppVisualTokens.minTargetSize
        : math.max(AppVisualTokens.minTargetSize, _cachedSplitRowHeight);
    final rawOffset = math.max(0.0, (matchIndex - 3) * rowHeight);
    final maxExtent = _diffVerticalScrollController.position.maxScrollExtent;
    _diffVerticalScrollController.jumpTo(rawOffset.clamp(0.0, maxExtent));
  }

  @override
  void didUpdateWidget(covariant GitDiffTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    final seqChanged = widget.tab.openSeq != oldWidget.tab.openSeq;
    final focusChanged =
        widget.tab.previewFilePath != oldWidget.tab.previewFilePath ||
        widget.tab.highlightStartLine != oldWidget.tab.highlightStartLine ||
        widget.tab.highlightEndLine != oldWidget.tab.highlightEndLine;
    final hasFocusTarget =
        widget.tab.previewFilePath?.trim().isNotEmpty == true;
    final nextTargets = widget.tab.diffTargets;
    final prevTargets = oldWidget.tab.diffTargets;
    final targetsChanged = nextTargets != prevTargets;
    if (nextTargets.isNotEmpty &&
        (targetsChanged || (seqChanged && !hasFocusTarget))) {
      _clearFileEditState();
      unawaited(
        _cubit
            .applyTargets(
              nextTargets,
              planId: widget.tab.diffPlanId,
              ticketId: widget.tab.diffTicketId,
            )
            .then((_) {
              if (mounted && !_cubit.isClosed && hasFocusTarget) {
                return _focusTabFileAndLines();
              }
            }),
      );
      return;
    }
    final nextRoot = widget.tab.rootPath?.trim();
    if (nextRoot != null &&
        nextRoot.isNotEmpty &&
        (nextRoot != oldWidget.tab.rootPath?.trim() ||
            (seqChanged && !hasFocusTarget)) &&
        nextRoot != _cubit.state.rootPath) {
      _clearFileEditState();
      unawaited(
        _cubit.setRootPath(nextRoot).then((_) {
          if (mounted && !_cubit.isClosed && hasFocusTarget) {
            return _focusTabFileAndLines();
          }
        }),
      );
      return;
    }
    if (hasFocusTarget && (focusChanged || seqChanged)) {
      unawaited(_focusTabFileAndLines());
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
    final uri = parseAllowedExternalUri(rawUrl);
    if (uri == null) return;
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

    final activeTargetId = state.activeEntry?.id ?? '';
    final existing = _editingAnchor;
    final sameAnchor =
        existing != null &&
        existing.targetId == activeTargetId &&
        existing.filePath == filePath &&
        existing.flatIndex == line.flatIndex &&
        existing.side == side;
    setState(() {
      if (!sameAnchor) {
        _editorDraftText = '';
      }
      _editingAnchor = _ActiveCommentAnchor(
        targetId: activeTargetId,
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
        setState(() {
          _clearEditorDraft();
          _editingCardDrafts.clear();
        });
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

  String? _resolveActiveTicketId(GitDiffState state) {
    final targetTicketId = (state.ticketId ?? widget.tab.diffTicketId)?.trim();
    if (targetTicketId != null && targetTicketId.isNotEmpty) {
      return targetTicketId;
    }
    try {
      final openId = context
          .read<TicketDetailBloc>()
          .state
          .openTicketId
          ?.trim();
      if (openId != null && openId.isNotEmpty) return openId;
    } catch (_) {
      // Isolated widget tests may not mount TicketDetailBloc.
    }
    return null;
  }

  int _resolveOpenTodoCount(BuildContext context, String? ticketId) {
    if (ticketId == null || ticketId.isEmpty) return 0;
    TicketDetailState? detailState;
    try {
      detailState = context.watch<TicketDetailBloc>().state;
    } catch (_) {
      detailState = null;
    }
    if (detailState != null &&
        detailState.openTicketId == ticketId &&
        detailState.todosLoaded) {
      return detailState.openTodoCount;
    }
    TicketBoardState? boardState;
    try {
      boardState = context.watch<TicketBoardCubit>().state;
    } catch (_) {
      boardState = null;
    }
    return boardState?.byId(ticketId)?.openTodoCount ?? 0;
  }

  void _handleOpenTodos(String ticketId) {
    try {
      context.read<TicketDetailBloc>().add(TicketPanelOpened(ticketId));
    } catch (_) {}
    try {
      context.read<RightDockCubit>().openTicketTab(ticketId, activate: true);
    } catch (_) {}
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
      ticketId: _resolveActiveTicketId(state),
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

  Future<void> _handleAiReview(GitDiffState state) async {
    if (_aiReviewBusy) return;
    final onSend = widget.onSendReviewBatch;
    final activeEntry = state.activeEntry;
    if (onSend == null || activeEntry == null) return;
    final activeEntryId = activeEntry.id;
    final repoPath = activeEntry.effectiveRepoPath.trim();
    if (repoPath.isEmpty) return;

    final scope = switch (activeEntry.scope) {
      GitDiffScope.working => 'working',
      GitDiffScope.base => 'base',
      GitDiffScope.compare => 'compare',
    };
    final status = activeEntry.status;
    final baseRef = status?.baseRef;
    final sourceRef = status?.sourceRef ?? activeEntry.target.sourceRef;
    final targetRef = status?.targetRef ?? activeEntry.target.targetRef;
    final compareMode = status?.compareMode ?? activeEntry.target.compareMode;
    final changedFiles =
        status?.files.map((f) => f.path).toList() ?? const <String>[];

    String? reviewMdPath;
    String? reviewMdContent;
    final fs = context
        .read<ConnectionBloc?>()
        ?.currentSession
        .repositories
        ?.workspaceFs;
    setState(() => _aiReviewBusy = true);
    try {
      if (fs != null) {
        try {
          final normalizedRoot = repoPath.endsWith('/')
              ? repoPath.substring(0, repoPath.length - 1)
              : repoPath;
          final candidatePath = '$normalizedRoot/REVIEW.md';
          final doc = await fs.readFile(path: candidatePath, maxBytes: 16384);
          final trimmed = doc.content?.trim() ?? '';
          if (trimmed.isNotEmpty) {
            reviewMdPath = candidatePath;
            reviewMdContent = trimmed;
          }
        } catch (_) {
          // REVIEW.md is optional; ignore if absent or unreadable.
        }
      }
      if (!mounted || _cubit.isClosed) return;
      final currentEntry = _cubit.state.activeEntry;
      if (currentEntry == null ||
          currentEntry.id != activeEntryId ||
          currentEntry.effectiveRepoPath.trim() != repoPath) {
        return;
      }

      final prompt = formatAiCodeReviewPrompt(
        repoPath: repoPath,
        repoLabel: currentEntry.target.label ?? _projectNameForPath(repoPath),
        scope: scope,
        baseRef: baseRef,
        sourceRef: sourceRef,
        targetRef: targetRef,
        compareMode: compareMode,
        changedFiles: changedFiles,
        autoFix: false,
        reviewMdPath: reviewMdPath,
        reviewMdContent: reviewMdContent,
      );
      onSend(prompt, kind: DiffPromptKind.aiReviewRequest);
    } finally {
      if (mounted) {
        setState(() => _aiReviewBusy = false);
      }
    }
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
    _editingCardDrafts.clear();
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
      fontFamilyOverride: widget.monoFontFamily,
      fontSize: fontSize ?? widget.monoFontSize,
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
    bool isSource = false,
  }) {
    final sa = context.saTokens;
    final display = (currentValue != null && currentValue.trim().isNotEmpty)
        ? currentValue.trim()
        : placeholder;
    final borderColor = isSource
        ? Color.lerp(sa.outlineVariant, sa.secondary, 0.40)!
        : sa.outlineVariant;
    final fgColor = (currentValue != null && currentValue.isNotEmpty)
        ? (isSource ? sa.secondary : sa.onSurface)
        : sa.outline;
    return AccessiblePopover(
      alignEnd: false,
      popupGap: 4,
      padding: EdgeInsets.zero,
      contentBuilder: (menuContext, close) => _BranchPickerMenuBody(
        entryId: entry.id,
        cubit: _cubit,
        currentValue: currentValue,
        label: semanticLabel,
        onSelect: (ref) {
          close();
          onSelected(ref);
        },
      ),
      triggerBuilder: (ctx, expanded, triggerFocusNode, toggle) =>
          FocusableInteractiveControl(
            key: buttonKey,
            focusNode: triggerFocusNode,
            expanded: expanded,
            semanticLabel: '$semanticLabel：$display',
            onTap: () {
              if (entry.refs == null && !entry.refsLoading) {
                unawaited(_cubit.loadRefs(entry.id));
              }
              toggle();
            },
            borderRadius: BorderRadius.circular(SaTokens.radiusXs),
            child: Container(
              constraints: const BoxConstraints(maxWidth: 180),
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: sa.surface,
                borderRadius: BorderRadius.circular(SaTokens.radiusXs),
                border: Border.all(color: borderColor),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    LucideIcons.gitBranch,
                    size: 11,
                    color: isSource ? sa.secondary : sa.onSurfaceVariant,
                  ),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      display,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: _monoStyle(ctx, fontSize: 10.5, color: fgColor),
                    ),
                  ),
                  const SizedBox(width: 3),
                  Icon(
                    LucideIcons.chevronDown,
                    size: 11,
                    color: isSource ? sa.secondary : sa.onSurfaceVariant,
                  ),
                ],
              ),
            ),
          ),
    );
  }

  Widget _buildCommitFilterPicker(
    BuildContext context,
    GitDiffTargetEntry entry,
  ) {
    final sa = context.saTokens;
    final theme = context.theme;
    final activeSha = entry.activeCommitSha;
    final activeCommit = entry.activeCommit;
    final isFiltered = entry.isCommitFilterActive;
    final shortSha =
        activeCommit?.shortSha ??
        activeSha?.substring(0, math.min(7, activeSha.length));
    final subject = activeCommit?.subject;
    final semanticLabel = isFiltered
        ? 'Filter by commit: ${shortSha ?? activeSha}${subject != null && subject.isNotEmpty ? ' · $subject' : ''}'
        : 'Filter by commit: All commits';

    return AccessiblePopover(
      alignEnd: false,
      popupGap: 4,
      padding: EdgeInsets.zero,
      contentBuilder: (menuContext, close) => _CommitPickerMenuBody(
        entryId: entry.id,
        cubit: _cubit,
        activeCommitSha: activeSha,
        onSelect: (sha) {
          close();
          _resetFileEditStateIfNeeded();
          unawaited(_cubit.selectCommit(sha, targetId: entry.id));
        },
      ),
      triggerBuilder: (ctx, expanded, triggerFocusNode, toggle) =>
          FocusableInteractiveControl(
            key: const Key('shell.gitDiff.commitFilterButton'),
            focusNode: triggerFocusNode,
            expanded: expanded,
            semanticLabel: semanticLabel,
            onTap: () {
              if (entry.commits == null && !entry.commitsLoading) {
                unawaited(_cubit.loadCommits(entry.id));
              }
              toggle();
            },
            borderRadius: BorderRadius.circular(SaTokens.radiusSm),
            child: Container(
              constraints: const BoxConstraints(minHeight: 28, maxWidth: 210),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: isFiltered
                    ? AppVisualTokens.accentSubtleSurface(sa.primary)
                    : sa.surface,
                borderRadius: BorderRadius.circular(SaTokens.radiusSm),
                border: Border.all(
                  color: isFiltered ? sa.primary : sa.outlineVariant,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    LucideIcons.gitCommitHorizontal,
                    size: 13,
                    color: isFiltered ? sa.primary : sa.onSurfaceVariant,
                  ),
                  const SizedBox(width: 5),
                  if (isFiltered && shortSha != null) ...[
                    Text(
                      shortSha,
                      style: buildMonoTextStyle(
                        base: theme.typography.body.xs,
                        fontSize: 11.5,
                        color: sa.primary,
                      ).copyWith(fontWeight: FontWeight.w600),
                    ),
                    if (subject != null && subject.isNotEmpty) ...[
                      Text(
                        ' · ',
                        style: theme.typography.body.xs.copyWith(
                          fontSize: 11.5,
                          color: sa.onSurfaceVariant,
                        ),
                      ),
                      Flexible(
                        child: Text(
                          subject,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.typography.body.xs.copyWith(
                            fontSize: 11.5,
                            color: sa.onSurface,
                          ),
                        ),
                      ),
                    ],
                  ] else
                    Flexible(
                      child: Text(
                        'All commits',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.typography.body.xs.copyWith(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w500,
                          color: sa.onSurface,
                        ),
                      ),
                    ),
                  const SizedBox(width: 4),
                  Icon(
                    LucideIcons.chevronDown,
                    size: 12,
                    color: isFiltered ? sa.primary : sa.onSurfaceVariant,
                  ),
                ],
              ),
            ),
          ),
    );
  }

  Widget _buildRepoPillsBar(BuildContext context, GitDiffState state) {
    final sa = context.saTokens;
    final effectiveFilterId = state.entries.any((e) => e.id == _repoFilterId)
        ? _repoFilterId
        : null;
    return Container(
      key: const Key('shell.gitDiff.repoPills'),
      padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
      decoration: BoxDecoration(
        color: sa.surface,
        border: Border(bottom: BorderSide(color: sa.outlineVariant)),
      ),
      child: Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          _DiffRepoPill(
            key: const Key('shell.gitDiff.repoPill.all'),
            label: '全部仓库 (${state.entries.length})',
            active: effectiveFilterId == null,
            onTap: () => setState(() => _repoFilterId = null),
          ),
          for (final entry in state.entries)
            _DiffRepoPill(
              key: Key('shell.gitDiff.repoPill.${entry.id}'),
              label: entry.target.displayName,
              active: effectiveFilterId == entry.id,
              onTap: () {
                setState(() => _repoFilterId = entry.id);
                if (state.activeEntry?.id != entry.id) {
                  _resetFileEditStateIfNeeded();
                  _cubit.selectTarget(entry.id);
                }
              },
            ),
        ],
      ),
    );
  }

  Widget _buildCompareBar(
    BuildContext context,
    GitDiffState state,
    GitDiffTargetEntry activeEntry,
  ) {
    final sa = context.saTokens;
    final theme = context.theme;
    final currentTarget = activeEntry.effectiveTargetRef;
    final currentSource = activeEntry.effectiveSourceRef;
    final isExternal = !_localProjects.any(
      (p) => (p.path?.trim() ?? '') == activeEntry.effectiveRepoPath,
    );
    return Container(
      key: const Key('shell.gitDiff.compareBar'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: sa.surfaceContainerLow,
        border: Border(bottom: BorderSide(color: sa.outlineVariant)),
      ),
      child: Wrap(
        spacing: 5,
        runSpacing: 5,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            '目标',
            style: theme.typography.body.xs.copyWith(
              fontSize: 10,
              color: sa.onSurfaceVariant,
            ),
          ),
          _buildRefPickerButton(
            context,
            buttonKey: const Key('shell.gitDiff.targetRefButton'),
            semanticLabel: '目标分支',
            placeholder: '选择目标分支',
            currentValue: currentTarget,
            entry: activeEntry,
            onSelected: (ref) {
              _resetFileEditStateIfNeeded();
              unawaited(_cubit.updateActiveCompare(targetRef: ref));
            },
          ),
          Icon(LucideIcons.arrowLeft, size: 12, color: sa.onSurfaceVariant),
          Text(
            '原分支',
            style: theme.typography.body.xs.copyWith(
              fontSize: 10,
              color: sa.onSurfaceVariant,
            ),
          ),
          _buildRefPickerButton(
            context,
            buttonKey: const Key('shell.gitDiff.sourceRefButton'),
            semanticLabel: '源分支',
            placeholder: 'HEAD',
            currentValue: currentSource,
            entry: activeEntry,
            isSource: true,
            onSelected: (ref) {
              _resetFileEditStateIfNeeded();
              unawaited(_cubit.updateActiveCompare(sourceRef: ref));
            },
          ),
          AppIconButton(
            key: const Key('shell.gitDiff.swapRefsButton'),
            semanticLabel: '交换源分支和目标分支',
            variant: SaButtonVariant.ghost,
            size: SaButtonSize.xs,
            onPress: () {
              _resetFileEditStateIfNeeded();
              unawaited(_cubit.swapCompareRefs());
            },
            child: const Icon(LucideIcons.arrowLeftRight, size: 13),
          ),
          if (isExternal && activeEntry.effectiveRepoPath.isNotEmpty)
            AppTooltip(
              message: activeEntry.effectiveRepoPath,
              child: Container(
                constraints: const BoxConstraints(maxWidth: 220),
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: sa.surface,
                  borderRadius: BorderRadius.circular(SaTokens.radiusXs),
                  border: Border.all(color: sa.outlineVariant),
                ),
                child: Text(
                  activeEntry.effectiveRepoPath,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: buildMonoTextStyle(
                    base: theme.typography.body.xs,
                    fontSize: 10.5,
                    color: sa.onSurfaceVariant,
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
    final isAdmin = context.select<ConnectionBloc?, bool>(
      (b) => b?.state.user?.admin == true,
    );
    final activeTicket = context.select<TicketDetailBloc?, TicketSummary?>(
      (b) => b?.state.ticket,
    );
    final activePlanDetail = context.select<PlansBloc?, PlanDetailView?>(
      (b) => b?.state.detail,
    );
    final knownPlans = context.select<PlansBloc?, List<PlanSummary>>(
      (b) => b?.state.plans ?? const [],
    );
    final viewingPlans = context.select<ShellLayoutCubit?, bool>(
      (c) => c?.state.section == NavSection.plans,
    );
    return BlocProvider<GitDiffCubit>.value(
      value: _cubit,
      child: BlocBuilder<GitDiffCubit, GitDiffState>(
        buildWhen: (prev, curr) =>
            prev.entries != curr.entries ||
            prev.activeTargetId != curr.activeTargetId ||
            prev.planId != curr.planId ||
            prev.ticketId != curr.ticketId ||
            prev.viewMode != curr.viewMode ||
            prev.selectedFilePath != curr.selectedFilePath ||
            prev.diffLoading != curr.diffLoading ||
            prev.diffError != curr.diffError ||
            prev.activeDiff != curr.activeDiff ||
            !identical(prev.hunks, curr.hunks) ||
            !identical(prev.reviewComments, curr.reviewComments) ||
            prev.reviewDrawerOpen != curr.reviewDrawerOpen ||
            prev.reviewFilter != curr.reviewFilter ||
            prev.selectedReviewThreadId != curr.selectedReviewThreadId ||
            prev.pendingThreadIds != curr.pendingThreadIds ||
            prev.autoFixDispatchedThreadIds !=
                curr.autoFixDispatchedThreadIds ||
            prev.threadErrors != curr.threadErrors ||
            prev.mutationBusy != curr.mutationBusy ||
            prev.mutationError != curr.mutationError ||
            prev.mutationNotice != curr.mutationNotice ||
            prev.highlightedFilePath != curr.highlightedFilePath ||
            prev.highlightedStartLine != curr.highlightedStartLine ||
            prev.highlightedEndLine != curr.highlightedEndLine ||
            !identical(prev.viewedFilesByScope, curr.viewedFilesByScope),
        builder: (context, state) {
          final reviewTarget = resolveDiffReviewTarget(
            diffPlanId: state.planId ?? widget.tab.diffPlanId,
            activePlanDetail: activePlanDetail,
            knownPlans: knownPlans,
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
                    !_hasEditingCard(state) &&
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
                        if (state.isMultiRepo)
                          _buildRepoPillsBar(context, state),
                        if (activeEntry != null &&
                            activeEntry.scope == GitDiffScope.compare)
                          _buildCompareBar(context, state, activeEntry),
                        if (state.status?.isGitRepo == true &&
                            activeEntry != null)
                          Builder(
                            builder: (ctx) {
                              final activeTicketId = _resolveActiveTicketId(
                                state,
                              );
                              final openTodoCount = _resolveOpenTodoCount(
                                ctx,
                                activeTicketId,
                              );
                              return GitPrActionBar(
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
                                openTodoCount: openTodoCount,
                                onCommitOrPush: () =>
                                    unawaited(_handleCommitOrPush(state)),
                                onCreatePr: () =>
                                    unawaited(_handleCreatePr(state)),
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
                                        _openExternalUrl(
                                          activeEntry.target.prUrl!,
                                        ),
                                      )
                                    : null,
                                onOpenTodos: activeTicketId != null
                                    ? () => _handleOpenTodos(activeTicketId)
                                    : null,
                                onFixChecks: () =>
                                    unawaited(_handleFixChecks(state)),
                                onMergePr: () =>
                                    unawaited(_handleMergePr(state)),
                                onAiReview: widget.onSendReviewBatch != null
                                    ? () => unawaited(_handleAiReview(state))
                                    : null,
                                aiReviewDisabled: _aiReviewBusy,
                                onDismissFeedback:
                                    _cubit.dismissMutationFeedback,
                                unresolvedReviewCount:
                                    state.unresolvedReviewCount,
                                totalReviewCount:
                                    state.reviewThreads?.threads.length ?? 0,
                                reviewDrawerOpen: state.reviewDrawerOpen,
                                onToggleReviewDrawer: () =>
                                    _cubit.toggleReviewDrawer(),
                                onFixReviews:
                                    isAdmin &&
                                        !activeEntry.isCrossBranchReadOnly &&
                                        widget.onSendReviewBatch != null
                                    ? () => _handleFixReviews(state)
                                    : null,
                                autoFixEnabled: state.autoFixEnabled,
                                onToggleAutoFix:
                                    isAdmin &&
                                        !activeEntry.isCrossBranchReadOnly &&
                                        widget.onSendReviewBatch != null
                                    ? (enabled) =>
                                          _cubit.setAutoFixEnabled(enabled)
                                    : null,
                              );
                            },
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
    final sa = context.saTokens;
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

    final hasIdeAction =
        widget.externalEditor.isSupported &&
        ideTarget != null &&
        ideTarget.isNotEmpty;

    return DockToolbar(
      key: const Key('shell.gitDiff.toolbar'),
      backgroundColor: sa.surface,
      showBottomBorder: !state.isMultiRepo,
      padding: EdgeInsets.fromLTRB(10, 6, 10, state.isMultiRepo ? 4 : 6),
      leading: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Repo / Preset selector
          Flexible(
            child: AccessiblePopoverMenu(
              alignEnd: false,
              popupGap: 4,
              entriesBuilder: (_) {
                final presets = _agentDiffPresets(context);
                final planTargets = _planWorkspaceTargets(context);
                final entries = <SaMenuEntry>[];
                if (presets.isNotEmpty) {
                  if (presets.length > 1) {
                    entries.add(
                      SaMenuItem(
                        key: const Key('shell.gitDiff.preset.all'),
                        icon: const Icon(LucideIcons.layers, size: 14),
                        label: '全部变更 (${presets.length} 个仓库)',
                        onSelected: () {
                          _resetFileEditStateIfNeeded();
                          unawaited(_cubit.applyTargets(presets));
                        },
                      ),
                    );
                  }
                  for (var i = 0; i < presets.length; i++) {
                    entries.add(
                      SaMenuItem(
                        key: Key('shell.gitDiff.preset.$i'),
                        icon: const Icon(LucideIcons.fileDiff, size: 14),
                        label: presets[i].displayName,
                        subtitle:
                            presets[i].branchSpecLabel ?? presets[i].repoPath,
                        onSelected: () {
                          _resetFileEditStateIfNeeded();
                          unawaited(_cubit.applyTargets([presets[i]]));
                        },
                      ),
                    );
                  }
                }
                if (planTargets.isNotEmpty) {
                  if (entries.isNotEmpty) entries.add(const SaMenuDivider());
                  for (final t in planTargets) {
                    entries.add(
                      SaMenuItem(
                        key: Key('shell.gitDiff.planTarget.${t.key}'),
                        icon: const Icon(LucideIcons.folderGit2, size: 14),
                        label: t.key,
                        subtitle: t.path,
                        onSelected: () {
                          _resetFileEditStateIfNeeded();
                          unawaited(_cubit.setRootPath(t.path));
                        },
                      ),
                    );
                  }
                }
                if (_localProjects.isNotEmpty) {
                  if (entries.isNotEmpty) entries.add(const SaMenuDivider());
                  for (final p in _localProjects) {
                    entries.add(
                      SaMenuItem(
                        key: Key('shell.gitDiff.project.${p.name}'),
                        icon: Icon(
                          state.rootPath == p.path?.trim()
                              ? LucideIcons.check
                              : LucideIcons.folder,
                          size: 14,
                        ),
                        label: p.name,
                        onSelected: () {
                          final path = p.path?.trim();
                          if (path != null && path.isNotEmpty) {
                            _resetFileEditStateIfNeeded();
                            unawaited(_cubit.setRootPath(path));
                          }
                        },
                      ),
                    );
                  }
                }
                if (isAdmin) {
                  if (entries.isNotEmpty) entries.add(const SaMenuDivider());
                  entries.add(
                    SaMenuItem(
                      key: const Key('shell.gitDiff.pickRepoDir'),
                      icon: const Icon(LucideIcons.folderOpen, size: 14),
                      label: '选择其他目录…',
                      onSelected: () async {
                        final picked = await _pickHostDirectory(
                          initialPath: state.rootPath,
                        );
                        if (picked != null && picked.trim().isNotEmpty) {
                          if (mounted) _resetFileEditStateIfNeeded();
                          await _cubit.setRootPath(picked.trim());
                        }
                      },
                    ),
                  );
                  entries.add(
                    SaMenuItem(
                      key: const Key('shell.gitDiff.addRepoDir'),
                      icon: const Icon(LucideIcons.plus, size: 14),
                      label: '添加对比仓库…',
                      onSelected: () async {
                        final picked = await _pickHostDirectory(
                          initialPath: state.rootPath,
                        );
                        if (picked != null && picked.trim().isNotEmpty) {
                          if (mounted) _resetFileEditStateIfNeeded();
                          await _cubit.addTarget(
                            GitDiffTarget(
                              repoPath: picked.trim(),
                              scope: 'working',
                            ),
                          );
                        }
                      },
                    ),
                  );
                }
                return entries;
              },
              triggerBuilder: (ctx, expanded, triggerFocusNode, toggle) =>
                  FocusableInteractiveControl(
                    key: const Key('shell.gitDiff.repoSelector'),
                    focusNode: triggerFocusNode,
                    expanded: expanded,
                    semanticLabel: '切换仓库：$repoButtonLabel',
                    onTap: toggle,
                    borderRadius: BorderRadius.circular(SaTokens.radiusSm),
                    child: Container(
                      constraints: const BoxConstraints(
                        maxWidth: 160,
                        minHeight: 28,
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: sa.surface,
                        borderRadius: BorderRadius.circular(SaTokens.radiusSm),
                        border: Border.all(color: sa.outlineVariant),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            LucideIcons.folderGit2,
                            size: 13,
                            color: sa.onSurfaceVariant,
                          ),
                          const SizedBox(width: 5),
                          Flexible(
                            child: Text(
                              repoButtonLabel,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.typography.body.xs.copyWith(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w500,
                                color: sa.onSurface,
                              ),
                            ),
                          ),
                          const SizedBox(width: 3),
                          Icon(
                            LucideIcons.chevronDown,
                            size: 12,
                            color: sa.onSurfaceVariant,
                          ),
                        ],
                      ),
                    ),
                  ),
            ),
          ),
          const SizedBox(width: 6),
          // Scope selector (Working Tree vs Base Branch vs Compare Refs)
          Flexible(
            child: AccessiblePopoverMenu(
              alignEnd: false,
              popupGap: 4,
              entriesBuilder: (_) => <SaMenuEntry>[
                for (final scope in GitDiffScope.values)
                  SaMenuItem(
                    key: Key('shell.gitDiff.scope.${scope.wireValue}'),
                    icon: Icon(
                      scope == state.scope
                          ? LucideIcons.check
                          : LucideIcons.gitBranch,
                      size: 14,
                    ),
                    label: scope.label,
                    onSelected: () {
                      if (_editingAnchor != null ||
                          _editingCardDrafts.isNotEmpty) {
                        setState(_clearFileEditState);
                      }
                      unawaited(_cubit.setScope(scope));
                    },
                  ),
              ],
              triggerBuilder: (ctx, expanded, triggerFocusNode, toggle) =>
                  FocusableInteractiveControl(
                    key: const Key('shell.gitDiff.scopeButton'),
                    focusNode: triggerFocusNode,
                    expanded: expanded,
                    semanticLabel: '切换对比范围：$scopeLabel',
                    onTap: toggle,
                    borderRadius: BorderRadius.circular(SaTokens.radiusSm),
                    child: Container(
                      constraints: const BoxConstraints(minHeight: 28),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: sa.surface,
                        borderRadius: BorderRadius.circular(SaTokens.radiusSm),
                        border: Border.all(color: sa.outlineVariant),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: Text(
                              scopeLabel,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: buildMonoTextStyle(
                                base: theme.typography.body.xs,
                                fontSize: 11.5,
                                color: sa.onSurface,
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          Icon(
                            LucideIcons.chevronDown,
                            size: 12,
                            color: sa.onSurfaceVariant,
                          ),
                        ],
                      ),
                    ),
                  ),
            ),
          ),
          if (activeEntry != null &&
              (activeEntry.status?.isGitRepo ?? false)) ...[
            const SizedBox(width: 6),
            Flexible(child: _buildCommitFilterPicker(context, activeEntry)),
          ],
        ],
      ),
      trailingBuilder: (context, _) => AccessiblePopoverMenu(
        alignEnd: true,
        popupGap: 4,
        entriesBuilder: (_) {
          final entries = <SaMenuEntry>[];
          if (isWide) {
            entries.add(
              SaMenuItem(
                key: const Key('shell.gitDiff.mode.unified'),
                icon: Icon(
                  state.viewMode == GitDiffViewMode.unified
                      ? LucideIcons.check
                      : LucideIcons.alignJustify,
                  size: 14,
                ),
                label: '统一视图',
                onSelected: () => _cubit.setViewMode(GitDiffViewMode.unified),
              ),
            );
            entries.add(
              SaMenuItem(
                key: const Key('shell.gitDiff.mode.split'),
                icon: Icon(
                  state.viewMode == GitDiffViewMode.split
                      ? LucideIcons.check
                      : LucideIcons.columns2,
                  size: 14,
                ),
                label: '分栏视图',
                onSelected: () => _cubit.setViewMode(GitDiffViewMode.split),
              ),
            );
          }
          if (activeEntry != null &&
              activeEntry.scope == GitDiffScope.compare) {
            if (entries.isNotEmpty) entries.add(const SaMenuDivider());
            entries.add(
              SaMenuItem(
                key: const Key('shell.gitDiff.compareMode.threeDot'),
                icon: Icon(
                  activeEntry.compareMode == GitCompareMode.threeDot
                      ? LucideIcons.check
                      : LucideIcons.gitCompareArrows,
                  size: 14,
                ),
                label: '... 三点对比',
                onSelected: () {
                  if (activeEntry.compareMode != GitCompareMode.threeDot) {
                    _resetFileEditStateIfNeeded();
                  }
                  unawaited(
                    _cubit.updateActiveCompare(
                      compareMode: GitCompareMode.threeDot,
                    ),
                  );
                },
              ),
            );
            entries.add(
              SaMenuItem(
                key: const Key('shell.gitDiff.compareMode.twoDot'),
                icon: Icon(
                  activeEntry.compareMode == GitCompareMode.twoDot
                      ? LucideIcons.check
                      : LucideIcons.gitCompare,
                  size: 14,
                ),
                label: '.. 两点对比',
                onSelected: () {
                  if (activeEntry.compareMode != GitCompareMode.twoDot) {
                    _resetFileEditStateIfNeeded();
                  }
                  unawaited(
                    _cubit.updateActiveCompare(
                      compareMode: GitCompareMode.twoDot,
                    ),
                  );
                },
              ),
            );
          }
          if (entries.isNotEmpty) entries.add(const SaMenuDivider());
          entries.add(
            SaMenuItem(
              key: const Key('shell.gitDiff.refreshButton'),
              icon: const Icon(LucideIcons.refreshCw, size: 14),
              label: '刷新',
              enabled: !state.statusLoading,
              onSelected: () => unawaited(_cubit.refreshAll()),
            ),
          );
          if (hasIdeAction) {
            entries.add(
              SaMenuItem(
                key: const Key('shell.gitDiff.openInIdeButton'),
                icon: const Icon(LucideIcons.externalLink, size: 14),
                label: '在 IDE 中打开',
                onSelected: () => _openInIde(ideTarget),
              ),
            );
          }
          return entries;
        },
        triggerBuilder: (ctx, expanded, triggerFocusNode, toggle) =>
            FocusableInteractiveControl(
              key: const Key('shell.gitDiff.toolbarOverflow'),
              focusNode: triggerFocusNode,
              expanded: expanded,
              semanticLabel: '更多操作',
              onTap: toggle,
              borderRadius: BorderRadius.circular(SaTokens.radiusSm),
              builder: (ctx, hovered, _) => AppTooltip(
                message: '更多操作',
                excludeFromSemantics: true,
                child: Container(
                  width: 28,
                  height: 28,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: hovered ? sa.surfaceContainerHigh : sa.surface,
                    borderRadius: BorderRadius.circular(SaTokens.radiusSm),
                    border: Border.all(color: sa.outlineVariant),
                  ),
                  child: Icon(
                    LucideIcons.ellipsis,
                    size: 14,
                    color: hovered ? sa.onSurface : sa.onSurfaceVariant,
                  ),
                ),
              ),
            ),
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
      _clearDiffViewCachesIfEmpty(state);
      return const _DiffEmptyState(
        key: Key('shell.gitDiff.noProject'),
        icon: LucideIcons.folderGit2,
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
        _clearDiffViewCachesIfEmpty(state);
        return _DiffEmptyState(
          key: const Key('shell.gitDiff.error'),
          icon: LucideIcons.triangleAlert,
          title: '无法加载 Git 状态',
          subtitle: statusError,
          actionLabel: '重试',
          onAction: () => _cubit.loadStatus(),
        );
      }

      final status = state.status;
      if (status == null) {
        _clearDiffViewCachesIfEmpty(state);
        return const SizedBox.shrink();
      }

      if (!status.isGitRepo) {
        _clearDiffViewCachesIfEmpty(state);
        return const _DiffEmptyState(
          key: Key('shell.gitDiff.notGitRepo'),
          icon: LucideIcons.folderGit2,
          title: '非 Git 仓库',
          subtitle: '当前目录不包含 Git 仓库。',
        );
      }

      if (status.files.isEmpty) {
        _clearDiffViewCachesIfEmpty(state);
        final subtitle = state.scope == GitDiffScope.compare
            ? '指定分支对比没有差异。'
            : state.scope == GitDiffScope.base
            ? '与基线分支相比没有差异。'
            : '工作区干净，修改文件后会显示在这里。';
        return _DiffEmptyState(
          key: const Key('shell.gitDiff.noChanges'),
          icon: LucideIcons.checkCheck,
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
          Container(width: 1, color: context.saTokens.outlineVariant),
          Expanded(
            child: _buildDiffPane(
              context,
              state,
              isWide: true,
              effectiveMode: effectiveMode,
              canMutate: canMutate,
            ),
          ),
          if (state.reviewDrawerOpen)
            _buildPrReviewDrawer(
              context,
              state,
              isWide: true,
              canMutate: canMutate,
            ),
        ],
      );
    }

    if (state.reviewDrawerOpen) {
      return _buildPrReviewDrawer(
        context,
        state,
        isWide: false,
        canMutate: canMutate,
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

  Widget _buildPrReviewDrawer(
    BuildContext context,
    GitDiffState state, {
    required bool isWide,
    required bool canMutate,
  }) {
    final canSendToAgent =
        widget.onSendReviewBatch != null || widget.onQuoteFromFile != null;
    final effectiveCanMutate = canMutate && !state.isCrossBranchReadOnly;
    return PrReviewDrawer(
      threads: state.filteredReviewThreads,
      activeFilter: state.reviewFilter,
      unresolvedCount: state.unresolvedReviewCount,
      outdatedCount: state.outdatedReviewCount,
      resolvedCount: state.resolvedReviewCount,
      loading: state.reviewThreadsLoading,
      errorText: state.reviewThreadsError,
      selectedThreadId: state.selectedReviewThreadId,
      pendingThreadIds: state.pendingThreadIds,
      autoFixDispatchedThreadIds: state.autoFixDispatchedThreadIds,
      threadErrors: state.threadErrors,
      canMutate: effectiveCanMutate,
      autoFixEnabled: state.autoFixEnabled,
      truncated: state.reviewThreads?.truncated ?? false,
      fullWidth: !isWide,
      onSelectFilter: _cubit.setReviewFilter,
      onJumpToThread: (thread) =>
          unawaited(_handleJumpToReviewThread(thread, isWide: isWide)),
      onSendToAgent: canSendToAgent
          ? (thread) => _handleSendPrThreadToAgent(state, thread)
          : null,
      onToggleResolved: effectiveCanMutate
          ? (thread, resolved) => unawaited(
              _cubit.toggleReviewThreadResolved(
                threadId: thread.id,
                resolved: resolved,
              ),
            )
          : null,
      onRefresh: () => unawaited(_cubit.loadPrReviewThreads()),
      onClose: () => _cubit.toggleReviewDrawer(open: false),
    );
  }

  Widget _buildFilesSidebar(
    BuildContext context,
    GitDiffState state, {
    required bool isWide,
  }) {
    final sa = context.saTokens;
    final theme = context.theme;
    final selectedPath = state.selectedFilePath;
    final activeEntryId = state.activeEntry?.id ?? '';

    if (state.isMultiRepo) {
      final effectiveFilterId = state.entries.any((e) => e.id == _repoFilterId)
          ? _repoFilterId
          : null;
      final visibleEntries = effectiveFilterId == null
          ? state.entries
          : state.entries.where((e) => e.id == effectiveFilterId).toList();
      var totalFiles = 0;
      var totalViewed = 0;
      for (final e in visibleEntries) {
        totalFiles += e.status?.files.length ?? 0;
        totalViewed += state.viewedFileCountForEntry(e.id);
      }
      return ColoredBox(
        key: const Key('shell.gitDiff.fileList'),
        color: sa.surfaceContainerLow,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: sa.outlineVariant)),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      effectiveFilterId == null
                          ? '变更仓库 (${visibleEntries.length}) · $totalFiles 文件'
                          : '${visibleEntries.first.target.displayName} · $totalFiles 文件',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.typography.body.xs.copyWith(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w500,
                        color: sa.onSurfaceVariant,
                      ),
                    ),
                  ),
                  if (totalFiles > 0) ...[
                    const SizedBox(width: 6),
                    Text(
                      '$totalViewed/$totalFiles viewed',
                      key: const Key('shell.gitDiff.viewedProgress'),
                      style: theme.typography.body.xs.copyWith(
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                        color: sa.onSurfaceVariant,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ],
              ),
            ),
            Expanded(
              child: ListView(
                controller: _filesScrollController,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                children: [
                  for (final entry in visibleEntries)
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
    final activeEntry = state.activeEntry;
    final viewedCount = activeEntry != null
        ? state.viewedFileCountForEntry(activeEntry.id)
        : 0;
    return ColoredBox(
      key: const Key('shell.gitDiff.fileList'),
      color: sa.surfaceContainerLow,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: sa.outlineVariant)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '变更文件 (${files.length})',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.typography.body.xs.copyWith(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w500,
                      color: sa.onSurfaceVariant,
                    ),
                  ),
                ),
                if (files.isNotEmpty) ...[
                  const SizedBox(width: 6),
                  Text(
                    '$viewedCount/${files.length} viewed',
                    key: const Key('shell.gitDiff.viewedProgress'),
                    style: theme.typography.body.xs.copyWith(
                      fontSize: 11,
                      fontWeight: FontWeight.w500,
                      color: sa.onSurfaceVariant,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ],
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
                final viewed =
                    activeEntry != null &&
                    state.isFileViewed(file.path, targetId: activeEntry.id);
                final fileCommentCount = state
                    .commentsForFile(file.path, targetKey: activeEntryId)
                    .length;
                final unresolvedPrCount = state.unresolvedReviewCountForFile(
                  file.path,
                );
                return Padding(
                  padding: const EdgeInsets.only(bottom: 2),
                  child: _ChangedFileTile(
                    key: Key('shell.gitDiff.file.${file.path}'),
                    file: file,
                    active: active,
                    viewed: viewed,
                    commentCount: fileCommentCount,
                    onToggleViewed: () => _cubit.toggleFileViewed(
                      file.path,
                      targetId: activeEntryId,
                    ),
                    unresolvedPrReviewCount: unresolvedPrCount,
                    onTap: () {
                      if (!active) {
                        setState(_clearFileEditState);
                      }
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
    final sa = context.saTokens;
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
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _HoverRowSurface(
            borderRadius: BorderRadius.circular(SaTokens.radiusSm),
            hoverColor: sa.hoverOverlay,
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
            child: Row(
              children: [
                Expanded(
                  child: FocusableInteractiveControl(
                    key: Key('shell.gitDiff.repoGroupToggle.${entry.id}'),
                    semanticLabel: '切换仓库分组 ${entry.target.displayName}',
                    expanded: !entry.collapsed,
                    onTap: () => _cubit.toggleTargetCollapsed(entry.id),
                    borderRadius: BorderRadius.circular(SaTokens.radiusSm),
                    child: Row(
                      children: [
                        Icon(
                          entry.collapsed
                              ? LucideIcons.chevronRight
                              : LucideIcons.chevronDown,
                          size: 13,
                          color: sa.onSurfaceVariant,
                        ),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Flexible(
                                    child: Text(
                                      entry.target.displayName,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.typography.body.xs.copyWith(
                                        fontSize: 11.5,
                                        height: 1.25,
                                        fontWeight: FontWeight.w600,
                                        color: sa.onSurface,
                                      ),
                                    ),
                                  ),
                                  if (status != null &&
                                      status.isGitRepo &&
                                      files.isNotEmpty) ...[
                                    const SizedBox(width: 5),
                                    Text(
                                      '${files.length}',
                                      style: theme.typography.body.xs.copyWith(
                                        fontSize: 10.5,
                                        fontWeight: FontWeight.w500,
                                        color: sa.onSurfaceVariant,
                                        fontFeatures: const [
                                          FontFeature.tabularFigures(),
                                        ],
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                              if (branchHint != null &&
                                  branchHint.isNotEmpty) ...[
                                const SizedBox(height: 3),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 1,
                                  ),
                                  decoration: BoxDecoration(
                                    color: sa.surface,
                                    borderRadius: BorderRadius.circular(
                                      SaTokens.radiusFull,
                                    ),
                                    border: Border.all(
                                      color: sa.outlineVariant,
                                    ),
                                  ),
                                  child: Text(
                                    branchHint,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: buildMonoTextStyle(
                                      base: theme.typography.body.xs,
                                      fontSize: 10,
                                      height: 1.4,
                                      color: sa.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        if (repoCommentCount > 0) ...[
                          const SizedBox(width: 4),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 5,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: sa.primary,
                              borderRadius: BorderRadius.circular(
                                SaTokens.radiusFull,
                              ),
                            ),
                            child: Text(
                              '$repoCommentCount',
                              style: theme.typography.body.xs.copyWith(
                                fontSize: 9.5,
                                fontWeight: FontWeight.w600,
                                color: sa.onPrimary,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 2),
                AppIconButton(
                  key: Key('shell.gitDiff.removeRepo.${entry.id}'),
                  semanticLabel: '移出仓库 ${entry.target.displayName}',
                  variant: SaButtonVariant.ghost,
                  size: SaButtonSize.xs,
                  onPress: () {
                    _resetFileEditStateIfNeeded();
                    unawaited(_cubit.removeTarget(entry.id));
                  },
                  child: Icon(
                    LucideIcons.x,
                    size: 11,
                    color: sa.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          if (!entry.collapsed)
            Container(
              margin: const EdgeInsets.only(left: 10, top: 4),
              padding: const EdgeInsets.only(left: 6),
              decoration: BoxDecoration(
                border: Border(
                  left: BorderSide(color: sa.outlineVariant, width: 1),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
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
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 6,
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: LiveStatusRegion(
                              label: statusErr,
                              kind: LiveStatusKind.alert,
                              child: Text(
                                statusErr,
                                style: theme.typography.body.xs.copyWith(
                                  fontSize: 10.5,
                                  color: tokens.dangerText,
                                ),
                              ),
                            ),
                          ),
                          AppIconButton(
                            semanticLabel: '重试加载 ${entry.target.displayName}',
                            variant: SaButtonVariant.ghost,
                            size: SaButtonSize.xs,
                            onPress: () => unawaited(
                              _cubit.loadStatus(targetId: entry.id),
                            ),
                            child: const Icon(LucideIcons.refreshCw, size: 12),
                          ),
                        ],
                      ),
                    )
                  else if (status != null && !status.isGitRepo)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 5,
                      ),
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
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 5,
                      ),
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
                        padding: const EdgeInsets.only(bottom: 2),
                        child: _ChangedFileTile(
                          key: Key(
                            'shell.gitDiff.file.${entry.id}.${file.path}',
                          ),
                          file: file,
                          active: isActiveRepo && file.path == selectedPath,
                          viewed: state.isFileViewed(
                            file.path,
                            targetId: entry.id,
                          ),
                          commentCount: state
                              .commentsForFile(file.path, targetKey: entry.id)
                              .length,
                          onToggleViewed: () => _cubit.toggleFileViewed(
                            file.path,
                            targetId: entry.id,
                          ),
                          unresolvedPrReviewCount: isActiveRepo
                              ? state.unresolvedReviewCountForFile(file.path)
                              : 0,
                          onTap: () {
                            if (!(isActiveRepo && file.path == selectedPath)) {
                              setState(_clearFileEditState);
                            }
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
    final sa = context.saTokens;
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
    final activeEntry = state.activeEntry;
    final selectedPath = file?.path ?? state.selectedFilePath;
    final isCurrentFileViewed =
        activeEntry != null &&
        selectedPath != null &&
        selectedPath.isNotEmpty &&
        state.isFileViewed(selectedPath, targetId: activeEntry.id);
    final canMutateWorkingFile =
        canMutate &&
        state.scope == GitDiffScope.working &&
        !state.isCrossBranchReadOnly &&
        file != null;

    Widget buildFileHeader({int selectedCount = 0}) => DockToolbar(
      key: const Key('shell.gitDiff.fileHeader'),
      backgroundColor: sa.surfaceContainer,
      minHeight: 32,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      leadingBuilder: (context, isCompact) => Row(
        children: [
          if (!isWide) ...[
            AppIconButton.compact(
              key: const Key('shell.gitDiff.narrowBackButton'),
              semanticLabel: '返回变更文件列表',
              borderRadius: BorderRadius.circular(SaTokens.radiusSm),
              onPress: () => setState(() => _narrowShowingDiff = false),
              child: const Icon(LucideIcons.arrowLeft, size: 14),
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
                        color: sa.onSurface,
                      ).copyWith(fontWeight: FontWeight.w500),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    '+$addedCount',
                    style: _monoStyle(
                      context,
                      fontSize: 11.5,
                      color: tokens.diffAddedMarker,
                    ),
                  ),
                  const SizedBox(width: 4),
                  Text(
                    '-$removedCount',
                    style: _monoStyle(
                      context,
                      fontSize: 11.5,
                      color: tokens.diffRemovedMarker,
                    ),
                  ),
                  if (!isCompact && diff?.truncated == true) ...[
                    const SizedBox(width: 6),
                    Container(
                      key: const Key('shell.gitDiff.truncatedBadge'),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: tokens.statusWarningSurface,
                        borderRadius: BorderRadius.circular(
                          AppVisualTokens.radius2xs,
                        ),
                        border: Border.all(color: tokens.statusWarningBorder),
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
        ],
      ),
      trailingBuilder: isWide
          ? (context, _) => Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (canMutateWorkingFile) ...[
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
                      borderRadius: BorderRadius.circular(SaTokens.radiusSm),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: sa.surface,
                          borderRadius: BorderRadius.circular(
                            SaTokens.radiusSm,
                          ),
                          border: Border.all(color: sa.outlineVariant),
                        ),
                        child: Text(
                          canUnstage ? '取消暂存' : '暂存',
                          style: theme.typography.body.xs.copyWith(
                            fontSize: 11,
                            fontWeight: FontWeight.w500,
                            color: sa.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  AppIconButton(
                    key: const Key('shell.gitDiff.revertFileButton'),
                    semanticLabel: '撤回文件修改',
                    variant: SaButtonVariant.ghost,
                    size: SaButtonSize.xs,
                    onPress: state.mutationBusy
                        ? null
                        : () => unawaited(_handleRevertFile(file.path)),
                    child: Icon(
                      LucideIcons.undo2,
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
                        borderRadius: BorderRadius.circular(SaTokens.radiusSm),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: hasSelection
                                ? sa.surfaceContainerHigh
                                : sa.surface,
                            borderRadius: BorderRadius.circular(
                              SaTokens.radiusSm,
                            ),
                            border: Border.all(color: sa.outlineVariant),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                LucideIcons.quote,
                                size: 12,
                                color: hasSelection
                                    ? sa.onSurface
                                    : sa.onSurfaceVariant,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                hasSelection ? '引用 ($selectedCount)' : '引用到对话',
                                style: theme.typography.body.xs.copyWith(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w500,
                                  color: hasSelection
                                      ? sa.onSurface
                                      : sa.onSurfaceVariant,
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
                    variant: SaButtonVariant.ghost,
                    size: SaButtonSize.xs,
                    onPress: () => _openInIde(fullPath),
                    child: const Icon(LucideIcons.externalLink, size: 14),
                  ),
                ],
                if (activeEntry != null &&
                    selectedPath != null &&
                    selectedPath.isNotEmpty) ...[
                  const SizedBox(width: 6),
                  ConstrainedBox(
                    constraints: const BoxConstraints(
                      minHeight: AppVisualTokens.minTargetSize,
                      minWidth: AppVisualTokens.minTargetSize,
                    ),
                    child: Center(
                      child: SaCheckbox(
                        key: const Key('shell.gitDiff.headerViewedCheckbox'),
                        value: isCurrentFileViewed,
                        label: 'Viewed',
                        semanticLabel: isCurrentFileViewed
                            ? 'Mark $displayPath as unviewed'
                            : 'Mark $displayPath as viewed',
                        onChanged: (next) => _cubit.setFileViewed(
                          selectedPath,
                          next ?? false,
                          targetId: activeEntry.id,
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            )
          : null,
      overflowActions: isWide
          ? const []
          : [
              if (activeEntry != null &&
                  selectedPath != null &&
                  selectedPath.isNotEmpty)
                DockToolbarAction(
                  key: const Key('shell.gitDiff.headerViewedCheckbox'),
                  icon: isCurrentFileViewed
                      ? LucideIcons.circleCheck
                      : LucideIcons.circle,
                  label: isCurrentFileViewed ? 'Unmark Viewed' : 'Mark Viewed',
                  semanticLabel: isCurrentFileViewed
                      ? 'Mark $displayPath as unviewed'
                      : 'Mark $displayPath as viewed',
                  onPress: () => _cubit.toggleFileViewed(
                    selectedPath,
                    targetId: activeEntry.id,
                  ),
                ),
              if (widget.externalEditor.isSupported &&
                  fullPath != null &&
                  fullPath.isNotEmpty)
                DockToolbarAction(
                  key: const Key('shell.gitDiff.fileOpenInIdeButton'),
                  icon: LucideIcons.externalLink,
                  label: '在 IDE 中打开',
                  semanticLabel: '在 IDE 中打开文件',
                  onPress: () => _openInIde(fullPath),
                ),
              if (canMutateWorkingFile)
                DockToolbarAction(
                  key: const Key('shell.gitDiff.stageFileButton'),
                  icon: canUnstage
                      ? LucideIcons.circleMinus
                      : LucideIcons.circleCheck,
                  label: canUnstage ? '取消暂存' : '暂存当前文件',
                  semanticLabel: canUnstage ? '取消暂存文件' : '暂存文件',
                  onPress: state.mutationBusy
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
                ),
              if (widget.onQuoteFromFile != null &&
                  diff != null &&
                  !diff.binary &&
                  state.hunks.isNotEmpty)
                DockToolbarAction(
                  key: const Key('shell.gitDiff.quoteToChatButton'),
                  icon: LucideIcons.quote,
                  label: selectedCount > 0 ? '引用 ($selectedCount)' : '引用到对话',
                  semanticLabel: selectedCount > 0
                      ? '引用已选 $selectedCount 行到对话'
                      : '引用到对话',
                  onPress: () => _quoteSelectedOrActiveDiff(_cubit.state),
                ),
              if (canMutateWorkingFile)
                DockToolbarAction(
                  key: const Key('shell.gitDiff.revertFileButton'),
                  icon: LucideIcons.undo2,
                  label: '撤回文件修改',
                  semanticLabel: '撤回文件修改',
                  destructive: true,
                  onPress: state.mutationBusy
                      ? null
                      : () => unawaited(_handleRevertFile(file.path)),
                ),
            ],
      overflowButtonKey: const Key('shell.gitDiff.fileHeaderOverflow'),
    );

    return ColoredBox(
      key: const Key('shell.gitDiff.diffPane'),
      color: sa.surface,
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: isWide ? 8 : 6,
          vertical: isWide ? 6 : 4,
        ),
        child: Container(
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: sa.surface,
            borderRadius: BorderRadius.circular(SaTokens.radiusDefault),
            border: Border.all(color: sa.outlineVariant),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Slim file card header
              if (isWide)
                buildFileHeader()
              else
                BlocSelector<GitDiffCubit, GitDiffState, int>(
                  selector: (s) => s.selectedLineCount,
                  builder: (context, selectedCount) =>
                      buildFileHeader(selectedCount: selectedCount),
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
                    canMutate: canMutate && !state.isCrossBranchReadOnly,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDiffContent(
    BuildContext context,
    GitDiffState state, {
    required GitDiffViewMode effectiveMode,
    required bool canMutate,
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
      _clearDiffViewCaches();
      return _DiffEmptyState(
        icon: LucideIcons.triangleAlert,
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
      _clearDiffViewCaches();
      return const _DiffEmptyState(
        icon: LucideIcons.fileDiff,
        title: '选择文件',
        subtitle: '从左侧列表中选择一个变更文件以查看差异。',
      );
    }

    if (diff.binary) {
      _clearDiffViewCaches();
      return const _DiffEmptyState(
        key: Key('shell.gitDiff.binaryNotice'),
        icon: LucideIcons.fileCode,
        title: '二进制文件',
        subtitle: '暂不支持预览二进制文件差异。',
      );
    }

    if (state.hunks.isEmpty) {
      _clearDiffViewCaches();
      return const _DiffEmptyState(
        icon: LucideIcons.fileDiff,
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
        canMutate: canMutate,
      );
    }
    return _buildUnifiedDiffView(
      context,
      state,
      language: language,
      palette: palette,
      baseStyle: baseStyle,
      canMutate: canMutate,
    );
  }

  static (int, bool) _estimatedVisualMetrics(String text) {
    var weight = 0;
    var hasNonAscii = false;
    for (var i = 0; i < text.length; i++) {
      final code = text.codeUnitAt(i);
      if (code > 0x7F) {
        weight += 2;
        hasNonAscii = true;
      } else {
        // Literal '\t' renders at ~1 space advance in Flutter TextPainter.
        weight += 1;
      }
    }
    return (weight, hasNonAscii);
  }

  static void _insertTopCandidate(
    List<(int, String)> top,
    int maxCandidates,
    int weight,
    String content,
  ) {
    if (top.length < maxCandidates) {
      top.add((weight, content));
      if (top.length == maxCandidates) {
        top.sort((a, b) => a.$1.compareTo(b.$1));
      }
    } else if (weight > top.first.$1) {
      top[0] = (weight, content);
      var idx = 0;
      while (idx + 1 < top.length && top[idx].$1 > top[idx + 1].$1) {
        final tmp = top[idx];
        top[idx] = top[idx + 1];
        top[idx + 1] = tmp;
        idx++;
      }
    }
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

    final candidates = <String>{};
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
      // characters as 2 columns and literal tabs as 1 to match TextPainter),
      // a dedicated non-ASCII bucket, and the longest raw string so
      // TextPainter measures the true widest line in O(1) layout calls.
      const maxCandidates = 32;
      const maxNonAsciiCandidates = 16;
      final top = <(int, String)>[];
      final topNonAscii = <(int, String)>[];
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
          final (w, hasNonAscii) = _estimatedVisualMetrics(content);
          _insertTopCandidate(top, maxCandidates, w, content);
          if (hasNonAscii) {
            _insertTopCandidate(topNonAscii, maxNonAsciiCandidates, w, content);
          }
        }
      }
      for (final entry in top) {
        candidates.add(entry.$2);
      }
      for (final entry in topNonAscii) {
        candidates.add(entry.$2);
      }
      if (maxRawContent != null) {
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

  double _ensureSplitRowHeight({
    required TextStyle baseStyle,
    required TextScaler textScaler,
    required TextDirection textDirection,
  }) {
    if (_measuredSplitBaseStyle == baseStyle &&
        _measuredSplitTextScaler == textScaler &&
        _measuredSplitTextDirection == textDirection) {
      return _cachedSplitRowHeight;
    }
    final scaledFontSize = textScaler.scale(baseStyle.fontSize ?? 12.0);
    final formulaHeight = scaledFontSize * (baseStyle.height ?? 1.45);
    final painter = TextPainter(
      text: TextSpan(text: 'Ag中文🚀', style: baseStyle),
      textDirection: textDirection,
      textScaler: textScaler,
      maxLines: 1,
    );
    double measuredHeight;
    try {
      painter.layout();
      measuredHeight = painter.height;
    } finally {
      painter.dispose();
    }
    _measuredSplitBaseStyle = baseStyle;
    _measuredSplitTextScaler = textScaler;
    _measuredSplitTextDirection = textDirection;
    _cachedSplitRowHeight = math.max(
      AppVisualTokens.minTargetSize,
      math.max(20.0, math.max(formulaHeight, measuredHeight)).ceilToDouble() +
          2.0,
    );
    return _cachedSplitRowHeight;
  }

  List<_UnifiedDiffItem> _ensureUnifiedItems(
    GitDiffState state,
    String filePath,
  ) {
    final activeAnchor = _editingAnchor;
    final activeTargetId = state.activeEntry?.id ?? '';
    if (identical(_unifiedItemsHunks, state.hunks) &&
        identical(_unifiedItemsComments, state.reviewComments) &&
        identical(_unifiedItemsReviewThreads, state.reviewThreads) &&
        _unifiedItemsFilePath == filePath &&
        _unifiedItemsTargetId == activeTargetId &&
        identical(_unifiedItemsAnchor, activeAnchor)) {
      return _cachedUnifiedItems;
    }

    // Hoist loop-invariant nullable anchor fields before the loop to avoid
    // Dart 3.13.7 AOT LICM speculative null dereference.
    final matchingAnchor =
        activeAnchor != null &&
            activeAnchor.targetId == activeTargetId &&
            activeAnchor.filePath == filePath
        ? activeAnchor
        : null;
    final anchorFlatIndex = matchingAnchor?.flatIndex ?? -1;
    final anchorKeyValue = matchingAnchor != null
        ? _commentEditorKeyValue(activeTargetId, matchingAnchor)
        : null;
    final items = <_UnifiedDiffItem>[];
    final indexByKey = <String, int>{};
    final seenCommentIds = <String>{};
    final seenThreadIds = <String>{};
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
            if (seenCommentIds.add(draft.id)) {
              indexByKey['comment.${draft.id}'] = items.length;
              items.add(_UnifiedCommentCardItem(draft));
            }
          }
          final threads = state.reviewThreadsForLine(
            filePath,
            lineNumber: lineNum,
            side: side,
          );
          for (final thread in threads) {
            if (seenThreadIds.add(thread.id)) {
              indexByKey['prThread.${thread.id}'] = items.length;
              items.add(_UnifiedPrReviewThreadItem(thread));
            }
          }
        }
        if (matchingAnchor != null &&
            anchorKeyValue != null &&
            anchorFlatIndex == line.flatIndex) {
          indexByKey[anchorKeyValue] = items.length;
          items.add(_UnifiedCommentEditorItem(matchingAnchor));
        }
      }
    }
    for (final thread in state.reviewThreadsForFile(filePath)) {
      if (seenThreadIds.add(thread.id)) {
        indexByKey['prThread.${thread.id}'] = items.length;
        items.add(_UnifiedPrReviewThreadItem(thread));
      }
    }

    _unifiedItemsHunks = state.hunks;
    _unifiedItemsComments = state.reviewComments;
    _unifiedItemsReviewThreads = state.reviewThreads;
    _unifiedItemsFilePath = filePath;
    _unifiedItemsTargetId = activeTargetId;
    _unifiedItemsAnchor = activeAnchor;
    _cachedUnifiedItems = items;
    _cachedUnifiedChildIndexByKey = indexByKey;
    return items;
  }

  List<_SplitDiffItem> _ensureSplitItems(GitDiffState state, String filePath) {
    final activeAnchor = _editingAnchor;
    final activeTargetId = state.activeEntry?.id ?? '';
    if (identical(_splitItemsHunks, state.hunks) &&
        identical(_splitItemsRows, state.splitRowsByHunk) &&
        identical(_splitItemsComments, state.reviewComments) &&
        identical(_splitItemsReviewThreads, state.reviewThreads) &&
        _splitItemsFilePath == filePath &&
        _splitItemsTargetId == activeTargetId &&
        identical(_splitItemsAnchor, activeAnchor)) {
      return _cachedSplitItems;
    }

    // Hoist loop-invariant nullable anchor fields before the loop to avoid
    // Dart 3.13.7 AOT LICM speculative null dereference.
    final matchingAnchor =
        activeAnchor != null &&
            activeAnchor.targetId == activeTargetId &&
            activeAnchor.filePath == filePath
        ? activeAnchor
        : null;
    final anchorFlatIndex = matchingAnchor?.flatIndex ?? -1;
    final anchorKeyValue = matchingAnchor != null
        ? _commentEditorKeyValue(activeTargetId, matchingAnchor)
        : null;
    final splitRowsByHunk = state.splitRowsByHunk;
    final items = <_SplitDiffItem>[];
    final indexByKey = <String, int>{};
    final seenCommentIds = <String>{};
    final seenThreadIds = <String>{};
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
        if (left != null &&
            left.kind == DiffLineKind.removed &&
            left.oldLine != null) {
          for (final draft in state.commentsForLine(
            filePath,
            lineNumber: left.oldLine!,
            side: 'old',
          )) {
            if (seenCommentIds.add(draft.id)) {
              indexByKey['comment.${draft.id}'] = items.length;
              items.add(_SplitCommentCardItem(draft));
            }
          }
          for (final thread in state.reviewThreadsForLine(
            filePath,
            lineNumber: left.oldLine!,
            side: 'old',
          )) {
            if (seenThreadIds.add(thread.id)) {
              indexByKey['prThread.${thread.id}'] = items.length;
              items.add(_SplitPrReviewThreadItem(thread));
            }
          }
        }
        if (right != null && right.newLine != null) {
          for (final draft in state.commentsForLine(
            filePath,
            lineNumber: right.newLine!,
            side: 'new',
          )) {
            if (seenCommentIds.add(draft.id)) {
              indexByKey['comment.${draft.id}'] = items.length;
              items.add(_SplitCommentCardItem(draft));
            }
          }
          for (final thread in state.reviewThreadsForLine(
            filePath,
            lineNumber: right.newLine!,
            side: 'new',
          )) {
            if (seenThreadIds.add(thread.id)) {
              indexByKey['prThread.${thread.id}'] = items.length;
              items.add(_SplitPrReviewThreadItem(thread));
            }
          }
        }

        final matchesLeft =
            anchorFlatIndex >= 0 &&
            left != null &&
            anchorFlatIndex == left.flatIndex;
        final matchesRight =
            anchorFlatIndex >= 0 &&
            right != null &&
            anchorFlatIndex == right.flatIndex;
        if ((matchesLeft || matchesRight) &&
            matchingAnchor != null &&
            anchorKeyValue != null) {
          indexByKey[anchorKeyValue] = items.length;
          items.add(_SplitCommentEditorItem(matchingAnchor));
        }
      }
    }
    for (final thread in state.reviewThreadsForFile(filePath)) {
      if (seenThreadIds.add(thread.id)) {
        indexByKey['prThread.${thread.id}'] = items.length;
        items.add(_SplitPrReviewThreadItem(thread));
      }
    }

    _splitItemsHunks = state.hunks;
    _splitItemsRows = state.splitRowsByHunk;
    _splitItemsComments = state.reviewComments;
    _splitItemsReviewThreads = state.reviewThreads;
    _splitItemsFilePath = filePath;
    _splitItemsTargetId = activeTargetId;
    _splitItemsAnchor = activeAnchor;
    _cachedSplitItems = items;
    _cachedSplitChildIndexByKey = indexByKey;
    return items;
  }

  Widget _buildInlinePrThreadCard(
    GitDiffState state,
    PrReviewThreadView thread, {
    required bool canMutate,
  }) {
    final canSendToAgent =
        widget.onSendReviewBatch != null || widget.onQuoteFromFile != null;
    return InlinePrReviewThreadCard(
      key: ValueKey('prThread.${thread.id}'),
      thread: thread,
      canMutate: canMutate,
      isBusy: state.isThreadPending(thread.id),
      isSelected: state.selectedReviewThreadId == thread.id,
      isQueuedForAutoFix: state.isThreadAutoFixDispatched(thread.id),
      errorText: state.threadErrorFor(thread.id),
      initialReplyText: _remoteThreadReplyDrafts[thread.id] ?? '',
      onReplyDraftChanged: (text) {
        if (text.isEmpty) {
          _remoteThreadReplyDrafts.remove(thread.id);
        } else {
          _remoteThreadReplyDrafts[thread.id] = text;
        }
      },
      onReply: canMutate
          ? (body, {required bool alsoResolve}) => _cubit.replyToReviewThread(
              threadId: thread.id,
              body: body,
              alsoResolve: alsoResolve,
            )
          : null,
      onToggleResolved: canMutate
          ? (resolved) => _cubit.toggleReviewThreadResolved(
              threadId: thread.id,
              resolved: resolved,
            )
          : null,
      onSendToAgent: canSendToAgent
          ? () => _handleSendPrThreadToAgent(state, thread)
          : null,
      onDismissError: () => _cubit.clearThreadError(thread.id),
    );
  }

  Widget _buildUnifiedDiffView(
    BuildContext context,
    GitDiffState state, {
    required String language,
    required CodeHighlightPalette palette,
    required TextStyle baseStyle,
    required bool canMutate,
  }) {
    final tokens = context.visualTokens;
    final filePath = state.activeDiff?.filePath ?? state.selectedFilePath ?? '';
    final activeTargetId = state.activeEntry?.id ?? '';
    _highlightCache.sync(
      hunks: state.hunks,
      language: language,
      baseStyle: baseStyle,
      palette: palette,
      highlighter: widget.highlightLine ?? highlightCodeLine,
    );
    final items = _ensureUnifiedItems(state, filePath);
    final childIndexByKey = _cachedUnifiedChildIndexByKey;
    final textScaler = MediaQuery.textScalerOf(context);
    final textDirection = Directionality.of(context);
    final maxLineWidth = _ensureUnifiedMaxLineWidth(
      hunks: state.hunks,
      baseStyle: baseStyle,
      textScaler: textScaler,
      textDirection: textDirection,
    );
    final dividerHeight = _ensureSplitRowHeight(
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
                findChildIndexCallback: (key) =>
                    key is ValueKey<String> ? childIndexByKey[key.value] : null,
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
                          dividerHeight: dividerHeight,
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
                        initialEditing: _editingCardDrafts.containsKey(
                          draft.id,
                        ),
                        initialDraftText: _editingCardDrafts[draft.id],
                        preserveEditingOnDispose: true,
                        onDraftChanged: (text) =>
                            _editingCardDrafts[draft.id] = text,
                        onSaveEdit: (body) {
                          _editingCardDrafts.remove(draft.id);
                          _cubit.updateReviewComment(draft.id, body);
                        },
                        onDelete: () {
                          _editingCardDrafts.remove(draft.id);
                          _cubit.deleteReviewComment(draft.id);
                        },
                        onEditingChanged: (editing) =>
                            _handleCardEditingChanged(
                              draft.id,
                              editing,
                              draft.body,
                            ),
                      ),
                    _UnifiedCommentEditorItem(:final anchor) =>
                      InlineReviewCommentEditor(
                        key: ValueKey(
                          _commentEditorKeyValue(activeTargetId, anchor),
                        ),
                        lineLabel: anchor.lineLabel,
                        initialText: _editorDraftText,
                        onTextChanged: (text) => _editorDraftText = text,
                        onCancel: () {
                          setState(_clearEditorDraft);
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
                          setState(_clearEditorDraft);
                          _tabFocusNode.requestFocus();
                        },
                      ),
                    _UnifiedPrReviewThreadItem(:final thread) =>
                      _buildInlinePrThreadCard(
                        state,
                        thread,
                        canMutate: canMutate,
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
    required bool canMutate,
  }) {
    final tokens = context.visualTokens;
    final filePath = state.activeDiff?.filePath ?? state.selectedFilePath ?? '';
    final activeTargetId = state.activeEntry?.id ?? '';
    _highlightCache.sync(
      hunks: state.hunks,
      language: language,
      baseStyle: baseStyle,
      palette: palette,
      highlighter: widget.highlightLine ?? highlightCodeLine,
    );
    final items = _ensureSplitItems(state, filePath);
    final childIndexByKey = _cachedSplitChildIndexByKey;
    final rowHeight = _ensureSplitRowHeight(
      baseStyle: baseStyle,
      textScaler: MediaQuery.textScalerOf(context),
      textDirection: Directionality.of(context),
    );
    final dividerHeight = math.max(AppVisualTokens.minTargetSize, rowHeight);

    return Scrollbar(
      controller: _diffVerticalScrollController,
      child: ListView.builder(
        key: const Key('shell.gitDiff.splitScroll'),
        controller: _diffVerticalScrollController,
        itemCount: items.length,
        findChildIndexCallback: (key) =>
            key is ValueKey<String> ? childIndexByKey[key.value] : null,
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
                        dividerHeight: dividerHeight,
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
                        dividerHeight: dividerHeight,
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
              initialEditing: _editingCardDrafts.containsKey(draft.id),
              initialDraftText: _editingCardDrafts[draft.id],
              preserveEditingOnDispose: true,
              onDraftChanged: (text) => _editingCardDrafts[draft.id] = text,
              onSaveEdit: (body) {
                _editingCardDrafts.remove(draft.id);
                _cubit.updateReviewComment(draft.id, body);
              },
              onDelete: () {
                _editingCardDrafts.remove(draft.id);
                _cubit.deleteReviewComment(draft.id);
              },
              onEditingChanged: (editing) =>
                  _handleCardEditingChanged(draft.id, editing, draft.body),
            ),
            _SplitCommentEditorItem(:final anchor) => InlineReviewCommentEditor(
              key: ValueKey(_commentEditorKeyValue(activeTargetId, anchor)),
              lineLabel: anchor.lineLabel,
              initialText: _editorDraftText,
              onTextChanged: (text) => _editorDraftText = text,
              onCancel: () {
                setState(_clearEditorDraft);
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
                setState(_clearEditorDraft);
                _tabFocusNode.requestFocus();
              },
            ),
            _SplitPrReviewThreadItem(:final thread) => _buildInlinePrThreadCard(
              state,
              thread,
              canMutate: canMutate,
            ),
          };
        },
      ),
    );
  }
}

class _CommitPickerMenuBody extends StatefulWidget {
  final String entryId;
  final GitDiffCubit cubit;
  final String? activeCommitSha;
  final ValueChanged<String?> onSelect;

  const _CommitPickerMenuBody({
    required this.entryId,
    required this.cubit,
    required this.activeCommitSha,
    required this.onSelect,
  });

  @override
  State<_CommitPickerMenuBody> createState() => _CommitPickerMenuBodyState();
}

class _CommitPickerMenuBodyState extends State<_CommitPickerMenuBody> {
  final TextEditingController _controller = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final sa = context.saTokens;
    final tokens = context.visualTokens;
    final theme = context.theme;

    return BlocBuilder<GitDiffCubit, GitDiffState>(
      bloc: widget.cubit,
      builder: (ctx, state) {
        final entry = state.entryById(widget.entryId);
        final commitsView = entry?.commits;
        final allCommits = commitsView?.commits ?? const <GitCommitInfoView>[];
        final loading = entry?.commitsLoading ?? false;
        final error = entry?.commitsError;
        final activeSha = entry?.activeCommitSha ?? widget.activeCommitSha;
        final q = _query.trim().toLowerCase();
        final filtered = q.isEmpty
            ? allCommits
            : allCommits.where((c) {
                return c.sha.toLowerCase().contains(q) ||
                    c.shortSha.toLowerCase().contains(q) ||
                    c.subject.toLowerCase().contains(q) ||
                    c.authorName.toLowerCase().contains(q);
              }).toList();

        return SizedBox(
          width: 360,
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Semantics(
                  label: 'Filter commits by message or SHA',
                  child: SaTextField(
                    key: const Key('shell.gitDiff.commitSearchInput'),
                    controller: _controller,
                    onChanged: (v) => setState(() => _query = v),
                    hint: 'Filter commits by message or SHA',
                  ),
                ),
                const SizedBox(height: 6),
                FocusableInteractiveControl(
                  key: const Key('shell.gitDiff.commitOption.all'),
                  semanticLabel: 'All commits (${allCommits.length})',
                  onTap: () => widget.onSelect(null),
                  borderRadius: BorderRadius.circular(SaTokens.radiusSm),
                  builder: (context, hovered, _) => Container(
                    constraints: const BoxConstraints(minHeight: 28),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: activeSha == null
                          ? AppVisualTokens.accentSubtleSurface(sa.primary)
                          : (hovered ? sa.hoverOverlay : Colors.transparent),
                      borderRadius: BorderRadius.circular(SaTokens.radiusSm),
                    ),
                    child: Row(
                      children: [
                        if (activeSha == null)
                          Icon(LucideIcons.check, size: 13, color: sa.primary)
                        else
                          const SizedBox(width: 13),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            allCommits.isNotEmpty
                                ? 'All commits (${allCommits.length})'
                                : 'All commits',
                            style: theme.typography.body.xs.copyWith(
                              fontSize: 12,
                              fontWeight: activeSha == null
                                  ? FontWeight.w600
                                  : FontWeight.w500,
                              color: activeSha == null
                                  ? sa.primary
                                  : sa.onSurface,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 4),
                  child: SaDivider(),
                ),
                if (loading && commitsView == null)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 16),
                    child: Center(
                      child: SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 1.5),
                      ),
                    ),
                  )
                else if (error != null && commitsView == null)
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 10,
                    ),
                    child: Text(
                      error,
                      style: theme.typography.body.xs.copyWith(
                        fontSize: 11,
                        color: tokens.dangerText,
                      ),
                    ),
                  )
                else if (filtered.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 12,
                    ),
                    child: Text(
                      q.isEmpty ? 'No commits found' : 'No matching commits',
                      style: theme.typography.body.xs.copyWith(
                        fontSize: 11.5,
                        color: sa.onSurfaceVariant,
                      ),
                    ),
                  )
                else
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 280),
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: filtered.length,
                      itemBuilder: (context, index) {
                        final commit = filtered[index];
                        final selected =
                            activeSha == commit.sha ||
                            activeSha == commit.shortSha;
                        final relTime = formatRelativeCommitTime(
                          commit.committedAt,
                        );
                        return FocusableInteractiveControl(
                          key: Key(
                            'shell.gitDiff.commitOption.${commit.shortSha}',
                          ),
                          semanticLabel:
                              '${commit.shortSha} ${commit.subject} $relTime',
                          onTap: () => widget.onSelect(commit.sha),
                          borderRadius: BorderRadius.circular(
                            SaTokens.radiusSm,
                          ),
                          builder: (context, hovered, _) => Container(
                            constraints: const BoxConstraints(minHeight: 30),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 5,
                            ),
                            decoration: BoxDecoration(
                              color: selected
                                  ? AppVisualTokens.accentSubtleSurface(
                                      sa.primary,
                                    )
                                  : (hovered
                                        ? sa.hoverOverlay
                                        : Colors.transparent),
                              borderRadius: BorderRadius.circular(
                                SaTokens.radiusSm,
                              ),
                            ),
                            child: Row(
                              children: [
                                if (selected)
                                  Icon(
                                    LucideIcons.check,
                                    size: 13,
                                    color: sa.primary,
                                  )
                                else
                                  const SizedBox(width: 13),
                                const SizedBox(width: 8),
                                Text(
                                  commit.shortSha,
                                  style: buildMonoTextStyle(
                                    base: theme.typography.body.xs,
                                    fontSize: 11.5,
                                    color: selected
                                        ? sa.primary
                                        : sa.onSurfaceVariant,
                                  ).copyWith(fontWeight: FontWeight.w600),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    commit.subject,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.typography.body.xs.copyWith(
                                      fontSize: 12,
                                      fontWeight: selected
                                          ? FontWeight.w600
                                          : FontWeight.w400,
                                      color: sa.onSurface,
                                    ),
                                  ),
                                ),
                                if (relTime.isNotEmpty) ...[
                                  const SizedBox(width: 8),
                                  Text(
                                    relTime,
                                    style: theme.typography.body.xs.copyWith(
                                      fontSize: 10.5,
                                      color: sa.outline,
                                      fontFeatures: const [
                                        FontFeature.tabularFigures(),
                                      ],
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                if (commitsView?.truncated == true) ...[
                  const SizedBox(height: 4),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Text(
                      'Showing latest ${allCommits.length} commits',
                      style: theme.typography.body.xs.copyWith(
                        fontSize: 10.5,
                        color: sa.outline,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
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
                  child: SaTextField(
                    key: Key('shell.gitDiff.refInput.${widget.label}'),
                    controller: _controller,
                    onChanged: (v) => setState(() => _query = v),
                    hint: '搜索分支或输入 commit SHA…',
                    onSubmitted: (v) {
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
                    borderRadius: BorderRadius.circular(
                      AppVisualTokens.radius2xs,
                    ),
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
      borderRadius: BorderRadius.circular(AppVisualTokens.radius2xs),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        child: Row(
          children: [
            Icon(
              selected ? LucideIcons.check : LucideIcons.gitBranch,
              size: 12,
              color: selected ? tokens.textPrimary : tokens.textTertiary,
            ),
            const SizedBox(width: 5),
            Expanded(
              child: Text(
                ref,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: buildMonoTextStyle(
                  base: theme.typography.body.xs,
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

class _DiffRepoPill extends StatelessWidget {
  final String label;
  final bool active;
  final VoidCallback onTap;

  const _DiffRepoPill({
    super.key,
    required this.label,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final sa = context.saTokens;
    final theme = context.theme;
    return FocusableInteractiveControl(
      semanticLabel: label,
      selected: active,
      onTap: onTap,
      borderRadius: BorderRadius.circular(SaTokens.radiusFull),
      builder: (context, hovered, _) => Container(
        constraints: const BoxConstraints(minHeight: 24),
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
        decoration: BoxDecoration(
          color: active
              ? sa.primary
              : (hovered ? sa.surfaceContainerLow : sa.surface),
          borderRadius: BorderRadius.circular(SaTokens.radiusFull),
          border: Border.all(color: active ? sa.primary : sa.outlineVariant),
        ),
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: buildMonoTextStyle(
            base: theme.typography.body.xs,
            fontSize: 11,
            color: active
                ? sa.onPrimary
                : (hovered ? sa.onSurface : sa.onSurfaceVariant),
          ).copyWith(fontWeight: active ? FontWeight.w500 : FontWeight.w400),
        ),
      ),
    );
  }
}

class _ChangedFileTile extends StatelessWidget {
  final GitChangedFileView file;
  final bool active;
  final bool viewed;
  final int commentCount;
  final int unresolvedPrReviewCount;
  final VoidCallback onTap;
  final VoidCallback? onToggleViewed;

  const _ChangedFileTile({
    super.key,
    required this.file,
    required this.active,
    this.viewed = false,
    this.commentCount = 0,
    this.unresolvedPrReviewCount = 0,
    required this.onTap,
    this.onToggleViewed,
  });

  @override
  Widget build(BuildContext context) {
    final sa = context.saTokens;
    final tokens = context.visualTokens;
    final theme = context.theme;
    final statusColor = switch (file.status) {
      'A' || '?' => tokens.diffAddedMarker,
      'D' => tokens.diffRemovedMarker,
      _ => sa.onSurfaceVariant,
    };

    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(SaTokens.radiusSm),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        hoverColor: sa.hoverOverlay,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
          decoration: BoxDecoration(
            color: active ? sa.surfaceContainer : Colors.transparent,
            borderRadius: BorderRadius.circular(SaTokens.radiusSm),
            border: Border.all(
              color: active ? sa.outlineVariant : Colors.transparent,
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (onToggleViewed != null) ...[
                InkWell(
                  onTap: onToggleViewed,
                  borderRadius: BorderRadius.circular(SaTokens.radiusXs),
                  canRequestFocus: false,
                  child: SizedBox(
                    width: AppVisualTokens.minTargetSize,
                    height: AppVisualTokens.minTargetSize,
                    child: Center(
                      child: SaCheckbox(
                        key: Key('shell.gitDiff.fileViewed.${file.path}'),
                        value: viewed,
                        semanticLabel: viewed
                            ? 'Mark ${file.fileName} as unviewed'
                            : 'Mark ${file.fileName} as viewed',
                        onChanged: (_) => onToggleViewed?.call(),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 4),
              ],
              Expanded(
                child: Opacity(
                  opacity: viewed ? 0.6 : 1.0,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              file.fileName,
                              style:
                                  buildMonoTextStyle(
                                    base: theme.typography.body.xs,
                                    fontSize: 11.5,
                                    height: 1.25,
                                    color: active
                                        ? sa.onSurface
                                        : sa.onSurfaceVariant,
                                  ).copyWith(
                                    fontWeight: active
                                        ? FontWeight.w600
                                        : FontWeight.w500,
                                  ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Text(
                            file.status,
                            style: buildMonoTextStyle(
                              base: theme.typography.body.xs,
                              fontSize: 10.5,
                              height: 1.2,
                              color: statusColor,
                            ).copyWith(fontWeight: FontWeight.w600),
                          ),
                        ],
                      ),
                      if (file.directoryPath != null) ...[
                        const SizedBox(height: 2),
                        Text(
                          file.directoryPath!,
                          style: buildMonoTextStyle(
                            base: theme.typography.body.xs,
                            fontSize: 10,
                            height: 1.2,
                            color: sa.outline,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                      const SizedBox(height: 3),
                      Row(
                        children: [
                          if (file.binary)
                            Text(
                              'BIN',
                              style: buildMonoTextStyle(
                                base: theme.typography.body.xs,
                                fontSize: 10,
                                color: sa.outline,
                              ),
                            )
                          else ...[
                            Text(
                              '+${file.added}',
                              style: buildMonoTextStyle(
                                base: theme.typography.body.xs,
                                fontSize: 10.5,
                                color: tokens.diffAddedMarker,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              '-${file.removed}',
                              style: buildMonoTextStyle(
                                base: theme.typography.body.xs,
                                fontSize: 10.5,
                                color: file.removed > 0
                                    ? tokens.diffRemovedMarker
                                    : sa.outline,
                              ),
                            ),
                          ],
                          if (commentCount > 0 ||
                              unresolvedPrReviewCount > 0) ...[
                            const Spacer(),
                            if (unresolvedPrReviewCount > 0)
                              Container(
                                key: Key(
                                  'shell.gitDiff.fileReviewBadge.${file.path}',
                                ),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 5,
                                  vertical: 1,
                                ),
                                decoration: BoxDecoration(
                                  color: tokens.statusWarningSurface,
                                  borderRadius: BorderRadius.circular(
                                    SaTokens.radiusFull,
                                  ),
                                  border: Border.all(
                                    color: tokens.statusWarningBorder,
                                  ),
                                ),
                                child: Text(
                                  '$unresolvedPrReviewCount',
                                  style: theme.typography.body.xs.copyWith(
                                    fontSize: 9.5,
                                    fontWeight: FontWeight.w600,
                                    color: tokens.statusWarning,
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                              ),
                            if (unresolvedPrReviewCount > 0 && commentCount > 0)
                              const SizedBox(width: 4),
                            if (commentCount > 0)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 5,
                                  vertical: 1,
                                ),
                                decoration: BoxDecoration(
                                  color: sa.primary,
                                  borderRadius: BorderRadius.circular(
                                    SaTokens.radiusFull,
                                  ),
                                ),
                                child: Text(
                                  '$commentCount',
                                  style: theme.typography.body.xs.copyWith(
                                    fontSize: 9.5,
                                    fontWeight: FontWeight.w600,
                                    color: sa.onPrimary,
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
    final sa = context.saTokens;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 3),
      color: sa.surfaceContainerLow,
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
                  color: sa.outline,
                ),
              ),
            ),
          ),
          Container(width: 1, height: 18, color: sa.outlineVariant),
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
                  color: sa.outline,
                ),
              ),
            ),
          ),
          Container(width: 1, height: 18, color: sa.outlineVariant),
          const SizedBox(width: 10),
          Flexible(
            child: Text(
              header,
              style: baseStyle.copyWith(color: sa.onSurfaceVariant),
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
  final double dividerHeight;
  final VoidCallback onTap;
  final VoidCallback onAddComment;

  const _UnifiedDiffLineRow({
    super.key,
    required this.line,
    required this.spans,
    required this.baseStyle,
    required this.tokens,
    required this.dividerHeight,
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
    final sa = context.saTokens;
    final highlighted = context.select<GitDiffCubit, bool>(
      (c) => c.state.isLineHighlighted(line),
    );
    final tokens = widget.tokens;
    final baseStyle = widget.baseStyle;
    final bgColor = switch (line.kind) {
      DiffLineKind.added => tokens.diffAddedSurface,
      DiffLineKind.removed => tokens.diffRemovedSurface,
      DiffLineKind.context => Colors.transparent,
    };
    final effectiveBg = selected
        ? Color.alphaBlend(tokens.diffActiveOverlay, bgColor)
        : highlighted
        ? Color.alphaBlend(tokens.statusInfoSurface, bgColor)
        : bgColor;
    final markerColor = switch (line.kind) {
      DiffLineKind.added => tokens.diffAddedMarker,
      DiffLineKind.removed => tokens.diffRemovedMarker,
      DiffLineKind.context => sa.outline,
    };
    final oldNumStyle = baseStyle.copyWith(
      fontSize: (baseStyle.fontSize ?? 12) - 1,
      color: line.kind == DiffLineKind.removed
          ? tokens.diffRemovedMarker
          : sa.outline,
    );
    final newNumStyle = baseStyle.copyWith(
      fontSize: (baseStyle.fontSize ?? 12) - 1,
      color: line.kind == DiffLineKind.added
          ? tokens.diffAddedMarker
          : sa.outline,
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
          constraints: BoxConstraints(minHeight: widget.dividerHeight),
          decoration: BoxDecoration(
            color: effectiveBg,
            border: selected
                ? Border(left: BorderSide(color: tokens.textPrimary, width: 2))
                : highlighted
                ? Border(left: BorderSide(color: tokens.statusInfo, width: 2))
                : null,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              SizedBox(
                width: (selected || highlighted) ? 44 : 46,
                height: widget.dividerHeight,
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
                      left: 0,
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
              Container(
                width: 1,
                height: widget.dividerHeight,
                color: sa.outlineVariant,
              ),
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
              Container(
                width: 1,
                height: widget.dividerHeight,
                color: sa.outlineVariant,
              ),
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
  final double dividerHeight;
  final VoidCallback? onTap;
  final VoidCallback? onAddComment;

  const _SplitHalfCell({
    required this.line,
    required this.showOldNumber,
    required this.spans,
    required this.baseStyle,
    required this.tokens,
    required this.dividerHeight,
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
    final sa = context.saTokens;
    final current = widget.line;
    final tokens = widget.tokens;
    final baseStyle = widget.baseStyle;
    final selected = context.select<GitDiffCubit, bool>(
      (c) => current != null && c.state.isLineSelected(current.flatIndex),
    );
    final highlighted = context.select<GitDiffCubit, bool>(
      (c) => current != null && c.state.isLineHighlighted(current),
    );
    if (current == null) {
      return ColoredBox(color: sa.surfaceContainerLow);
    }

    final bgColor = switch (current.kind) {
      DiffLineKind.added => tokens.diffAddedSurface,
      DiffLineKind.removed => tokens.diffRemovedSurface,
      DiffLineKind.context => Colors.transparent,
    };
    final effectiveBg = selected
        ? Color.alphaBlend(tokens.diffActiveOverlay, bgColor)
        : highlighted
        ? Color.alphaBlend(tokens.statusInfoSurface, bgColor)
        : bgColor;
    final lineNumber = widget.showOldNumber ? current.oldLine : current.newLine;
    final numColor = switch (current.kind) {
      DiffLineKind.added => tokens.diffAddedMarker,
      DiffLineKind.removed => tokens.diffRemovedMarker,
      DiffLineKind.context => sa.outline,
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
          constraints: BoxConstraints(minHeight: widget.dividerHeight),
          decoration: BoxDecoration(
            color: effectiveBg,
            border: selected
                ? Border(left: BorderSide(color: tokens.textPrimary, width: 2))
                : highlighted
                ? Border(left: BorderSide(color: tokens.statusInfo, width: 2))
                : null,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              SizedBox(
                width: 44,
                height: widget.dividerHeight,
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
                        left: 0,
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
              Container(
                width: 1,
                height: widget.dividerHeight,
                color: sa.outlineVariant,
              ),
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
                      strutStyle: StrutStyle.fromTextStyle(
                        baseStyle,
                        forceStrutHeight: true,
                      ),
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
    return FocusableInteractiveControl(
      semanticLabel: '添加行内评审意见',
      onTap: onTap,
      borderRadius: BorderRadius.circular(AppVisualTokens.radius2xs),
      child: AppTooltip(
        message: '添加行内评审意见',
        excludeFromSemantics: true,
        child: Container(
          width: 16,
          height: 16,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: tokens.actionBg,
            borderRadius: BorderRadius.circular(AppVisualTokens.radius2xs),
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
              SaButton.custom(
                variant: SaButtonVariant.outline,
                size: SaButtonSize.xs,
                mainAxisSize: MainAxisSize.min,
                onPressed: onAction,
                child: Text(actionLabel!),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _HoverRowSurface extends StatefulWidget {
  final BorderRadius borderRadius;
  final Color hoverColor;
  final EdgeInsetsGeometry padding;
  final Widget child;

  const _HoverRowSurface({
    required this.borderRadius,
    required this.hoverColor,
    required this.padding,
    required this.child,
  });

  @override
  State<_HoverRowSurface> createState() => _HoverRowSurfaceState();
}

class _HoverRowSurfaceState extends State<_HoverRowSurface> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      opaque: false,
      onEnter: (_) {
        if (!_hovered && mounted) setState(() => _hovered = true);
      },
      onExit: (_) {
        if (_hovered && mounted) setState(() => _hovered = false);
      },
      child: Container(
        padding: widget.padding,
        decoration: BoxDecoration(
          color: _hovered ? widget.hoverColor : Colors.transparent,
          borderRadius: widget.borderRadius,
        ),
        child: widget.child,
      ),
    );
  }
}
