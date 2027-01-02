import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_theme.dart';

import 'package:material_ui/material_ui.dart';
import 'package:superagent_ui/superagent_ui.dart';

import '../../../core/models/fs_models.dart';
import '../../../core/models/governance_models.dart';
import '../../../core/platform/external_editor.dart';
import '../../../core/platform/shortcut_platform.dart';
import '../../../core/platform/system_fonts.dart';
import '../../connect/state/connection_bloc.dart';
import '../state/file_browser_cubit.dart';
import '../../shell/state/right_dock_cubit.dart';
import '../../../core/widgets/accessible_interactive_viewer.dart';
import '../../../core/widgets/accessible_popover.dart';
import '../../../core/widgets/action_feedback.dart';
import '../../../core/widgets/animated_disclosure.dart';
import '../../../core/widgets/app_dialog.dart';
import '../../../core/widgets/app_icon_button.dart';
import '../../../core/widgets/dock_guardrails.dart';
import '../../../core/widgets/focusable_interactive_control.dart';
import '../../../core/widgets/layout_primitives.dart';
import '../../../core/widgets/search_result_status.dart';
import '../../../core/widgets/uniform_selection_area.dart';
import '../../../core/widgets/markdown_message_body.dart';
import '../../../core/widgets/quote_intent_scope.dart';
import '../../../core/widgets/web_context_menu_scope.dart';
import 'code_syntax_highlighter.dart';
import 'file_type_icon.dart';
import '../../../core/theme/app_visual_tokens.dart';

/// M2 File Browser tab: directory tree + file preview / inline text editor
/// inside the Right Dock. Delegates all FS RPC calls through [FileBrowserCubit].
class FileBrowserTab extends StatefulWidget {
  final RightPanelTab tab;
  final String? monoFontFamily;
  final double monoFontSize;
  final bool isAdmin;
  final bool isLoopbackHub;
  final List<ProjectView> projects;
  final void Function(String path, {String? projectName})? onInsertFileMention;
  final void Function(
    String selectedText, {
    required String filePath,
    String? projectName,
  })?
  onQuoteFromFile;
  final void Function(String cwd, String? projectName)? onOpenTerminalAtPath;
  final ExternalEditorPort externalEditor;
  @visibleForTesting
  final Duration? autoSaveDebounceDuration;
  @visibleForTesting
  final VoidCallback? onTabBuild;
  @visibleForTesting
  final VoidCallback? onTreePaneBuild;
  @visibleForTesting
  final VoidCallback? onDirRowBuild;

  const FileBrowserTab({
    super.key,
    required this.tab,
    this.monoFontFamily,
    this.monoFontSize = defaultMonoFontSize,
    this.isAdmin = false,
    this.isLoopbackHub = false,
    this.projects = const [],
    this.onInsertFileMention,
    this.onQuoteFromFile,
    this.onOpenTerminalAtPath,
    this.externalEditor = const PlatformExternalEditorPort(),
    @visibleForTesting this.autoSaveDebounceDuration,
    @visibleForTesting this.onTabBuild,
    @visibleForTesting this.onTreePaneBuild,
    @visibleForTesting this.onDirRowBuild,
  });

  @override
  State<FileBrowserTab> createState() => _FileBrowserTabState();
}

class _FileBrowserTabState extends State<FileBrowserTab> {
  bool _markdownRendered = true;
  bool _wrap = true;
  final ScrollController _codeScrollController = ScrollController();
  final GlobalKey _highlightedLineKey = GlobalKey();
  int _scrollRequestSeq = 0;
  final Map<int, BuildContext> _mountedCodeLines = <int, BuildContext>{};
  String? _cachedLinesSource;
  List<String> _cachedLines = const [];

  List<String> _linesFor(String content) {
    if (!identical(_cachedLinesSource, content) &&
        _cachedLinesSource != content) {
      _cachedLinesSource = content;
      _cachedLines = content.split('\n');
    }
    return _cachedLines;
  }

  final TextEditingController _searchController = TextEditingController();
  final ValueNotifier<bool> _hasSearchQueryNotifier = ValueNotifier<bool>(
    false,
  );
  final TextEditingController _editorController = TextEditingController();
  final ValueNotifier<int> _editorLineCount = ValueNotifier<int>(1);
  String _lastEditorText = '';
  final FocusNode _editorFocusNode = FocusNode();
  final ScrollController _editorScrollController = ScrollController();
  final ScrollController _gutterScrollController = ScrollController();
  String _lastSearchText = '';
  bool _unsavedDialogOpen = false;
  (String, int)? _pendingPreviewRequest;
  (String, int)? _declinedPreviewRequest;
  String? _pendingRootNavigation;

  String? _cachedTreeDir;
  Map<String, FsListingView>? _cachedTreeListings;
  Set<String>? _cachedTreeLoadingDirs;
  Map<String, FileBrowserError>? _cachedTreeDirErrors;
  Set<String>? _cachedTreeExpanded;
  List<_TreeRowItem> _cachedTreeRows = const [];
  Map<Key, int> _cachedTreeRowIndexByKey = const {};

  void _syncHasSearchQuery() {
    final hasQuery = _hasSearchQuery;
    if (_hasSearchQueryNotifier.value != hasQuery) {
      _hasSearchQueryNotifier.value = hasQuery;
    }
  }

  void _handleEditorTextChanged() {
    final text = _editorController.text;
    if (text == _lastEditorText) return;
    _lastEditorText = text;
    var lineCount = 1;
    for (var i = 0; i < text.length; i++) {
      if (text.codeUnitAt(i) == 0x0A) {
        lineCount++;
      }
    }
    if (_editorLineCount.value != lineCount) {
      _editorLineCount.value = lineCount;
    }
  }

  void _syncGutterScroll() {
    if (!_editorScrollController.hasClients ||
        !_gutterScrollController.hasClients) {
      return;
    }
    final target = _editorScrollController.offset.clamp(
      _gutterScrollController.position.minScrollExtent,
      _gutterScrollController.position.maxScrollExtent,
    );
    if ((_gutterScrollController.offset - target).abs() > 0.5) {
      _gutterScrollController.jumpTo(target);
    }
  }

  bool get _hasSearchQuery => _searchController.text.trim().isNotEmpty;

  void _clearSearchField({bool notifyCubit = false}) {
    _lastSearchText = '';
    _searchController.clear();
    if (notifyCubit) {
      _cubit.setSearchQuery('');
    }
  }

  late final FileBrowserCubit _cubit;

  List<ProjectView> get _localProjects => widget.projects
      .where((p) => p.isLocal && (p.path?.trim().isNotEmpty ?? false))
      .toList();

  @override
  void initState() {
    super.initState();
    _searchController.addListener(_syncHasSearchQuery);
    _editorController.addListener(_handleEditorTextChanged);
    _editorScrollController.addListener(_syncGutterScroll);
    _cubit = FileBrowserCubit(
      sessionPort: context.read<ConnectionBloc>(),
      autoSaveDebounceDuration:
          widget.autoSaveDebounceDuration ?? const Duration(milliseconds: 1200),
    );
    final initialPreview = widget.tab.previewFilePath?.trim();
    if (initialPreview != null &&
        initialPreview.isNotEmpty &&
        widget.tab.highlightStartLine != null) {
      _markdownRendered = false;
    }
    _cubit.initialize(
      initialRoot: widget.tab.rootPath,
      isAdmin: _isAdmin,
      localProjects: _localProjects,
      initialPreviewPath: initialPreview,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncTabMeta());
  }

