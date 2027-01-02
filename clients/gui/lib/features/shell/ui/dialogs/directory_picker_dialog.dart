import 'dart:math' as math;

import 'package:flutter/semantics.dart' show SemanticsRole;
import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../../core/theme/app_theme.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/widgets/app_icon_button.dart';
import '../../../../core/widgets/app_divider.dart';
import '../../../../core/widgets/async_state_widgets.dart';
import '../../../../core/widgets/focusable_interactive_control.dart';
import '../../../../core/widgets/form_error_banner.dart';
import '../../../../core/widgets/layout_primitives.dart';
import '../../../../core/widgets/search_result_status.dart';
import '../../../../core/widgets/semantic_heading.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/platform/system_fonts.dart';

import 'package:superagent_ui/superagent_ui.dart';

import '../../../../core/widgets/app_dialog.dart';

typedef DirectoryListLoader = Future<DirectoryListingView> Function({
  String? path,
  bool showHidden,
});

/// Opens a Hub-side read-only directory picker modal and returns the chosen path, or `null`.
Future<String?> showDirectoryPickerDialog({
  required BuildContext context,
  required DirectoryListLoader listDirectories,
  String? initialPath,
}) {
  return showAppDialog<String>(
    context: context,
    barrierDismissible: true,
    builder: (dialogContext) => Semantics(
      role: SemanticsRole.dialog,
      container: true,
      explicitChildNodes: true,
      scopesRoute: true,
      namesRoute: true,
      label: '选择项目目录',
      child: SaDialog.custom(
        constraints: responsiveDialogConstraints(
          dialogContext,
          minWidth: 340,
          maxWidth: 620,
        ),
        child: _FsPickerDialogBody(
          listDirectories: listDirectories,
          initialPath: initialPath,
        ),
      ),
    ),
  );
}

class _BreadcrumbItem {
  final String label;
  final String path;

  const _BreadcrumbItem({required this.label, required this.path});
}

class _FsPickerDialogBody extends StatefulWidget {
  final DirectoryListLoader listDirectories;
  final String? initialPath;

  const _FsPickerDialogBody({required this.listDirectories, this.initialPath});

  @override
  State<_FsPickerDialogBody> createState() => _FsPickerDialogBodyState();
}

class _FsPickerDialogBodyState extends State<_FsPickerDialogBody> {
  final _filterController = TextEditingController();
  final _pathInputController = TextEditingController();

  FsListingView? _listing;
  bool _loading = true;
  bool _showHidden = false;
  String? _error;
  int _requestToken = 0;

  String get _keyPrefix => 'dirPicker';

  @override
  void initState() {
    super.initState();
    _load(widget.initialPath, fallbackToHomeOn400: true);
  }

  @override
  void dispose() {
    _filterController.dispose();
    _pathInputController.dispose();
    super.dispose();
  }

  Future<void> _load(String? path, {bool fallbackToHomeOn400 = false}) async {
    final reqId = ++_requestToken;
    final normalized = path?.trim();
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final dirs = await widget.listDirectories(
        path: (normalized == null || normalized.isEmpty) ? null : normalized,
        showHidden: _showHidden,
      );
      final listing = FsListingView(
        path: dirs.path,
        home: dirs.home,
        parent: dirs.parent,
        isGit: dirs.isGit,
        truncated: dirs.truncated,
        entries: [
          for (final d in dirs.entries)
            FsEntryView(
              name: d.name,
              path: d.path,
              kind: 'dir',
              isGit: d.isGit,
            ),
        ],
      );
      if (!mounted || reqId != _requestToken) return;
      _filterController.clear();
      _pathInputController.text = listing.path;
      setState(() {
        _listing = listing;
        _loading = false;
      });
    } on SuperAgentApiException catch (e) {
      if (!mounted || reqId != _requestToken) return;
      if (fallbackToHomeOn400 &&
          e.status == 400 &&
          normalized != null &&
          normalized.isNotEmpty) {
        return _load(null, fallbackToHomeOn400: false);
      }
      setState(() {
        _error = e.message;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || reqId != _requestToken) return;
      setState(() {
        _error = formatHubError(e, fallbackPrefix: '无法读取目录');
        _loading = false;
      });
    }
  }