  @override
  void didUpdateWidget(covariant FileBrowserTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nextPreview = widget.tab.previewFilePath?.trim();
    final seqChanged = widget.tab.openSeq != oldWidget.tab.openSeq;
    final rootChanged =
        widget.tab.rootPath != oldWidget.tab.rootPath &&
        (widget.tab.rootPath?.trim().isNotEmpty ?? false) &&
        widget.tab.rootPath!.trim() != _cubit.state.currentDir;
    if (rootChanged && nextPreview == null) {
      final nextDir = widget.tab.rootPath!.trim();
      if (_pendingRootNavigation == nextDir) return;
      _pendingRootNavigation = nextDir;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _pendingRootNavigation != nextDir) return;
        unawaited(
          _navigateTo(
            nextDir,
            fromRootSelector: true,
            onConfirmed: () {
              _scrollRequestSeq++;
              _mountedCodeLines.clear();
            },
            onDeclined: _syncTabMeta,
          ).whenComplete(() {
            if (_pendingRootNavigation == nextDir) {
              _pendingRootNavigation = null;
            }
          }),
        );
      });
      return;
    }
    final currentSelected = _cubit.state.selectedFilePath;
    if (nextPreview != null &&
        nextPreview.isNotEmpty &&
        (nextPreview != currentSelected || seqChanged)) {
      final request = (nextPreview, widget.tab.openSeq);
      if (request == _pendingPreviewRequest ||
          request == _declinedPreviewRequest) {
        return;
      }
      if (nextPreview != currentSelected) {
        void applyPreviewSideEffects() {
          if (_cubit.state.narrowViewingSearch) {
            _cubit.exitNarrowSearch();
          }
          if (widget.tab.highlightStartLine != null && _markdownRendered) {
            setState(() => _markdownRendered = false);
          }
        }

        if (_cubit.state.isDirty) {
          _pendingPreviewRequest = request;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted || _pendingPreviewRequest != request) return;
            unawaited(
              _openPreview(
                nextPreview,
                onConfirmed: applyPreviewSideEffects,
                onDeclined: () {
                  _declinedPreviewRequest = request;
                  _syncTabMeta();
                },
              ).whenComplete(() {
                if (_pendingPreviewRequest == request) {
                  _pendingPreviewRequest = null;
                }
              }),
            );
          });
        } else {
          _declinedPreviewRequest = null;
          unawaited(
            _openPreview(nextPreview, onConfirmed: applyPreviewSideEffects),
          );
        }
      } else {
        if (_cubit.state.narrowViewingSearch) {
          _cubit.exitNarrowSearch();
        }
        if (widget.tab.highlightStartLine != null && _markdownRendered) {
          setState(() => _markdownRendered = false);
        }
        _scheduleScrollToHighlight();
      }
    }
  }

  @override
  void dispose() {
    _scrollRequestSeq++;
    _mountedCodeLines.clear();
    _searchController.removeListener(_syncHasSearchQuery);
    _editorController.removeListener(_handleEditorTextChanged);
    _editorScrollController.removeListener(_syncGutterScroll);
    _searchController.dispose();
    _hasSearchQueryNotifier.dispose();
    _editorController.dispose();
    _editorLineCount.dispose();
    _editorFocusNode.dispose();
    _editorScrollController.dispose();
    _gutterScrollController.dispose();
    _codeScrollController.dispose();
    unawaited(_cubit.close());
    super.dispose();
  }

  void _scheduleScrollToHighlight() {
    final start = widget.tab.highlightStartLine;
    if (start == null || start < 1) return;
    final seq = ++_scrollRequestSeq;
    final targetIndex = start - 1;
    final fallbackHeight = widget.monoFontSize * 1.45;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _runScrollToLineStep(
        targetIndex: targetIndex,
        seq: seq,
        attempt: 0,
        fallbackLineHeight: fallbackHeight,
      );
    });
  }

  void _runScrollToLineStep({
    required int targetIndex,
    required int seq,
    required int attempt,
    required double fallbackLineHeight,
  }) {
    if (!mounted ||
        seq != _scrollRequestSeq ||
        !_codeScrollController.hasClients) {
      return;
    }
    final content = _cubit.state.preview?.content;
    if (content == null) return;
    final lineCount = _linesFor(content).length;
    if (lineCount == 0) return;
    final clampedTarget = targetIndex.clamp(0, lineCount - 1);

    final targetCtx =
        _highlightedLineKey.currentContext ?? _mountedCodeLines[clampedTarget];
    if (targetCtx != null && targetCtx.mounted) {
      Scrollable.ensureVisible(
        targetCtx,
        alignment: 0.25,
        duration: Duration.zero,
      );
      return;
    }

    const maxAttempts = 12;
    if (attempt >= maxAttempts) return;

    final pos = _codeScrollController.position;
    final viewportObj = pos.context.storageContext.findRenderObject();
    final viewportBox = viewportObj is RenderBox && viewportObj.hasSize
        ? viewportObj
        : null;
    final desiredY = viewportBox != null
        ? viewportBox.localToGlobal(Offset.zero).dy +
              viewportBox.size.height * 0.25
        : 0.0;

    var totalHeight = 0.0;
    var measuredCount = 0;
    int? anchorIdx;
    var bestDist = double.infinity;
    var maxMountedIdx = -1;

    for (final entry in _mountedCodeLines.entries) {
      final ctx = entry.value;
      if (!ctx.mounted) continue;
      final ro = ctx.findRenderObject();
      if (ro is! RenderBox || !ro.hasSize || !ro.attached) continue;
      totalHeight += ro.size.height;
      measuredCount++;
      if (entry.key > maxMountedIdx) maxMountedIdx = entry.key;
      if (viewportBox != null) {
        final dy = ro.localToGlobal(Offset.zero).dy;
        final dist = (dy - desiredY).abs();
        if (dist < bestDist) {
          bestDist = dist;
          anchorIdx = entry.key;
        }
      } else if (anchorIdx == null || entry.key < anchorIdx) {
        anchorIdx = entry.key;
      }
    }

    final measuredAvgHeight = measuredCount > 0
        ? (totalHeight / measuredCount).clamp(8.0, 2000.0)
        : fallbackLineHeight;

    double nextOffset;
    if (anchorIdx == null) {
      nextOffset = ((clampedTarget - 3) * measuredAvgHeight).clamp(
        0.0,
        pos.maxScrollExtent,
      );
    } else {
      final deltaLines = clampedTarget - anchorIdx;
      final rawNext = pos.pixels + deltaLines * measuredAvgHeight;
      nextOffset = rawNext.clamp(0.0, pos.maxScrollExtent);
      if (deltaLines > 0 &&
          (nextOffset - pos.pixels).abs() < 1.0 &&
          maxMountedIdx < clampedTarget) {
        // Variable-height RenderSliverList estimates maxScrollExtent from
        // laid-out children; step past the stale estimate so it expands.
        nextOffset = math.min(
          rawNext,
          pos.maxScrollExtent + pos.viewportDimension * 2,
        );
      }
      if ((nextOffset - pos.pixels).abs() < 0.5) return;
    }

    _codeScrollController.jumpTo(nextOffset);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _runScrollToLineStep(
        targetIndex: clampedTarget,
        seq: seq,
        attempt: attempt + 1,
        fallbackLineHeight: measuredAvgHeight,
      );
    });
  }

  // ---------- cubit delegation helpers ----------

  Future<bool> _confirmUnsavedAction(FutureOr<void> Function() action) async {
    if (!_cubit.state.isDirty) {
      await action();
      return true;
    }
    if (_unsavedDialogOpen) return false;
    _unsavedDialogOpen = true;
    _UnsavedChoice? choice;
    try {
      choice = await showAppDialog<_UnsavedChoice>(
        context: context,
        barrierDismissible: true,
        builder: (dialogContext) => SaDialog.custom(
          constraints: responsiveDialogConstraints(
            dialogContext,
            minWidth: 320,
            maxWidth: 440,
            maxHeight: 420,
          ),
          semanticLabel: '存在未保存的更改',
          namesRoute: true,
          child: _UnsavedChangesDialogBody(
            fileName: _basename(_cubit.state.selectedFilePath ?? ''),
          ),
        ),
      );
    } finally {
      _unsavedDialogOpen = false;
    }
    if (!mounted || choice == null || choice == _UnsavedChoice.cancel) {
      return false;
    }
    if (choice == _UnsavedChoice.save) {
      final saved = await _cubit.saveDraft();
      if (!saved || !mounted) return false;
    } else if (choice == _UnsavedChoice.discard) {
      _cubit.cancelEdit();
    }
    await action();
    return true;
  }

  Future<void> _openPreview(
    String path, {
    bool force = false,
    VoidCallback? onConfirmed,
    VoidCallback? onDeclined,
  }) async {
    final state = _cubit.state;
    if (!force &&
        !state.previewLoading &&
        state.selectedFilePath == path &&
        state.preview != null &&
        state.previewError == null) {
      if (state.narrowViewingSearch) {
        _cubit.exitNarrowSearch();
      }
      return;
    }
    final confirmed = await _confirmUnsavedAction(() async {
      onConfirmed?.call();
      _scrollRequestSeq++;
      _mountedCodeLines.clear();
      await _cubit.loadPreview(path, force: force);
    });
    if (!confirmed && mounted) {
      onDeclined?.call();
    }
  }

  void _closePreview() {
    unawaited(_confirmUnsavedAction(() => _cubit.closePreview()));
  }

  void _enterEditMode() {
    final preview = _cubit.state.preview;
    if (!_cubit.state.canEdit || preview == null) return;
    _editorController.value = TextEditingValue(
      text: preview.content ?? '',
      selection: const TextSelection.collapsed(offset: 0),
    );
    _cubit.enterEditMode();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _editorFocusNode.requestFocus();
    });
  }

  Future<void> _saveEdit({bool force = false}) async {
    final ok = await _cubit.saveDraft(force: force);
    if (ok && mounted) {
      final nextDraft = _cubit.state.draftContent;
      if (nextDraft != null && _editorController.text != nextDraft) {
        _editorController.text = nextDraft;
      }
      ActionToastScope.maybeOf(context)?.showInfo('已保存');
    }
  }

  void _cancelEdit() {
    unawaited(_confirmUnsavedAction(() => _cubit.cancelEdit()));
  }

  Future<void> _reloadFromDisk() async {
    final preview = await _cubit.reloadFromDisk();
    if (preview != null && mounted) {
      _editorController.text = preview.content ?? '';
      ActionToastScope.maybeOf(context)?.showInfo('已从磁盘重新加载');
    }
  }

  Future<void> _openInExternalEditor(String path) async {
    final ok = await widget.externalEditor.openInIde(path);
    if (!ok && mounted) {
      ActionToastScope.maybeOf(context)?.showError('无法在外部编辑器中打开该文件');
    }
  }

  Future<void> _revealInFileManager(String path) async {
    final ok = await widget.externalEditor.revealInFileManager(path);
    if (!ok && mounted) {
      ActionToastScope.maybeOf(context)?.showError('无法在文件管理器中显示该文件');
    }
  }

  String _revealInFileManagerLabel(BuildContext context) {
    return isMacOsShortcutPlatform(context) ? '在 Finder 中显示' : '在文件管理器中显示';
  }

  ProjectView? _projectForPath(String path) =>
      FileBrowserCubit.projectForPath(path, _localProjects);

  Future<void> _navigateTo(
    String dir, {
    bool fromRootSelector = false,
    VoidCallback? onConfirmed,
    VoidCallback? onDeclined,
  }) async {
    if (!fromRootSelector &&
        !FileBrowserCubit.isPathWithinBoundary(
          dir,
          _cubit.state.rootBoundary,
        )) {
      return;
    }
    final confirmed = await _confirmUnsavedAction(() {
      onConfirmed?.call();
      _clearSearchField();
      _cubit.navigateTo(
        dir,
        fromRootSelector: fromRootSelector,
        localProjects: _localProjects,
      );
    });
    if (!confirmed && mounted) {
      onDeclined?.call();
    }
  }

  void _syncTabMeta() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final cubit = context.read<RightDockCubit?>();
      if (cubit == null) return;
      final state = _cubit.state;
      final dir = state.currentDir;
      final projectName = dir == null ? null : _projectForPath(dir)?.name;
      cubit.updateTab(
        widget.tab.id,
        rootPath: dir,
        projectName: projectName,
        previewFilePath: state.selectedFilePath,
        clearPreviewFilePath: state.selectedFilePath == null,
      );
    });
  }

  // ---------- helpers ----------

  String _basename(String path) {
    final trimmed = path.endsWith('/') && path.length > 1
        ? path.substring(0, path.length - 1)
        : path;
    final idx = trimmed.lastIndexOf('/');
    return idx >= 0 ? trimmed.substring(idx + 1) : trimmed;
  }

  List<String> _breadcrumbSegments(String dir, String? boundary) {
    final parts = dir.split('/').where((s) => s.isNotEmpty).toList();
    final segs = <String>['/'];
    var acc = '';
    for (final part in parts) {
      acc = '$acc/$part';
      segs.add(acc);
    }
    // Every user — admin included — gets breadcrumbs rooted at the explicit
    // boundary. Anything above it is not merely hidden; `_navigateTo` refuses
    // it as well.
    if (boundary != null && boundary.isNotEmpty && boundary != '/') {
      final clamped = segs
          .where((seg) => seg == boundary || seg.startsWith('$boundary/'))
          .toList();
      return clamped.isEmpty ? [dir] : clamped;
    }
    return segs;
  }

  bool get _isAdmin => widget.isAdmin;

  /// External editor / OS file manager launch only makes sense on desktop when
  /// connected to a local loopback Hub whose paths match the local filesystem.
  bool get _canLaunchLocalExternalApps =>
      widget.externalEditor.isSupported && widget.isLoopbackHub;

  // ---------- build ----------

  bool _shouldRebuildNavBar(FileBrowserState prev, FileBrowserState curr) {
    return prev.currentDir != curr.currentDir ||
        prev.effectiveParent != curr.effectiveParent ||
        prev.showHidden != curr.showHidden ||
        prev.rootBoundary != curr.rootBoundary ||
        prev.browsingHome != curr.browsingHome;
  }

  bool _shouldRebuildDirectoryOrSearch(
    FileBrowserState prev,
    FileBrowserState curr,
  ) {
    return prev.currentDir != curr.currentDir ||
        prev.listings != curr.listings ||
        prev.loadingDirs != curr.loadingDirs ||
        prev.dirErrors != curr.dirErrors ||
        prev.expanded != curr.expanded ||
        prev.rootBoundary != curr.rootBoundary ||
        prev.searchResults != curr.searchResults ||
        prev.searching != curr.searching ||
        prev.searchError != curr.searchError ||
        prev.narrowViewingSearch != curr.narrowViewingSearch;
  }

  bool _shouldRebuildPreviewPane(FileBrowserState prev, FileBrowserState curr) {
    return prev.selectedFilePath != curr.selectedFilePath ||
        prev.preview != curr.preview ||
        prev.previewLoading != curr.previewLoading ||
        prev.previewError != curr.previewError ||
        prev.isEditing != curr.isEditing ||
        prev.isDirty != curr.isDirty ||
        prev.autoSaveEnabled != curr.autoSaveEnabled ||
        prev.saving != curr.saving ||
        prev.hasConflict != curr.hasConflict ||
        prev.saveError != curr.saveError;
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    return BlocListener<FileBrowserCubit, FileBrowserState>(
      bloc: _cubit,
      listenWhen: (prev, curr) =>
          prev.currentDir != curr.currentDir ||
          prev.selectedFilePath != curr.selectedFilePath ||
          prev.preview != curr.preview ||
          (prev.previewLoading && !curr.previewLoading),
      listener: (context, state) {
        _syncTabMeta();
        if (!state.previewLoading && state.preview != null) {
          _scheduleScrollToHighlight();
        }
      },
      child: BlocSelector<FileBrowserCubit, FileBrowserState, bool>(
        bloc: _cubit,
        selector: (state) => state.currentDir == null,
        builder: (context, isEmpty) {
          if (isEmpty) {
            widget.onTabBuild?.call();
            return _buildEmptyState(theme);
          }
          return Material(
            type: MaterialType.transparency,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                BlocBuilder<FileBrowserCubit, FileBrowserState>(
                  bloc: _cubit,
                  buildWhen: _shouldRebuildNavBar,
                  builder: (context, state) => _buildNavBar(theme, state),
                ),
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final wide = constraints.maxWidth >= 540;
                      if (wide) {
                        return Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            SizedBox(
                              width: 210,
                              child: ValueListenableBuilder<bool>(
                                valueListenable: _hasSearchQueryNotifier,
                                builder: (context, hasSearchQuery, _) {
                                  return BlocBuilder<
                                    FileBrowserCubit,
                                    FileBrowserState
                                  >(
                                    bloc: _cubit,
                                    buildWhen: _shouldRebuildDirectoryOrSearch,
                                    builder: (context, state) => hasSearchQuery
                                        ? _buildSearchResults(theme, state)
                                        : _buildTreePane(theme, state),
                                  );
                                },
                              ),
                            ),
                            VerticalDivider(
                              width: 1,
                              thickness: 1,
                              color: context.visualTokens.hairline,
                            ),
                            Expanded(
                              child:
                                  BlocBuilder<
                                    FileBrowserCubit,
                                    FileBrowserState
                                  >(
                                    bloc: _cubit,
                                    buildWhen: _shouldRebuildPreviewPane,
                                    builder: (context, state) {
                                      widget.onTabBuild?.call();
                                      return _buildPreviewPane(theme, state);
                                    },
                                  ),
                            ),
                          ],
                        );
                      }
                      // Narrow: drill-down.
                      return ValueListenableBuilder<bool>(
                        valueListenable: _hasSearchQueryNotifier,
                        builder: (context, hasSearchQuery, _) {
                          return BlocSelector<
                            FileBrowserCubit,
                            FileBrowserState,
                            ({bool narrowViewingSearch, bool hasSelectedFile})
                          >(
                            bloc: _cubit,
                            selector: (state) => (
                              narrowViewingSearch: state.narrowViewingSearch,
                              hasSelectedFile: state.selectedFilePath != null,
                            ),
                            builder: (context, mode) {
                              if (mode.narrowViewingSearch && hasSearchQuery) {
                                return BlocBuilder<
                                  FileBrowserCubit,
                                  FileBrowserState
                                >(
                                  key: const ValueKey('narrow.search'),
                                  bloc: _cubit,
                                  buildWhen: _shouldRebuildDirectoryOrSearch,
                                  builder: (context, state) =>
                                      _buildSearchResults(theme, state),
                                );
                              }
                              if (mode.hasSelectedFile) {
                                return BlocBuilder<
                                  FileBrowserCubit,
                                  FileBrowserState
                                >(
                                  key: const ValueKey('narrow.preview'),
                                  bloc: _cubit,
                                  buildWhen: _shouldRebuildPreviewPane,
                                  builder: (context, state) {
                                    widget.onTabBuild?.call();
                                    return _buildPreviewPane(
                                      theme,
                                      state,
                                      showBackButton: true,
                                    );
                                  },
                                );
                              }
                              return BlocBuilder<
                                FileBrowserCubit,
                                FileBrowserState
                              >(
                                key: const ValueKey('narrow.list'),
                                bloc: _cubit,
                                buildWhen: _shouldRebuildDirectoryOrSearch,
                                builder: (context, state) => hasSearchQuery
                                    ? _buildSearchResults(theme, state)
                                    : _buildDrillDownList(theme, state),
                              );
                            },
                          );
                        },
                      );
                    },
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildEmptyState(AppThemeData theme) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              LucideIcons.folderX,
              size: 32,
              color: theme.colors.mutedForeground,
            ),
            const SizedBox(height: 12),
            Text(
              _isAdmin
                  ? '尚未选择目录，请从上方选择项目或主目录。'
                  : '尚未配置本地项目。请在「设置 → 项目」中添加本地项目后，即可在此浏览项目文件。',
              textAlign: TextAlign.center,
              style: theme.typography.body.sm.copyWith(
                color: theme.colors.mutedForeground,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildNavBar(AppThemeData theme, FileBrowserState state) {
    final dir = state.currentDir!;
    final tokens = context.visualTokens;
    final effectiveParent = state.effectiveParent;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 10, 8),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: tokens.hairline)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              _buildRootSelector(theme, state),
              const Spacer(),
              _iconButton(
                key: const Key('shell.fileBrowser.toggleHidden'),
                semanticLabel: state.showHidden ? '隐藏隐藏文件' : '显示隐藏文件',
                icon: state.showHidden ? LucideIcons.eye : LucideIcons.eyeOff,
                onTap: () => unawaited(_cubit.setShowHidden(!state.showHidden)),
              ),
              const SizedBox(width: 2),
              _iconButton(
                key: const Key('shell.fileBrowser.refresh'),
                semanticLabel: '刷新',
                icon: LucideIcons.refreshCw,
                onTap: () =>
                    unawaited(_confirmUnsavedAction(() => _cubit.reloadAll())),
              ),
              if (_isAdmin && widget.onOpenTerminalAtPath != null) ...[
                const SizedBox(width: 2),
                Builder(
                  builder: (context) {
                    final dock = context.watch<RightDockCubit>().state;
                    final canAdd = dock.canAddTerminalTab;
                    return _iconButton(
                      key: const Key('shell.fileBrowser.openTerminal'),
                      semanticLabel: canAdd ? '在此目录打开终端' : '已达终端上限 (4)',
                      icon: LucideIcons.terminal,
                      onTap: canAdd
                          ? () {
                              final dirNow = _cubit.state.currentDir;
                              if (dirNow == null) return;
                              widget.onOpenTerminalAtPath?.call(
                                dirNow,
                                _projectForPath(dirNow)?.name,
                              );
                            }
                          : null,
                    );
                  },
                ),
              ],
            ],
          ),
          const SizedBox(height: 8),
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: _searchController,
            builder: (context, value, _) {
              return Semantics(
                label: '搜索文件名',
                child: SaTextField(
                  key: const Key('shell.fileBrowser.searchField'),
                  controller: _searchController,
                  onChanged: (v) {
                    if (v == _lastSearchText) return;
                    _lastSearchText = v;
                    _cubit.setSearchQuery(v);
                  },
                  hint: '搜索文件名…',
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  leading: Icon(
                    LucideIcons.search,
                    size: 13,
                    color: theme.colors.mutedForeground,
                  ),
                  trailing: value.text.isNotEmpty
                      ? AppIconButton.compact(
                          key: const Key('shell.fileBrowser.clearSearch'),
                          semanticLabel: '清除搜索词',
                          borderRadius: BorderRadius.circular(
                            AppVisualTokens.radiusXs,
                          ),
                          padding: const EdgeInsets.all(4),
                          onPress: () {
                            _clearSearchField(notifyCubit: true);
                          },
                          child: Icon(
                            LucideIcons.x,
                            size: 13,
                            color: theme.colors.mutedForeground,
                          ),
                        )
                      : null,
                ),
              );
            },
          ),
          const SizedBox(height: 6),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              key: const Key('shell.fileBrowser.breadcrumb'),
              children: [
                for (final seg in _breadcrumbSegments(
                  dir,
                  state.rootBoundary,
                )) ...[
                  if (seg != '/') _separator(theme),
                  CompactInteractiveChip(
                    enabled: seg != dir,
                    onTap: seg == dir ? null : () => _navigateTo(seg),
                    borderRadius: BorderRadius.circular(
                      AppVisualTokens.radius2xs,
                    ),
                    semanticLabel: seg == '/' ? '根目录' : _basename(seg),
                    builder: (context, hovered, _) => Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 3,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: hovered
                            ? context.visualTokens.hover
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(
                          AppVisualTokens.radius2xs,
                        ),
                      ),
                      child: Text(
                        seg == '/' ? '/' : _basename(seg),
                        style: theme.typography.body.xs.copyWith(
                          color: seg == dir
                              ? theme.colors.foreground
                              : theme.colors.primary,
                          fontWeight: seg == dir
                              ? FontWeight.w600
                              : FontWeight.w400,
                        ),
                      ),
                    ),
                  ),
                ],
                if (effectiveParent != null) ...[
                  _separator(theme),
                  AppIconButton.compact(
                    key: const Key('shell.fileBrowser.parentDir'),
                    semanticLabel: '返回上一级',
                    borderRadius: BorderRadius.circular(
                      AppVisualTokens.radius2xs,
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 3,
                      vertical: 2,
                    ),
                    onPress: () => _navigateTo(effectiveParent),
                    child: Icon(
                      LucideIcons.cornerLeftUp,
                      size: 12,
                      color: theme.colors.mutedForeground,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _separator(AppThemeData theme) => Text(
    '/',
    style: theme.typography.body.xs.copyWith(
      color: theme.colors.mutedForeground,
    ),
  );

  Widget _buildRootSelector(AppThemeData theme, FileBrowserState state) {
    final dir = state.currentDir!;
    String label = _basename(dir);
    String? activeRoot;
    for (final p in _localProjects) {
      final root = p.path?.trim() ?? '';
      if (root.isNotEmpty && (dir == root || dir.startsWith('$root/'))) {
        label = p.name;
        activeRoot = root;
        break;
      }
    }
    final trigger = Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
      decoration: BoxDecoration(
        border: Border.all(color: context.visualTokens.borderSubtle),
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(LucideIcons.folderGit2, size: 12, color: theme.colors.primary),
          const SizedBox(width: 4),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 110),
            child: Text(
              label,
              overflow: TextOverflow.ellipsis,
              style: theme.typography.body.xs.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          Icon(
            LucideIcons.chevronsUpDown,
            size: 11,
            color: theme.colors.mutedForeground,
          ),
        ],
      ),
    );
    return AccessiblePopoverMenu(
      key: const Key('shell.fileBrowser.rootSelector'),
      alignEnd: false,
      popupGap: 4,
      triggerBuilder: (context, expanded, triggerFocusNode, toggle) =>
          CompactInteractiveChip(
            focusNode: triggerFocusNode,
            expanded: expanded,
            onTap: toggle,
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
            semanticLabel: '切换根目录：$label',
            child: trigger,
          ),
      entriesBuilder: (menuContext) => <SaMenuEntry>[
        for (final p in _localProjects)
          SaMenuItem(
            key: Key('shell.fileBrowser.root.${p.name}'),
            icon: Icon(
              activeRoot == p.path!.trim()
                  ? LucideIcons.check
                  : LucideIcons.folder,
              size: 13,
            ),
            label: p.name,
            onSelected: () =>
                _navigateTo(p.path!.trim(), fromRootSelector: true),
          ),
        if (_isAdmin)
          SaMenuItem(
            key: const Key('shell.fileBrowser.root.home'),
            icon: Icon(
              state.browsingHome ? LucideIcons.check : LucideIcons.house,
              size: 13,
            ),
            label: '~ 主目录',
            onSelected: () => _navigateTo('~', fromRootSelector: true),
          ),
      ],
    );
  }

  Widget _iconButton({
    Key? key,
    FocusNode? focusNode,
    bool? expanded,
    required String semanticLabel,
    required IconData icon,
    VoidCallback? onTap,
  }) {
    return AppIconButton.compact(
      key: key,
      focusNode: focusNode,
      expanded: expanded,
      semanticLabel: semanticLabel,
      onPress: onTap,
      borderRadius: BorderRadius.circular(AppVisualTokens.radius2xs),
      padding: const EdgeInsets.all(4),
      child: Icon(
        icon,
        size: 14,
        color: onTap == null
            ? AppVisualTokens.disabledOf(context.visualTokens.textSecondary)
            : context.visualTokens.textSecondary,
      ),
    );
  }

  // ---------- tree pane (wide) ----------

  List<_TreeRowItem> _flattenedTreeRows(FileBrowserState state) {
    final dir = state.currentDir;
    if (dir == null) return const [];
    if (_cachedTreeDir == dir &&
        identical(_cachedTreeListings, state.listings) &&
        identical(_cachedTreeLoadingDirs, state.loadingDirs) &&
        identical(_cachedTreeDirErrors, state.dirErrors) &&
        identical(_cachedTreeExpanded, state.expanded)) {
      return _cachedTreeRows;
    }
    final rows = <_TreeRowItem>[];
    _appendFlattenedDirRows(rows, state, dir, 0);
    _cachedTreeDir = dir;
    _cachedTreeListings = state.listings;
    _cachedTreeLoadingDirs = state.loadingDirs;
    _cachedTreeDirErrors = state.dirErrors;
    _cachedTreeExpanded = state.expanded;
    _cachedTreeRows = rows;
    _cachedTreeRowIndexByKey = <Key, int>{
      for (var i = 0; i < rows.length; i++) rows[i].rowKey: i,
    };
    return rows;
  }

  void _appendFlattenedDirRows(
    List<_TreeRowItem> out,
    FileBrowserState state,
    String dir,
    int depth,
  ) {
    if (depth > 8) return;
    final listing = state.listings[dir];
    if (listing == null) {
      if (state.loadingDirs.contains(dir)) {
        out.add(_TreeLoadingRow(dir, depth));
        return;
      }
      final err = state.dirErrors[dir];
      if (err != null) {
        out.add(_TreeErrorRow(dir, err, depth));
        return;
      }
      out.add(_TreePlaceholderLoadingRow(dir, depth));
      return;
    }
    for (final entry in listing.entries) {
      if (entry.isDir) {
        final expanded = state.expanded.contains(entry.path);
        out.add(_TreeDirRow(entry, depth, expanded));
        if (expanded) {
          _appendFlattenedDirRows(out, state, entry.path, depth + 1);
        }
      } else {
        out.add(_TreeFileRow(entry, depth));
      }
    }
    if (listing.entries.isEmpty) {
      out.add(_TreeEmptyDirRow(dir, depth));
    }
    if (listing.truncated) {
      out.add(_TreeTruncatedRow(dir, depth));
    }
  }

  Widget _buildTreePane(AppThemeData theme, FileBrowserState state) {
    widget.onTreePaneBuild?.call();
    final rows = _flattenedTreeRows(state);
    final indexByKey = _cachedTreeRowIndexByKey;
    return ListView.builder(
      key: const Key('shell.fileBrowser.tree'),
      padding: const EdgeInsets.symmetric(vertical: 4),
      itemCount: rows.length,
      findChildIndexCallback: (key) => indexByKey[key],
      itemBuilder: (context, index) => _buildTreeRow(theme, rows[index]),
    );
  }

  Widget _buildTreeRow(AppThemeData theme, _TreeRowItem row) {
    final Widget child;
    switch (row) {
      case _TreeLoadingRow(:final depth):
        child = Padding(
          padding: EdgeInsets.only(left: 8.0 + depth * 12, top: 6, bottom: 6),
          child: SizedBox(
            width: 12,
            height: 12,
            child: CircularProgressIndicator(
              strokeWidth: 1.5,
              color: theme.colors.mutedForeground,
            ),
          ),
        );
      case _TreeErrorRow(:final dir, :final error, :final depth):
        child = Padding(
          padding: EdgeInsets.only(
            left: 8.0 + depth * 12,
            top: 6,
            right: 8,
            bottom: 6,
          ),
          child: _FileBrowserInlineError(
            error: error,
            compact: true,
            retryButtonKey: Key('shell.fileBrowser.retryDir.$dir'),
            onRetry: () => unawaited(_cubit.loadDir(dir, force: true)),
          ),
        );
      case _TreePlaceholderLoadingRow(:final depth):
        child = Padding(
          padding: EdgeInsets.only(left: 8.0 + depth * 12, top: 6),
          child: Text(
            '加载中…',
            style: theme.typography.body.xs.copyWith(
              color: theme.colors.mutedForeground,
            ),
          ),
        );
      case _TreeDirRow(:final entry, :final depth, :final expanded):
        widget.onDirRowBuild?.call();
        child = FocusableInteractiveControl(
          key: Key('shell.fileBrowser.dir.${entry.name}'),
          button: true,
          expanded: expanded,
          semanticLabel: entry.name,
          onTap: () => _cubit.toggleExpand(entry.path),
          builder: (context, hovered, _) => Container(
            color: hovered ? context.visualTokens.hover : null,
            padding: EdgeInsets.only(
              left: 6.0 + depth * 12,
              top: 4,
              bottom: 4,
              right: 6,
            ),
            child: Row(
              children: [
                AnimatedDisclosureChevron(
                  expanded: expanded,
                  size: 11,
                  color: theme.colors.mutedForeground,
                ),
                const SizedBox(width: 2),
                Icon(
                  expanded ? LucideIcons.folderOpen : LucideIcons.folder,
                  size: 13,
                  color: theme.colors.primary,
                ),
                const SizedBox(width: 5),
                Expanded(
                  child: Text(
                    entry.name,
                    overflow: TextOverflow.ellipsis,
                    style: theme.typography.body.xs,
                  ),
                ),
                if (entry.isGit)
                  Icon(
                    LucideIcons.gitBranch,
                    size: 10,
                    color: theme.colors.mutedForeground,
                  ),
              ],
            ),
          ),
        );
      case _TreeFileRow(:final entry, :final depth):
        child = _buildFileRow(entry, depth);
      case _TreeEmptyDirRow(:final depth):
        child = Padding(
          padding: EdgeInsets.only(left: 8.0 + depth * 12, top: 6),
          child: Text(
            '空目录',
            style: theme.typography.body.xs.copyWith(
              color: theme.colors.mutedForeground,
            ),
          ),
        );
      case _TreeTruncatedRow(:final depth):
        child = Padding(
          padding: EdgeInsets.only(left: 8.0 + depth * 12, top: 4, bottom: 4),
          child: Text(
            '条目过多，仅显示前 500 项',
            style: theme.typography.body.xs.copyWith(
              color: theme.colors.mutedForeground,
              fontStyle: FontStyle.italic,
            ),
          ),
        );
    }
    return KeyedSubtree(key: row.rowKey, child: child);
  }

  List<SaMenuEntry> _buildFileActionMenuEntries(FsEntryView entry) {
    return <SaMenuEntry>[
      SaMenuItem(
        key: Key('shell.fileBrowser.contextMenu.mention.${entry.name}'),
        enabled: widget.onInsertFileMention != null,
        icon: const Icon(LucideIcons.atSign, size: 14),
        label: '引用到会话',
        onSelected: () => widget.onInsertFileMention?.call(
          entry.path,
          projectName: _projectForPath(entry.path)?.name,
        ),
      ),
      SaMenuItem(
        key: Key('shell.fileBrowser.contextMenu.copyPath.${entry.name}'),
        icon: const Icon(LucideIcons.copy, size: 14),
        label: '复制路径',
        onSelected: () {
          Clipboard.setData(ClipboardData(text: entry.path));
          ActionToastScope.maybeOf(context)?.showInfo('已复制路径');
        },
      ),
      SaMenuItem(
        key: Key('shell.fileBrowser.contextMenu.copyName.${entry.name}'),
        icon: const Icon(LucideIcons.clipboardCopy, size: 14),
        label: '复制文件名',
        onSelected: () {
          Clipboard.setData(ClipboardData(text: entry.name));
          ActionToastScope.maybeOf(context)?.showInfo('已复制文件名');
        },
      ),
      if (_canLaunchLocalExternalApps &&
          !(_cubit.state.selectedFilePath == entry.path &&
              _cubit.state.previewError?.isPolicyBlocked == true)) ...[
        SaMenuItem(
          key: Key('shell.fileBrowser.contextMenu.openInEditor.${entry.name}'),
          icon: const Icon(LucideIcons.externalLink, size: 14),
          label: '在外部编辑器中打开',
          onSelected: () => unawaited(_openInExternalEditor(entry.path)),
        ),
        SaMenuItem(
          key: Key('shell.fileBrowser.contextMenu.reveal.${entry.name}'),
          icon: const Icon(LucideIcons.folderOpen, size: 14),
          label: _revealInFileManagerLabel(context),
          onSelected: () => unawaited(_revealInFileManager(entry.path)),
        ),
      ],
    ];
  }

  Widget _buildFileRow(FsEntryView entry, int depth) {
    return BlocSelector<FileBrowserCubit, FileBrowserState, bool>(
      bloc: _cubit,
      selector: (state) => state.selectedFilePath == entry.path,
      builder: (context, selected) => _FileBrowserFileRow(
        entry: entry,
        selected: selected,
        iconSize: 13,
        iconGap: 5,
        rowPadding: EdgeInsets.only(
          left: 17.0 + depth * 12,
          top: 4,
          bottom: 4,
          right: 4,
        ),
        onOpen: () => _openPreview(entry.path),
        menuEntriesBuilder: () => _buildFileActionMenuEntries(entry),
      ),
    );
  }

  // ---------- drill-down list (narrow) ----------

  Widget _buildDrillDownList(AppThemeData theme, FileBrowserState state) {
    final dir = state.currentDir!;
    final listing = state.listings[dir];
    final effectiveParent = state.effectiveParent;
    if (_hasSearchQuery) {
      return _buildSearchResults(theme, state);
    }
    if (listing == null) {
      if (state.loadingDirs.contains(dir)) {
        return const Center(child: CircularProgressIndicator(strokeWidth: 2));
      }
      final err = state.dirErrors[dir];
      if (err != null) {
        return _FileBrowserInlineError(
          error: err,
          retryButtonKey: Key('shell.fileBrowser.retryDir.$dir'),
          onRetry: () => unawaited(_cubit.loadDir(dir, force: true)),
        );
      }
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Text(
            '加载中…',
            textAlign: TextAlign.center,
            style: theme.typography.body.sm.copyWith(
              color: theme.colors.mutedForeground,
            ),
          ),
        ),
      );
    }
    final hasParent = effectiveParent != null;
    final entries = listing.entries;
    final entryCount = entries.length;
    final hasEmpty = entryCount == 0;
    final hasTruncated = listing.truncated;
    final itemCount =
        (hasParent ? 1 : 0) +
        entryCount +
        (hasEmpty ? 1 : 0) +
        (hasTruncated ? 1 : 0);
    final indexByKey = <Key, int>{};
    var keyIndex = 0;
    if (hasParent) {
      indexByKey[const ValueKey<String>('list-row:parent')] = keyIndex++;
    }
    for (final entry in entries) {
      indexByKey[ValueKey<String>(
            entry.isDir
                ? 'list-row:dir:${entry.path}'
                : 'list-row:file:${entry.path}',
          )] =
          keyIndex++;
    }
    if (hasEmpty) {
      indexByKey[ValueKey<String>('list-row:empty:$dir')] = keyIndex++;
    }
    if (hasTruncated) {
      indexByKey[ValueKey<String>('list-row:truncated:$dir')] = keyIndex++;
    }

    return ListView.builder(
      key: const Key('shell.fileBrowser.list'),
      itemCount: itemCount,
      findChildIndexCallback: (key) => indexByKey[key],
      itemBuilder: (context, index) {
        var cursor = index;
        if (hasParent) {
          if (cursor == 0) {
            return KeyedSubtree(
              key: const ValueKey<String>('list-row:parent'),
              child: FocusableInteractiveControl(
                key: const Key('shell.fileBrowser.parentRow'),
                button: true,
                semanticLabel: '返回上一级目录',
                onTap: () => _navigateTo(effectiveParent),
                builder: (context, hovered, _) => Container(
                  color: hovered ? context.visualTokens.hover : null,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 7,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        LucideIcons.cornerLeftUp,
                        size: 13,
                        color: theme.colors.mutedForeground,
                      ),
                      const SizedBox(width: 6),
                      Text('.. 上一级', style: theme.typography.body.xs),
                    ],
                  ),
                ),
              ),
            );
          }
          cursor--;
        }
        if (cursor < entryCount) {
          final entry = entries[cursor];
          if (entry.isDir) {
            return KeyedSubtree(
              key: ValueKey<String>('list-row:dir:${entry.path}'),
              child: FocusableInteractiveControl(
                key: Key('shell.fileBrowser.dir.${entry.name}'),
                button: true,
                semanticLabel: '进入目录 ${entry.name}',
                onTap: () => _navigateTo(entry.path),
                builder: (context, hovered, _) => Container(
                  color: hovered ? context.visualTokens.hover : null,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 7,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        LucideIcons.folder,
                        size: 14,
                        color: theme.colors.primary,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          entry.name,
                          overflow: TextOverflow.ellipsis,
                          style: theme.typography.body.xs,
                        ),
                      ),
                      if (entry.isGit)
                        Padding(
                          padding: const EdgeInsets.only(right: 4),
                          child: Icon(
                            LucideIcons.gitBranch,
                            size: 10,
                            color: theme.colors.mutedForeground,
                          ),
                        ),
                      Icon(
                        LucideIcons.chevronRight,
                        size: 12,
                        color: theme.colors.mutedForeground,
                      ),
                    ],
                  ),
                ),
              ),
            );
          }
          return KeyedSubtree(
            key: ValueKey<String>('list-row:file:${entry.path}'),
            child: BlocSelector<FileBrowserCubit, FileBrowserState, bool>(
              bloc: _cubit,
              selector: (s) => s.selectedFilePath == entry.path,
              builder: (context, selected) => _FileBrowserFileRow(
                entry: entry,
                selected: selected,
                iconSize: 14,
                iconGap: 6,
                rowPadding: const EdgeInsets.only(
                  left: 8,
                  top: 7,
                  bottom: 7,
                  right: 4,
                ),
                onOpen: () => _openPreview(entry.path),
                menuEntriesBuilder: () => _buildFileActionMenuEntries(entry),
              ),
            ),
          );
        }
        cursor -= entryCount;
        if (hasEmpty) {
          if (cursor == 0) {
            return KeyedSubtree(
              key: ValueKey<String>('list-row:empty:$dir'),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  '空目录',
                  style: theme.typography.body.xs.copyWith(
                    color: theme.colors.mutedForeground,
                  ),
                ),
              ),
            );
          }
          cursor--;
        }
        return KeyedSubtree(
          key: ValueKey<String>('list-row:truncated:$dir'),
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Text(
              '条目过多，仅显示前 500 项',
              style: theme.typography.body.xs.copyWith(
                color: theme.colors.mutedForeground,
                fontStyle: FontStyle.italic,
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildSearchResults(AppThemeData theme, FileBrowserState state) {
    if (state.searching) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
    if (state.searchError != null) {
      return _FileBrowserInlineError(
        error: state.searchError!,
        retryButtonKey: const Key('shell.fileBrowser.retrySearch'),
        onRetry: () => unawaited(_cubit.retrySearch()),
      );
    }
    if (state.searchResults.isEmpty) {
      return Center(
        child: SearchResultStatus(
          message: '无匹配文件',
          style: theme.typography.body.sm.copyWith(
            color: theme.colors.mutedForeground,
          ),
        ),
      );
    }
    final results = state.searchResults;
    final indexByKey = <Key, int>{
      for (var i = 0; i < results.length; i++)
        ValueKey<String>('search-row:${results[i].path}'): i,
    };
    return ListView.builder(
      key: const Key('shell.fileBrowser.searchResults'),
      itemCount: results.length,
      findChildIndexCallback: (key) => indexByKey[key],
      itemBuilder: (context, index) {
        final m = results[index];
        return KeyedSubtree(
          key: ValueKey<String>('search-row:${m.path}'),
          child: BlocSelector<FileBrowserCubit, FileBrowserState, bool>(
            bloc: _cubit,
            selector: (s) => s.selectedFilePath == m.path,
            builder: (context, selected) => FocusableInteractiveControl(
              key: Key('shell.fileBrowser.searchHit.${m.relativePath}'),
              button: true,
              selected: selected,
              semanticLabel: '${m.name} (${m.relativePath})',
              onTap: () => _openPreview(m.path),
              builder: (context, hovered, _) => Container(
                color: selected
                    ? theme.colors.secondary
                    : hovered
                    ? context.visualTokens.hover
                    : null,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                child: Row(
                  children: [
                    FileTypeIcon(
                      fileName: m.name,
                      size: 13,
                      fallbackColor: theme.colors.mutedForeground,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            m.name,
                            overflow: TextOverflow.ellipsis,
                            style: theme.typography.body.xs,
                          ),
                          Text(
                            m.relativePath,
                            overflow: TextOverflow.ellipsis,
                            style: theme.typography.body.xs.copyWith(
                              color: theme.colors.mutedForeground,
                              fontSize: 10,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  // ---------- preview pane ----------

  Widget _buildPreviewPane(
    AppThemeData theme,
    FileBrowserState state, {
    bool showBackButton = false,
  }) {
    final selectedFilePath = state.selectedFilePath;
    if (selectedFilePath == null) {
      return Center(
        key: const Key('shell.fileBrowser.previewPane'),
        child: Text(
          '选择文件以预览',
          style: theme.typography.body.sm.copyWith(
            color: theme.colors.mutedForeground,
          ),
        ),
      );
    }

    final preview = state.preview;
    final previewPolicyBlocked = state.previewError?.isPolicyBlocked == true;
    final tokens = context.visualTokens;
    final isEditing = state.isEditing;
    final showExternalOpen =
        _canLaunchLocalExternalApps && !previewPolicyBlocked;
    final splitEditToolbar = isEditing && showBackButton;
    final editControls = <Widget>[
      _buildAutoSaveToggle(theme, state),
      const SizedBox(width: 4),
      SaButton.custom(
        key: const Key('shell.fileBrowser.cancelEdit'),
        size: SaButtonSize.xs,
        variant: SaButtonVariant.ghost,
        onPressed: state.saving ? null : _cancelEdit,
        child: const Text('取消'),
      ),
      const SizedBox(width: 4),
      SaButton.custom(
        key: const Key('shell.fileBrowser.saveEdit'),
        size: SaButtonSize.xs,
        onPressed: (state.saving || !state.isDirty || state.hasConflict)
            ? null
            : () => unawaited(_saveEdit()),
        child: state.saving
            ? SizedBox(
                width: 11,
                height: 11,
                child: CircularProgressIndicator(
                  strokeWidth: 1.5,
                  color: tokens.actionFg,
                ),
              )
            : const Text('保存'),
      ),
    ];
    final headerActions = isEditing
        ? <Widget>[
            if (!splitEditToolbar) ...editControls,
            if (showExternalOpen) ...[
              const SizedBox(width: 2),
              _iconButton(
                key: const Key('shell.fileBrowser.openInEditor'),
                semanticLabel: '在外部编辑器中打开',
                icon: LucideIcons.externalLink,
                onTap: () => unawaited(_openInExternalEditor(selectedFilePath)),
              ),
            ],
            _buildOverflowMenu(selectedFilePath, preview, state),
          ]
        : <Widget>[
            if (state.canEdit)
              _iconButton(
                key: const Key('shell.fileBrowser.editButton'),
                semanticLabel: '编辑文件',
                icon: LucideIcons.pencil,
                onTap: _enterEditMode,
              )
            else if (preview != null && preview.isText && preview.truncated)
              _iconButton(
                key: const Key('shell.fileBrowser.editButton'),
                semanticLabel: '文件过大已截断，请在外部编辑器中打开',
                icon: LucideIcons.pencil,
                onTap: null,
              ),
            if (preview != null && preview.isMarkdown)
              _iconButton(
                key: const Key('shell.fileBrowser.markdownModeToggle'),
                semanticLabel: _markdownRendered ? '查看源码' : '渲染预览',
                icon: _markdownRendered ? LucideIcons.codeXml : LucideIcons.eye,
                onTap: () =>
                    setState(() => _markdownRendered = !_markdownRendered),
              ),
            if (widget.onInsertFileMention != null)
              _iconButton(
                key: const Key('shell.fileBrowser.insertMention'),
                semanticLabel: previewPolicyBlocked
                    ? '受策略限制的文件不可引用到对话'
                    : '引用到对话',
                icon: LucideIcons.messageSquareQuote,
                onTap: previewPolicyBlocked
                    ? null
                    : () => widget.onInsertFileMention!.call(
                        selectedFilePath,
                        projectName: _projectForPath(selectedFilePath)?.name,
                      ),
              ),
            if (showExternalOpen) ...[
              _iconButton(
                key: const Key('shell.fileBrowser.openInEditor'),
                semanticLabel: '在外部编辑器中打开',
                icon: LucideIcons.externalLink,
                onTap: () => unawaited(_openInExternalEditor(selectedFilePath)),
              ),
              _iconButton(
                key: const Key('shell.fileBrowser.revealInFileManager'),
                semanticLabel: _revealInFileManagerLabel(context),
                icon: LucideIcons.folderOpen,
                onTap: () => unawaited(_revealInFileManager(selectedFilePath)),
              ),
            ],
            _buildOverflowMenu(selectedFilePath, preview, state),
          ];

    return Column(
      key: const Key('shell.fileBrowser.previewPane'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.fromLTRB(12, 7, 10, 7),
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: tokens.hairline)),
          ),
          child: Row(
            children: [
              if (showBackButton)
                FocusableInteractiveControl(
                  key: const Key('shell.fileBrowser.backToList'),
                  borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
                  semanticLabel: '返回',
                  onTap: _closePreview,
                  builder: (context, hovered, _) => DecoratedBox(
                    decoration: BoxDecoration(
                      color: hovered
                          ? context.visualTokens.hover
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(
                        AppVisualTokens.radiusXs,
                      ),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            LucideIcons.arrowLeft,
                            size: 12,
                            color: theme.colors.primary,
                          ),
                          Text(
                            ' 返回',
                            style: theme.typography.body.xs.copyWith(
                              color: theme.colors.primary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              Expanded(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    FileTypeIcon(
                      fileName: _basename(selectedFilePath),
                      size: 13,
                      fallbackColor: theme.colors.mutedForeground,
                    ),
                    const SizedBox(width: 5),
                    Flexible(
                      child: Text(
                        _basename(selectedFilePath),
                        overflow: TextOverflow.ellipsis,
                        style: theme.typography.body.xs.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (isEditing && state.isDirty) ...[
                      const SizedBox(width: 6),
                      Container(
                        key: const Key('shell.fileBrowser.unsavedBadge'),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 1.5,
                        ),
                        decoration: BoxDecoration(
                          color: tokens.softCard,
                          border: Border.all(color: tokens.borderSubtle),
                          borderRadius: BorderRadius.circular(
                            AppVisualTokens.radius2xs,
                          ),
                        ),
                        child: Text(
                          '未保存',
                          style: theme.typography.body.xs.copyWith(
                            fontSize: 10,
                            color: tokens.textSecondary,
                          ),
                        ),
                      ),
                    ] else if (!isEditing && preview != null) ...[
                      const SizedBox(width: 6),
                      Text(
                        formatFileSize(preview.sizeBytes),
                        style: theme.typography.body.xs.copyWith(
                          color: theme.colors.mutedForeground,
                          fontSize: 10,
                        ),
                      ),
                      if (preview.truncated) ...[
                        const SizedBox(width: 4),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 4,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: theme.colors.secondary,
                            borderRadius: BorderRadius.circular(
                              AppVisualTokens.radius2xs,
                            ),
                          ),
                          child: Text(
                            '已截断',
                            style: theme.typography.body.xs.copyWith(
                              fontSize: 9,
                              color: theme.colors.mutedForeground,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 6),
              Flexible(
                flex: 0,
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: headerActions,
                  ),
                ),
              ),
            ],
          ),
        ),
        if (splitEditToolbar)
          Container(
            padding: const EdgeInsets.fromLTRB(12, 6, 10, 6),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: tokens.hairline)),
            ),
            child: Row(
              children: [
                editControls.first,
                const Spacer(),
                ...editControls.skip(2),
              ],
            ),
          ),
        if (isEditing && state.hasConflict)
          _buildConflictBanner(theme, state)
        else if (isEditing && state.saveError != null)
          _buildSaveErrorBanner(theme, state.saveError!),
        Expanded(
          child: isEditing
              ? _buildEditorView(theme, state)
              : QuoteIntentScope(
                  handleQuote: (selectedText, {target}) {
                    final path = _cubit.state.selectedFilePath;
                    if (path == null) return;
                    widget.onQuoteFromFile?.call(
                      selectedText,
                      filePath: path,
                      projectName: _projectForPath(path)?.name,
                    );
                  },
                  child: _buildPreviewBody(theme, state),
                ),
        ),
      ],
    );
  }

  Widget _buildAutoSaveToggle(AppThemeData theme, FileBrowserState state) {
    final tokens = context.visualTokens;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        ExcludeSemantics(
          child: ExcludeFocus(
            child: FocusableInteractiveControl(
              borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
              onTap: () => _cubit.setAutoSave(!state.autoSaveEnabled),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
                child: Text(
                  '自动保存',
                  style: theme.typography.body.xs.copyWith(
                    fontSize: 11,
                    color: tokens.textSecondary,
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 4),
        SaSwitch(
          key: const Key('shell.fileBrowser.autoSaveToggle'),
          semanticLabel: '自动保存',
          value: state.autoSaveEnabled,
          onChanged: _cubit.setAutoSave,
        ),
      ],
    );
  }

  Widget _buildConflictBanner(AppThemeData theme, FileBrowserState state) {
    return DockStatusBanner.error(
      key: const Key('shell.fileBrowser.conflictBanner'),
      message: '文件已在外部被修改，保存已中止以防覆盖。',
      icon: LucideIcons.triangleAlert,
      flush: true,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      actions: [
        SaButton.custom(
          key: const Key('shell.fileBrowser.conflictReload'),
          size: SaButtonSize.xs,
          variant: SaButtonVariant.outline,
          onPressed: state.saving ? null : () => unawaited(_reloadFromDisk()),
          child: const Text('重新加载'),
        ),
        SaButton.custom(
          key: const Key('shell.fileBrowser.conflictOverwrite'),
          size: SaButtonSize.xs,
          variant: SaButtonVariant.destructive,
          onPressed: state.saving
              ? null
              : () => unawaited(_saveEdit(force: true)),
          child: const Text('强制覆盖'),
        ),
      ],
    );
  }

  Widget _buildSaveErrorBanner(AppThemeData theme, FileBrowserError error) {
    return DockStatusBanner.error(
      key: const Key('shell.fileBrowser.saveErrorBanner'),
      message: error.message,
      icon: error.isPolicyBlocked ? LucideIcons.lock : LucideIcons.circleAlert,
      flush: true,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      actions: [
        _iconButton(
          key: const Key('shell.fileBrowser.dismissSaveError'),
          semanticLabel: '关闭错误提示',
          icon: LucideIcons.x,
          onTap: _cubit.clearSaveError,
        ),
      ],
    );
  }

  double _computeEditorGutterWidth(
    int lineCount,
    TextStyle gutterTextStyle,
    TextScaler textScaler,
    TextDirection textDirection,
  ) {
    final digitCount = math.max(2, lineCount.toString().length);
    final painter = TextPainter(
      text: TextSpan(text: '8' * digitCount, style: gutterTextStyle),
      maxLines: 1,
      textDirection: textDirection,
      textScaler: textScaler,
    )..layout();
    final measuredWidth = painter.width;
    painter.dispose();
    // Horizontal padding (4 left + 8 right) + 1px right border + 3px buffer.
    return math.max(32.0, (measuredWidth + 16.0).ceilToDouble());
  }

  Widget _buildEditorView(AppThemeData theme, FileBrowserState state) {
    final tokens = context.visualTokens;
    final mono = buildMonoTextStyle(
      fontFamilyOverride: widget.monoFontFamily,
      fontSize: widget.monoFontSize,
      height: 1.5,
      color: theme.colors.foreground,
    );
    final shortcutHint = isMacOsShortcutPlatform(context)
        ? '⌘S 保存'
        : 'Ctrl+S 保存';
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.keyS, meta: true): () {
          if (_cubit.state.isDirty &&
              !_cubit.state.saving &&
              !_cubit.state.hasConflict) {
            unawaited(_saveEdit());
          }
        },
        const SingleActivator(LogicalKeyboardKey.keyS, control: true): () {
          if (_cubit.state.isDirty &&
              !_cubit.state.saving &&
              !_cubit.state.hasConflict) {
            unawaited(_saveEdit());
          }
        },
      },
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Stack(
          children: [
            Container(
              decoration: BoxDecoration(
                color: tokens.canvas,
                border: Border.all(color: tokens.borderFocus),
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ValueListenableBuilder<int>(
                    valueListenable: _editorLineCount,
                    builder: (context, lineCount, _) {
                      final gutterTextStyle = mono.copyWith(
                        color: tokens.textTertiary,
                      );
                      final gutterWidth = _computeEditorGutterWidth(
                        lineCount,
                        gutterTextStyle,
                        MediaQuery.textScalerOf(context),
                        Directionality.of(context),
                      );
                      return IgnorePointer(
                        child: Container(
                          width: gutterWidth,
                          decoration: BoxDecoration(
                            border: Border(
                              right: BorderSide(color: tokens.hairline),
                            ),
                          ),
                          child: ListView.builder(
                            key: const Key('shell.fileBrowser.editorGutter'),
                            controller: _gutterScrollController,
                            physics: const NeverScrollableScrollPhysics(),
                            padding: const EdgeInsets.fromLTRB(4, 10, 8, 28),
                            itemCount: lineCount,
                            prototypeItem: Text(
                              '0',
                              maxLines: 1,
                              softWrap: false,
                              textAlign: TextAlign.right,
                              style: gutterTextStyle,
                            ),
                            itemBuilder: (context, index) => Text(
                              '${index + 1}',
                              maxLines: 1,
                              softWrap: false,
                              textAlign: TextAlign.right,
                              style: gutterTextStyle,
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                  Expanded(
                    child: Semantics(
                      label: '文件内容编辑器',
                      textField: true,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(10, 10, 12, 28),
                        child: EditableText(
                          key: const Key('shell.fileBrowser.codeEditor'),
                          controller: _editorController,
                          focusNode: _editorFocusNode,
                          scrollController: _editorScrollController,
                          onChanged: _cubit.updateDraft,
                          minLines: null,
                          maxLines: null,
                          expands: true,
                          keyboardType: TextInputType.multiline,
                          textAlign: TextAlign.start,
                          style: mono,
                          cursorColor: tokens.textPrimary,
                          backgroundCursorColor: tokens.panelSubtle,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Positioned(
              right: 12,
              bottom: 8,
              child: IgnorePointer(
                child: Text(
                  shortcutHint,
                  style: theme.typography.body.xs.copyWith(
                    fontSize: 10.5,
                    color: tokens.textTertiary,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Overflow menu for the low-frequency preview actions (wrap toggle,
  /// copy path/content, external editor, reveal in file manager) so the header
  /// keeps only the primary actions visible (DESIGN.md voice: quiet chrome).
  Widget _buildOverflowMenu(
    String selectedFilePath,
    FsFilePreviewView? preview,
    FileBrowserState state,
  ) {
    final previewPolicyBlocked = state.previewError?.isPolicyBlocked == true;
    return AccessiblePopoverMenu(
      key: const Key('shell.fileBrowser.moreActions'),
      alignEnd: true,
      popupGap: 4,
      triggerBuilder: (context, expanded, triggerFocusNode, toggle) =>
          _iconButton(
            focusNode: triggerFocusNode,
            expanded: expanded,
            semanticLabel: '更多文件操作',
            icon: LucideIcons.ellipsis,
            onTap: toggle,
          ),
      entriesBuilder: (menuContext) => <SaMenuEntry>[
        if (!state.isEditing && preview != null && preview.isText)
          SaMenuItem(
            key: const Key('shell.fileBrowser.wrapToggle'),
            icon: Icon(
              _wrap ? LucideIcons.wrapText : LucideIcons.alignLeft,
              size: 13,
            ),
            label: _wrap ? '取消自动换行' : '自动换行',
            onSelected: () => setState(() => _wrap = !_wrap),
          ),
        SaMenuItem(
          key: const Key('shell.fileBrowser.copyPath'),
          icon: const Icon(LucideIcons.copy, size: 13),
          label: '复制路径',
          onSelected: () {
            Clipboard.setData(ClipboardData(text: selectedFilePath));
            ActionToastScope.maybeOf(context)?.showInfo('已复制路径');
          },
        ),
        if (preview != null && preview.content != null && !preview.isImage)
          SaMenuItem(
            key: const Key('shell.fileBrowser.copyContent'),
            icon: const Icon(LucideIcons.clipboardCopy, size: 13),
            label: '复制内容',
            onSelected: () {
              final text = state.isEditing
                  ? _editorController.text
                  : preview.content!;
              Clipboard.setData(ClipboardData(text: text));
              ActionToastScope.maybeOf(context)?.showInfo('已复制内容');
            },
          ),
        if (_canLaunchLocalExternalApps && !previewPolicyBlocked) ...[
          SaMenuItem(
            key: const Key('shell.fileBrowser.menu.openInEditor'),
            icon: const Icon(LucideIcons.externalLink, size: 13),
            label: '在外部编辑器中打开',
            onSelected: () =>
                unawaited(_openInExternalEditor(selectedFilePath)),
          ),
          SaMenuItem(
            key: const Key('shell.fileBrowser.menu.revealInFileManager'),
            icon: const Icon(LucideIcons.folderOpen, size: 13),
            label: _revealInFileManagerLabel(context),
            onSelected: () => unawaited(_revealInFileManager(selectedFilePath)),
          ),
        ],
      ],
    );
  }

  Widget _buildPreviewBody(AppThemeData theme, FileBrowserState state) {
    if (state.previewLoading) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
    if (state.previewError != null) {
      return _FileBrowserInlineError(
        error: state.previewError!,
        retryButtonKey: const Key('shell.fileBrowser.retryPreview'),
        onRetry: () {
          final path = _cubit.state.selectedFilePath;
          if (path != null) {
            _openPreview(path, force: true);
          }
        },
      );
    }
    final preview = state.preview;
    if (preview == null) {
      return const SizedBox.shrink();
    }

    if (preview.isImage) {
      final content = preview.content;
      if (content == null) {
        return _buildBinaryCard(theme, preview);
      }
      try {
        final bytes = base64Decode(content);
        final imageName = preview.name.trim();
        final imageLabel = imageName.isNotEmpty ? '图片预览：$imageName' : '图片预览';
        return AccessibleInteractiveViewer(
          key: const Key('shell.fileBrowser.imagePreview'),
          minScale: 0.5,
          maxScale: 8.0,
          semanticLabel: imageLabel,
          zoomOutKey: const Key('shell.fileBrowser.imagePreview.zoomOut'),
          zoomResetKey: const Key('shell.fileBrowser.imagePreview.zoomReset'),
          zoomInKey: const Key('shell.fileBrowser.imagePreview.zoomIn'),
          panUpKey: const Key('shell.fileBrowser.imagePreview.panUp'),
          panDownKey: const Key('shell.fileBrowser.imagePreview.panDown'),
          panLeftKey: const Key('shell.fileBrowser.imagePreview.panLeft'),
          panRightKey: const Key('shell.fileBrowser.imagePreview.panRight'),
          child: Center(
            child: Image.memory(
              bytes,
              fit: BoxFit.contain,
              semanticLabel: imageLabel,
            ),
          ),
        );
      } catch (_) {
        return _buildBinaryCard(theme, preview);
      }
    }

    if (preview.isBinary || preview.content == null) {
      return _buildBinaryCard(theme, preview);
    }

    if (preview.isMarkdown && _markdownRendered) {
      return SingleChildScrollView(
        key: const Key('shell.fileBrowser.markdownRendered'),
        padding: const EdgeInsets.all(12),
        child: MarkdownMessageBody(
          data: preview.content!,
          style: theme.typography.body.sm.copyWith(height: 1.55),
        ),
      );
    }

    return _buildCodeView(theme, preview);
  }

  Widget _buildBinaryCard(AppThemeData theme, FsFilePreviewView preview) {
    return Center(
      child: Container(
        key: const Key('shell.fileBrowser.binaryNotice'),
        margin: const EdgeInsets.all(16),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          border: Border.all(color: context.visualTokens.borderSubtle),
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  LucideIcons.fileQuestion,
                  size: 16,
                  color: theme.colors.mutedForeground,
                ),
                const SizedBox(width: 6),
                Text('二进制文件不支持文本预览', style: theme.typography.body.sm),
              ],
            ),
            const SizedBox(height: 10),
            _infoRow(theme, '路径', preview.path),
            _infoRow(theme, '大小', formatFileSize(preview.sizeBytes)),
            if (preview.mime != null) _infoRow(theme, '类型', preview.mime!),
            if (_canLaunchLocalExternalApps) ...[
              const SizedBox(height: 12),
              SaButton.custom(
                key: const Key('shell.fileBrowser.binaryOpenInEditor'),
                size: SaButtonSize.xs,
                variant: SaButtonVariant.outline,
                onPressed: () => unawaited(_openInExternalEditor(preview.path)),
                child: const Text('在外部编辑器中打开'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _infoRow(AppThemeData theme, String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 40,
            child: Text(
              label,
              style: theme.typography.body.xs.copyWith(
                color: theme.colors.mutedForeground,
              ),
            ),
          ),
          Flexible(
            child: Text(
              value,
              style: buildMonoTextStyle(
                fontFamilyOverride: widget.monoFontFamily,
                fontSize: widget.monoFontSize - 1,
                color: theme.colors.foreground,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCodeView(AppThemeData theme, FsFilePreviewView preview) {
    final mono = buildMonoTextStyle(
      fontFamilyOverride: widget.monoFontFamily,
      fontSize: widget.monoFontSize,
      height: 1.45,
      color: theme.colors.foreground,
    );
    final brightness = Theme.of(context).brightness;
    final palette = CodeHighlightPalette.forBrightness(brightness);
    final language = detectCodeLanguage(preview.name);
    final lines = _linesFor(preview.content!);
    final gutterWidth = (lines.length.toString().length * 8.0 + 16).clamp(
      34.0,
      72.0,
    );
    final hlStart = widget.tab.highlightStartLine;
    final hlEnd = widget.tab.highlightEndLine ?? hlStart;

    // Plain Text/Text.rich becomes selectable inside SelectionArea; wrapping
    // the whole list also gives cross-line selections and the existing 「引用」
    // bubble/context-menu pipeline through QuoteIntentScope. Markdown rendered
    // mode intentionally is not wrapped here because MarkdownMessageBody owns
    // its own UniformSelectionArea.
    //
    // Every row re-injects the UniformSelectionArea's own registrar below the
    // ListView. Without this, the ListView's Scrollable intercepts selection
    // registration with its own SelectionContainer, collapsing the whole
    // preview into ONE aggregate leaf whose text is the rows' concatenation
    // with no line separators — which makes geometry-aware newline joining
    // (and any per-line treatment of the selection) impossible. Row-level
    // registration keeps each source line an individual selectable leaf, so
    // cross-line quotes and copies can be rebuilt with real newlines. The
    // trade-off is the framework's drag-at-edge auto-scroll inside this
    // preview, which lives in the bypassed scrollable selection delegate;
    // wheel scrolling and shift-click range selection still work mid-drag.
    final selectable = UniformSelectionArea(
      child: Builder(
        builder: (context) {
          final registrar = SelectionContainer.maybeOf(context);
          return ListView.builder(
            key: const Key('shell.fileBrowser.codeView'),
            controller: _codeScrollController,
            padding: const EdgeInsets.symmetric(vertical: 8),
            itemCount: lines.length,
            itemBuilder: (context, i) {
              final lineNo = i + 1;
              final isHighlighted =
                  hlStart != null &&
                  hlEnd != null &&
                  lineNo >= hlStart &&
                  lineNo <= hlEnd;
              final row = Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // The line-number gutter is presentation chrome, not content:
                  // excluding it from the selection registrar keeps drag
                  // selections (and the quotes/copies built from them) free of
                  // glued-in line numbers. Shared by wrap/nowrap and the markdown
                  // source view because all of them render through these rows.
                  SelectionContainer.disabled(
                    child: SizedBox(
                      width: gutterWidth,
                      child: Text(
                        '$lineNo',
                        textAlign: TextAlign.right,
                        style: mono.copyWith(
                          color: isHighlighted
                              ? theme.colors.primary
                              : context.visualTokens.textTertiary,
                          fontWeight: isHighlighted ? FontWeight.w600 : null,
                          fontSize: widget.monoFontSize - 1.5,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text.rich(
                      TextSpan(
                        children: highlightCodeLine(
                          lines[i],
                          language: language,
                          baseStyle: mono,
                          palette: palette,
                        ),
                      ),
                      softWrap: _wrap,
                      overflow: _wrap
                          ? TextOverflow.visible
                          : TextOverflow.clip,
                      maxLines: _wrap ? null : 1,
                    ),
                  ),
                ],
              );
              Widget built = isHighlighted
                  ? Container(
                      key: Key('shell.fileBrowser.line.$lineNo'),
                      decoration: BoxDecoration(
                        color: context.visualTokens.selectionHighlight,
                        border: Border(
                          left: BorderSide(
                            color: theme.colors.primary,
                            width: 2,
                          ),
                        ),
                      ),
                      child: row,
                    )
                  : row;
              if (isHighlighted && lineNo == hlStart) {
                built = KeyedSubtree(key: _highlightedLineKey, child: built);
              }
              built = _CodeLineSlot(
                lineIndex: i,
                mountedLines: _mountedCodeLines,
                child: built,
              );
              return registrar == null
                  ? built
                  : SelectionRegistrarScope(registrar: registrar, child: built);
            },
          );
        },
      ),
    );
    if (_wrap) return selectable;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: SizedBox(width: 2000, child: selectable),
    );
  }
}

/// Tracks which line indices are currently mounted by `ListView.builder` so
/// `_runScrollToLineStep` can measure real wrapped row heights and converge
/// on the highlighted line without laying out the whole file.
class _CodeLineSlot extends StatefulWidget {
  final int lineIndex;
  final Map<int, BuildContext> mountedLines;
  final Widget child;

  const _CodeLineSlot({
    required this.lineIndex,
    required this.mountedLines,
    required this.child,
  });

  @override
  State<_CodeLineSlot> createState() => _CodeLineSlotState();
}

class _CodeLineSlotState extends State<_CodeLineSlot> {
  @override
  void initState() {
    super.initState();
    widget.mountedLines[widget.lineIndex] = context;
  }

  @override
  void didUpdateWidget(covariant _CodeLineSlot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.mountedLines != widget.mountedLines ||
        oldWidget.lineIndex != widget.lineIndex) {
      if (oldWidget.mountedLines[oldWidget.lineIndex] == context) {
        oldWidget.mountedLines.remove(oldWidget.lineIndex);
      }
      widget.mountedLines[widget.lineIndex] = context;
    }
  }

  @override
  void dispose() {
    if (widget.mountedLines[widget.lineIndex] == context) {
      widget.mountedLines.remove(widget.lineIndex);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Shared inline error display with optional retry button for file browser
/// directory, search, and preview failures.
class _FileBrowserInlineError extends StatelessWidget {
  final FileBrowserError error;
  final VoidCallback? onRetry;
  final Key? retryButtonKey;
  final bool compact;

  const _FileBrowserInlineError({
    required this.error,
    this.onRetry,
    this.retryButtonKey,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final showRetry = error.retryable && onRetry != null;
    final retryButton = showRetry
        ? SaButton.custom(
            key: retryButtonKey,
            size: SaButtonSize.xs,
            variant: SaButtonVariant.outline,
            onPressed: onRetry,
            child: const Text('重试'),
          )
        : null;
    if (error.isPolicyBlocked) {
      if (compact) {
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Icon(
                LucideIcons.lock,
                size: 12,
                color: theme.colors.mutedForeground,
              ),
            ),
            const SizedBox(width: 5),
            Expanded(
              child: Text(
                error.message,
                style: theme.typography.body.xs.copyWith(
                  color: theme.colors.mutedForeground,
                ),
              ),
            ),
          ],
        );
      }
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: theme.colors.secondary,
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  LucideIcons.lock,
                  size: 18,
                  color: theme.colors.mutedForeground,
                ),
              ),
              const SizedBox(height: 10),
              Text(
                '访问受限',
                style: theme.typography.body.sm.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                error.message,
                textAlign: TextAlign.center,
                style: theme.typography.body.xs.copyWith(
                  color: theme.colors.mutedForeground,
                ),
              ),
            ],
          ),
        ),
      );
    }
    if (compact) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            error.message,
            style: theme.typography.body.xs.copyWith(
              color: theme.colors.destructive,
            ),
          ),
          if (retryButton != null) ...[const SizedBox(height: 6), retryButton],
        ],
      );
    }
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              error.message,
              textAlign: TextAlign.center,
              style: theme.typography.body.sm.copyWith(
                color: theme.colors.destructive,
              ),
            ),
            if (retryButton != null) ...[
              const SizedBox(height: 10),
              retryButton,
            ],
          ],
        ),
      ),
    );
  }
}

class _FileBrowserFileRow extends StatefulWidget {
  final FsEntryView entry;
  final bool selected;
  final double iconSize;
  final double iconGap;
  final EdgeInsets rowPadding;
  final VoidCallback onOpen;
  final List<SaMenuEntry> Function() menuEntriesBuilder;

  const _FileBrowserFileRow({
    required this.entry,
    required this.selected,
    required this.iconSize,
    required this.iconGap,
    required this.rowPadding,
    required this.onOpen,
    required this.menuEntriesBuilder,
  });

  @override
  State<_FileBrowserFileRow> createState() => _FileBrowserFileRowState();
}

class _FileBrowserFileRowState extends State<_FileBrowserFileRow> {
  final SaPopoverController _popoverController = SaPopoverController();
  bool _secondaryDown = false;

  @override
  void dispose() {
    _popoverController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final entry = widget.entry;

    return WebContextMenuScope(
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (event) {
          _secondaryDown = event.buttons == kSecondaryMouseButton;
        },
        onPointerUp: (_) {
          if (_secondaryDown) {
            _secondaryDown = false;
            _popoverController.toggle();
          }
        },
        onPointerCancel: (_) => _secondaryDown = false,
        child: CallbackShortcuts(
          bindings: <ShortcutActivator, VoidCallback>{
            const SingleActivator(LogicalKeyboardKey.f10, shift: true): () =>
                _popoverController.show(),
            const SingleActivator(LogicalKeyboardKey.contextMenu): () =>
                _popoverController.show(),
          },
          child: Row(
            children: [
              Expanded(
                child: FocusableInteractiveControl(
                  key: Key('shell.fileBrowser.file.${entry.name}'),
                  button: true,
                  selected: widget.selected,
                  semanticLabel: entry.name,
                  onTap: widget.onOpen,
                  builder: (context, hovered, _) => Container(
                    color: widget.selected
                        ? theme.colors.secondary
                        : hovered
                        ? tokens.hover
                        : null,
                    padding: widget.rowPadding,
                    child: Row(
                      children: [
                        FileTypeIcon(
                          fileName: entry.name,
                          size: widget.iconSize,
                          fallbackColor: theme.colors.mutedForeground,
                        ),
                        SizedBox(width: widget.iconGap),
                        Expanded(
                          child: Text(
                            entry.name,
                            overflow: TextOverflow.ellipsis,
                            style: theme.typography.body.xs,
                          ),
                        ),
                        if (entry.sizeBytes != null) ...[
                          const SizedBox(width: 4),
                          Text(
                            formatFileSize(entry.sizeBytes!),
                            style: theme.typography.body.xs.copyWith(
                              color: theme.colors.mutedForeground,
                              fontSize: 10,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
              AccessiblePopoverMenu(
                controller: _popoverController,
                alignEnd: true,
                popupGap: 4,
                entriesBuilder: (_) => widget.menuEntriesBuilder(),
                triggerBuilder: (context, expanded, triggerFocusNode, toggle) =>
                    AppIconButton.compact(
                      key: Key('shell.fileBrowser.fileActions.${entry.name}'),
                      focusNode: triggerFocusNode,
                      expanded: expanded,
                      semanticLabel: '文件操作 ${entry.name}',
                      tooltip: '更多操作 (Shift+F10)',
                      onPress: toggle,
                      padding: const EdgeInsets.all(4),
                      child: Icon(
                        LucideIcons.ellipsis,
                        size: 12,
                        color: theme.colors.mutedForeground,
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

enum _UnsavedChoice { save, discard, cancel }

sealed class _TreeRowItem {
  final int depth;

  const _TreeRowItem(this.depth);

  ValueKey<String> get rowKey;
}

final class _TreeLoadingRow extends _TreeRowItem {
  final String dir;

  const _TreeLoadingRow(this.dir, super.depth);

  @override
  ValueKey<String> get rowKey => ValueKey<String>('tree-row:loading:$dir');
}

final class _TreeErrorRow extends _TreeRowItem {
  final String dir;
  final FileBrowserError error;

  const _TreeErrorRow(this.dir, this.error, super.depth);

  @override
  ValueKey<String> get rowKey => ValueKey<String>('tree-row:error:$dir');
}

final class _TreePlaceholderLoadingRow extends _TreeRowItem {
  final String dir;

  const _TreePlaceholderLoadingRow(this.dir, super.depth);

  @override
  ValueKey<String> get rowKey => ValueKey<String>('tree-row:placeholder:$dir');
}

final class _TreeDirRow extends _TreeRowItem {
  final FsEntryView entry;
  final bool expanded;

  const _TreeDirRow(this.entry, super.depth, this.expanded);

  @override
  ValueKey<String> get rowKey => ValueKey<String>('tree-row:dir:${entry.path}');
}

final class _TreeFileRow extends _TreeRowItem {
  final FsEntryView entry;

  const _TreeFileRow(this.entry, super.depth);

  @override
  ValueKey<String> get rowKey =>
      ValueKey<String>('tree-row:file:${entry.path}');
}

final class _TreeEmptyDirRow extends _TreeRowItem {
  final String dir;

  const _TreeEmptyDirRow(this.dir, super.depth);

  @override
  ValueKey<String> get rowKey => ValueKey<String>('tree-row:empty:$dir');
}

final class _TreeTruncatedRow extends _TreeRowItem {
  final String dir;

  const _TreeTruncatedRow(this.dir, super.depth);

  @override
  ValueKey<String> get rowKey => ValueKey<String>('tree-row:truncated:$dir');
}

class _UnsavedChangesDialogBody extends StatelessWidget {
  final String fileName;

  const _UnsavedChangesDialogBody({required this.fileName});

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    return Padding(
      key: const Key('shell.fileBrowser.unsavedDialog'),
      padding: const EdgeInsets.all(20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '存在未保存的更改',
            style: theme.typography.body.md.copyWith(
              fontWeight: FontWeight.w600,
              color: tokens.textPrimary,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            fileName.isNotEmpty
                ? '「$fileName」有尚未保存的编辑内容。是否先保存后再继续？'
                : '当前文件有尚未保存的编辑内容。是否先保存后再继续？',
            style: theme.typography.body.sm.copyWith(
              color: tokens.textSecondary,
            ),
          ),
          const SizedBox(height: 18),
          SizedBox(
            width: double.infinity,
            child: Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              runSpacing: 8,
              children: [
                SaButton.custom(
                  key: const Key('shell.fileBrowser.unsavedDialog.cancel'),
                  size: SaButtonSize.sm,
                  variant: SaButtonVariant.ghost,
                  onPressed: () =>
                      Navigator.of(context).pop(_UnsavedChoice.cancel),
                  child: const Text('继续编辑'),
                ),
                SaButton.custom(
                  key: const Key('shell.fileBrowser.unsavedDialog.discard'),
                  size: SaButtonSize.sm,
                  variant: SaButtonVariant.outline,
                  onPressed: () =>
                      Navigator.of(context).pop(_UnsavedChoice.discard),
                  child: const Text('放弃更改'),
                ),
                SaButton.custom(
                  key: const Key('shell.fileBrowser.unsavedDialog.save'),
                  size: SaButtonSize.sm,
                  onPressed: () =>
                      Navigator.of(context).pop(_UnsavedChoice.save),
                  child: const Text('保存并继续'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