  List<_BreadcrumbItem> _breadcrumbs(FsListingView listing) {
    final full = listing.path;
    final home = listing.home;
    final sep = full.contains('\\') && !full.contains('/') ? '\\' : '/';
    if (home.isNotEmpty &&
        (full == home ||
            full.startsWith('$home/') ||
            full.startsWith('$home\\'))) {
      final crumbs = <_BreadcrumbItem>[_BreadcrumbItem(label: '~', path: home)];
      final rest = full.substring(home.length);
      final segments = rest
          .split(RegExp(r'[/\\]+'))
          .where((s) => s.isNotEmpty)
          .toList();
      var acc = home;
      for (final seg in segments) {
        acc = acc.endsWith(sep) ? '$acc$seg' : '$acc$sep$seg';
        crumbs.add(_BreadcrumbItem(label: seg, path: acc));
      }
      return crumbs;
    }

    final segments = full
        .split(RegExp(r'[/\\]+'))
        .where((s) => s.isNotEmpty)
        .toList();
    if (full.startsWith('/')) {
      final crumbs = <_BreadcrumbItem>[
        const _BreadcrumbItem(label: '/', path: '/'),
      ];
      var acc = '';
      for (final seg in segments) {
        acc = '$acc/$seg';
        crumbs.add(_BreadcrumbItem(label: seg, path: acc));
      }
      return crumbs;
    }
    final crumbs = <_BreadcrumbItem>[];
    var acc = '';
    for (var i = 0; i < segments.length; i++) {
      final seg = segments[i];
      acc = i == 0
          ? '$seg$sep'
          : (acc.endsWith(sep) ? '$acc$seg' : '$acc$sep$seg');
      crumbs.add(_BreadcrumbItem(label: seg, path: acc));
    }
    return crumbs;
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final listing = _listing;
    final query = _filterController.text.trim().toLowerCase();
    final filteredEntries = listing == null
        ? const <FsEntryView>[]
        : [
            for (final entry in listing.entries)
              if (query.isEmpty || entry.name.toLowerCase().contains(query))
                entry,
          ];
    final breadcrumbs = listing == null
        ? const <_BreadcrumbItem>[]
        : _breadcrumbs(listing);

    final dialogMaxHeight = responsiveDialogMaxHeight(context, maxHeight: 680);
    final listHeight = math.min(
      280.0,
      math.max(
        88.0,
        responsiveDialogMaxHeight(context, maxHeight: 280, reservedHeight: 220),
      ),
    );

    return Material(
      type: MaterialType.transparency,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: dialogMaxHeight),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(
                    LucideIcons.folderOpen,
                    size: 16,
                    color: theme.colors.primary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SemanticHeading(
                          level: 2,
                          child: Text(
                            '选择项目目录',
                            style: theme.typography.body.md.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        Text(
                          '浏览 Hub 所在主机的文件夹并选择工作区',
                          style: theme.typography.body.xs.copyWith(
                            color: theme.colors.mutedForeground,
                          ),
                        ),
                      ],
                    ),
                  ),
                  AppIconButton(
                    key: Key('shell.$_keyPrefix.close'),
                    semanticLabel: '关闭弹窗',
                    variant: SaButtonVariant.ghost,
                    size: SaButtonSize.xs,
                    onPress: () => Navigator.of(context).pop(),
                    child: const Icon(LucideIcons.x, size: 15),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: Semantics(
                      label: '目录路径',
                      child: SaTextField(
                        key: Key('shell.$_keyPrefix.pathInput'),
                        controller: _pathInputController,
                        hint: '输入或粘贴绝对路径，如 /Users/alice/projects/app…',
                        onSubmitted: (_) => _load(_pathInputController.text),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  SaButton.custom(
                    key: Key('shell.$_keyPrefix.goButton'),
                    variant: SaButtonVariant.outline,
                    size: SaButtonSize.sm,
                    mainAxisSize: MainAxisSize.min,
                    onPressed: _loading
                        ? null
                        : () => _load(_pathInputController.text),
                    child: const Text('前往'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  AppIconButton(
                    key: Key('shell.$_keyPrefix.upButton'),
                    semanticLabel: '上一级',
                    variant: SaButtonVariant.outline,
                    size: SaButtonSize.xs,
                    onPress: (_loading || listing?.parent == null)
                        ? null
                        : () => _load(listing!.parent),
                    child: const Icon(LucideIcons.arrowUp, size: 14),
                  ),
                  const SizedBox(width: 4),
                  AppIconButton(
                    key: Key('shell.$_keyPrefix.homeButton'),
                    semanticLabel: '主目录 (~)',
                    variant: SaButtonVariant.outline,
                    size: SaButtonSize.xs,
                    onPress: _loading ? null : () => _load(listing?.home),
                    child: const Icon(LucideIcons.house, size: 14),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Container(
                      constraints: const BoxConstraints(minHeight: 28),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: context.visualTokens.hover,
                        borderRadius: BorderRadius.circular(
                          AppVisualTokens.radiusXs,
                        ),
                        border: Border.all(
                          color: context.visualTokens.borderSubtle,
                        ),
                      ),
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            for (var i = 0; i < breadcrumbs.length; i++) ...[
                              if (i > 0)
                                Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 2,
                                  ),
                                  child: Icon(
                                    LucideIcons.chevronRight,
                                    size: 12,
                                    color: theme.colors.mutedForeground,
                                  ),
                                ),
                              CompactInteractiveChip(
                                key: Key('shell.$_keyPrefix.breadcrumb.$i'),
                                enabled: !_loading,
                                borderRadius: BorderRadius.circular(
                                  AppVisualTokens.radius2xs,
                                ),
                                semanticLabel: breadcrumbs[i].label,
                                onTap: _loading
                                    ? null
                                    : () => _load(breadcrumbs[i].path),
                                builder: (context, hovered, _) => Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 4,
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
                                    breadcrumbs[i].label,
                                    style: theme.typography.body.xs.copyWith(
                                      fontWeight: i == breadcrumbs.length - 1
                                          ? FontWeight.w600
                                          : FontWeight.w400,
                                      color: i == breadcrumbs.length - 1
                                          ? theme.colors.foreground
                                          : theme.colors.mutedForeground,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  SaButton.custom(
                    key: Key('shell.$_keyPrefix.toggleHidden'),
                    variant: _showHidden
                        ? SaButtonVariant.secondary
                        : SaButtonVariant.outline,
                    size: SaButtonSize.xs,
                    mainAxisSize: MainAxisSize.min,
                    leading: Icon(
                      _showHidden ? LucideIcons.eye : LucideIcons.eyeOff,
                      size: 13,
                    ),
                    onPressed: _loading
                        ? null
                        : () {
                            _showHidden = !_showHidden;
                            _load(listing?.path);
                          },
                    child: Text(_showHidden ? '隐藏点文件' : '显示隐藏项'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Semantics(
                label: '筛选子文件夹',
                child: SaTextField(
                  key: Key('shell.$_keyPrefix.filterField'),
                  controller: _filterController,
                  onChanged: (_) => setState(() {}),
                  clearable: true,
                  hint: '筛选当前目录下的子文件夹…',
                ),
              ),
              if (listing?.truncated == true) ...[
                const SizedBox(height: 6),
                Text(
                  '当前目录子项较多，仅显示前 500 项，可直接筛选或切换目录。',
                  style: theme.typography.body.xs.copyWith(
                    color: theme.colors.mutedForeground,
                  ),
                ),
              ],
              const SizedBox(height: 8),
              Container(
                height: listHeight,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
                  border: Border.all(color: context.visualTokens.borderSubtle),
                ),
                child: _buildListBody(context, filteredEntries),
              ),
              const SizedBox(height: 10),
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                runSpacing: 8,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (listing?.isGit == true) ...[
                        SaBadge.custom(
                          variant: SaBadgeVariant.neutral,
                          child: const Text('Git 仓库'),
                        ),
                        const SizedBox(width: 6),
                      ],
                      Flexible(
                        child: Text(
                          listing?.path ?? '',
                          key: Key('shell.$_keyPrefix.currentPath'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: buildMonoTextStyle(
                            base: theme.typography.body.xs,
                            color: theme.colors.mutedForeground,
                          ),
                        ),
                      ),
                    ],
                  ),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      SaButton.custom(
                        key: Key('shell.$_keyPrefix.cancelButton'),
                        variant: SaButtonVariant.outline,
                        size: SaButtonSize.sm,
                        mainAxisSize: MainAxisSize.min,
                        onPressed: () => Navigator.of(context).pop(),
                        child: const Text('取消'),
                      ),
                      SaButton.custom(
                        key: Key('shell.$_keyPrefix.confirmButton'),
                        size: SaButtonSize.sm,
                        mainAxisSize: MainAxisSize.min,
                        onPressed: (!_loading && listing != null)
                            ? () => Navigator.of(context).pop(listing.path)
                            : null,
                        child: const Text('选择当前目录'),
                      ),
                    ],
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildListBody(BuildContext context, List<FsEntryView> entries) {
    final theme = context.theme;
    if (_loading) {
      return const Center(
        child: AsyncLoadingIndicator(
          label: '正在加载目录…',
          size: SaSpinnerSize.sm,
          dimension: 22,
        ),
      );
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              FormErrorBanner.inline(
                message: _error!,
                messageKey: Key('shell.$_keyPrefix.error'),
                style: theme.typography.body.sm.copyWith(
                  color: theme.colors.destructive,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 10),
              SaButton.custom(
                variant: SaButtonVariant.outline,
                size: SaButtonSize.xs,
                mainAxisSize: MainAxisSize.min,
                onPressed: () => _load(null),
                child: const Text('返回主目录'),
              ),
            ],
          ),
        ),
      );
    }
    if (entries.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: SearchResultStatus(
            message: _filterController.text.trim().isNotEmpty
                ? '没有匹配的条目'
                : '当前目录下没有子文件夹，可直接点击「选择当前目录」',
            style: theme.typography.body.xs.copyWith(
              color: theme.colors.mutedForeground,
            ),
            textAlign: TextAlign.center,
          ),
        ),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.symmetric(vertical: 4),
      itemCount: entries.length,
      separatorBuilder: (_, _) =>
          AppDivider(color: context.visualTokens.hairline),
      itemBuilder: (context, index) {
        final entry = entries[index];
        final radius = BorderRadius.circular(AppVisualTokens.radiusSm);
        return FocusableInteractiveControl(
          key: Key('shell.$_keyPrefix.entry.${entry.name}'),
          borderRadius: radius,
          excludeSemantics: false,
          onTap: () => _load(entry.path),
          builder: (context, hovered, _) => DecoratedBox(
            decoration: BoxDecoration(
              color: hovered ? context.visualTokens.hover : Colors.transparent,
              borderRadius: radius,
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              child: Row(
                children: [
                  Icon(
                    entry.isGit ? LucideIcons.folderGit2 : LucideIcons.folder,
                    size: 16,
                    color: entry.isGit
                        ? theme.colors.primary
                        : theme.colors.mutedForeground,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      entry.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.typography.body.sm,
                    ),
                  ),
                  if (entry.isGit) ...[
                    const SizedBox(width: 6),
                    SaBadge.custom(
                      variant: SaBadgeVariant.neutral,
                      child: const Text('Git'),
                    ),
                  ],
                  const SizedBox(width: 8),
                  SaButton.custom(
                    key: Key('shell.$_keyPrefix.select.${entry.name}'),
                    variant: SaButtonVariant.outline,
                    size: SaButtonSize.xs,
                    mainAxisSize: MainAxisSize.min,
                    onPressed: () => Navigator.of(context).pop(entry.path),
                    child: const Text('选择'),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
