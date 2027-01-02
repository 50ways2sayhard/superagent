import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_ui/superagent_ui.dart';

import '../../../core/models/fs_models.dart';
import '../../../core/platform/system_fonts.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/widgets/app_icon_button.dart';
import '../../../core/widgets/app_tooltip.dart';
import '../../../core/widgets/focusable_interactive_control.dart';
import '../../../core/widgets/live_status_region.dart';
import '../state/git_diff_cubit.dart';

/// Collapsible right-hand PR Reviews side drawer listing GitHub review threads
/// with Unresolved / Outdated / Resolved tabs, click-to-jump navigation,
/// one-click Send to Agent, and admin-gated Resolve / Reopen actions.
class PrReviewDrawer extends StatelessWidget {
  final List<PrReviewThreadView> threads;
  final PrReviewFilter activeFilter;
  final int unresolvedCount;
  final int outdatedCount;
  final int resolvedCount;
  final bool loading;
  final String? errorText;
  final String? selectedThreadId;
  final Set<String> pendingThreadIds;
  final Set<String> autoFixDispatchedThreadIds;
  final Map<String, String> threadErrors;
  final bool canMutate;
  final bool autoFixEnabled;
  final bool truncated;
  final bool fullWidth;
  final ValueChanged<PrReviewFilter> onSelectFilter;
  final ValueChanged<PrReviewThreadView> onJumpToThread;
  final ValueChanged<PrReviewThreadView>? onSendToAgent;
  final void Function(PrReviewThreadView thread, bool resolved)?
  onToggleResolved;
  final VoidCallback onRefresh;
  final VoidCallback onClose;

  const PrReviewDrawer({
    super.key,
    required this.threads,
    required this.activeFilter,
    required this.unresolvedCount,
    required this.outdatedCount,
    required this.resolvedCount,
    this.loading = false,
    this.errorText,
    this.selectedThreadId,
    this.pendingThreadIds = const {},
    this.autoFixDispatchedThreadIds = const {},
    this.threadErrors = const {},
    this.canMutate = false,
    this.autoFixEnabled = false,
    this.truncated = false,
    this.fullWidth = false,
    required this.onSelectFilter,
    required this.onJumpToThread,
    this.onSendToAgent,
    this.onToggleResolved,
    required this.onRefresh,
    required this.onClose,
  });

  String _basename(String path) {
    final normalized = path.replaceAll('\\', '/');
    final idx = normalized.lastIndexOf('/');
    return idx >= 0 ? normalized.substring(idx + 1) : normalized;
  }

  @override
  Widget build(BuildContext context) {
    final sa = context.saTokens;
    final tokens = context.visualTokens;
    final theme = context.theme;

    return Container(
      key: const Key('shell.gitDiff.prReviewDrawer'),
      width: fullWidth ? null : 280,
      decoration: BoxDecoration(
        color: sa.surfaceContainerLow,
        border: fullWidth
            ? null
            : Border(left: BorderSide(color: sa.outlineVariant)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: sa.outlineVariant)),
            ),
            child: Row(
              children: [
                Icon(
                  LucideIcons.messageSquareText,
                  size: 14,
                  color: sa.onSurface,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'PR 评审',
                    style: theme.typography.body.xs.copyWith(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: sa.onSurface,
                    ),
                  ),
                ),
                AppIconButton(
                  key: const Key('shell.gitDiff.prReviewDrawerRefresh'),
                  semanticLabel: '刷新 PR 评审',
                  variant: SaButtonVariant.ghost,
                  size: SaButtonSize.xs,
                  onPress: loading ? null : onRefresh,
                  child: Icon(
                    LucideIcons.refreshCw,
                    size: 13,
                    color: sa.onSurfaceVariant,
                  ),
                ),
                const SizedBox(width: 2),
                AppIconButton(
                  key: const Key('shell.gitDiff.prReviewDrawerClose'),
                  semanticLabel: '关闭 PR 评审抽屉',
                  variant: SaButtonVariant.ghost,
                  size: SaButtonSize.xs,
                  onPress: onClose,
                  child: Icon(
                    LucideIcons.x,
                    size: 13,
                    color: sa.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 8, 8, 6),
            child: Container(
              padding: const EdgeInsets.all(2),
              decoration: BoxDecoration(
                color: sa.surfaceContainerHigh,
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
              ),
              child: Row(
                children: [
                  _FilterTab(
                    key: const Key('shell.gitDiff.prReviewTab.unresolved'),
                    label: '未解决 ($unresolvedCount)',
                    selected: activeFilter == PrReviewFilter.unresolved,
                    onTap: () => onSelectFilter(PrReviewFilter.unresolved),
                  ),
                  _FilterTab(
                    key: const Key('shell.gitDiff.prReviewTab.outdated'),
                    label: '已过时 ($outdatedCount)',
                    selected: activeFilter == PrReviewFilter.outdated,
                    onTap: () => onSelectFilter(PrReviewFilter.outdated),
                  ),
                  _FilterTab(
                    key: const Key('shell.gitDiff.prReviewTab.resolved'),
                    label: '已解决 ($resolvedCount)',
                    selected: activeFilter == PrReviewFilter.resolved,
                    onTap: () => onSelectFilter(PrReviewFilter.resolved),
                  ),
                ],
              ),
            ),
          ),
          if (truncated)
            Container(
              key: const Key('shell.gitDiff.prReviewDrawerTruncated'),
              margin: const EdgeInsets.fromLTRB(8, 0, 8, 6),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
              decoration: BoxDecoration(
                color: tokens.statusWarningSurface,
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
                border: Border.all(color: tokens.statusWarningBorder),
              ),
              child: Text(
                '部分评审线程或评论已截断，请在 GitHub 查看完整内容',
                style: theme.typography.body.xs.copyWith(
                  fontSize: 10.5,
                  color: tokens.statusWarning,
                ),
              ),
            ),
          if (errorText != null && errorText!.trim().isNotEmpty)
            Container(
              key: const Key('shell.gitDiff.prReviewDrawerError'),
              margin: const EdgeInsets.fromLTRB(8, 0, 8, 6),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              decoration: BoxDecoration(
                color: tokens.dangerSurface,
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
                border: Border.all(color: tokens.alertBorder),
              ),
              child: LiveStatusRegion(
                label: errorText!,
                kind: LiveStatusKind.alert,
                child: Text(
                  errorText!,
                  style: theme.typography.body.xs.copyWith(
                    fontSize: 11,
                    color: tokens.dangerText,
                  ),
                ),
              ),
            ),
          Expanded(
            child: loading && threads.isEmpty
                ? Center(
                    child: SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: sa.outline,
                      ),
                    ),
                  )
                : threads.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Text(
                        switch (activeFilter) {
                          PrReviewFilter.unresolved => '当前没有未解决的评审意见',
                          PrReviewFilter.outdated => '当前没有已过时的评审意见',
                          PrReviewFilter.resolved => '当前没有已解决的评审意见',
                        },
                        textAlign: TextAlign.center,
                        style: theme.typography.body.xs.copyWith(
                          color: tokens.textSecondary,
                        ),
                      ),
                    ),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.fromLTRB(8, 2, 8, 8),
                    itemCount: threads.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 6),
                    itemBuilder: (context, index) {
                      final thread = threads[index];
                      final root = thread.rootComment;
                      final author = root?.author ?? 'reviewer';
                      final preview = root?.body.trim() ?? '';
                      final line = thread.effectiveLine;
                      final locationLabel = line != null
                          ? '${_basename(thread.path)} :$line'
                          : _basename(thread.path);
                      final isSelected = selectedThreadId == thread.id;
                      final isBusy = pendingThreadIds.contains(thread.id);
                      final isQueued = autoFixDispatchedThreadIds.contains(
                        thread.id,
                      );
                      final itemError = threadErrors[thread.id];

                      return _PrReviewDrawerCardSurface(
                        isSelected: isSelected,
                        borderColor: isSelected
                            ? tokens.borderFocus
                            : sa.outlineVariant,
                        normalColor: sa.surface,
                        hoverColor: sa.surfaceContainer,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: FocusableInteractiveControl(
                                    key: Key(
                                      'shell.gitDiff.prReviewDrawerItem.${thread.id}',
                                    ),
                                    semanticLabel: '跳转到 $locationLabel',
                                    onTap: () => onJumpToThread(thread),
                                    borderRadius: BorderRadius.circular(
                                      AppVisualTokens.radiusSm,
                                    ),
                                    child: Text(
                                      locationLabel,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: buildMonoTextStyle(
                                        base: theme.typography.body.xs,
                                        fontSize: 11.5,
                                        color: sa.onSurface,
                                      ).copyWith(fontWeight: FontWeight.w600),
                                    ),
                                  ),
                                ),
                                if (onSendToAgent != null)
                                  AppTooltip(
                                    message: '发给 Agent',
                                    excludeFromSemantics: true,
                                    child: AppIconButton(
                                      key: Key(
                                        'shell.gitDiff.prReviewDrawerSend.${thread.id}',
                                      ),
                                      semanticLabel: '发给 Agent',
                                      variant: SaButtonVariant.ghost,
                                      size: SaButtonSize.xs,
                                      onPress: () => onSendToAgent!(thread),
                                      child: Icon(
                                        LucideIcons.wandSparkles,
                                        size: 13,
                                        color: sa.onSurfaceVariant,
                                      ),
                                    ),
                                  ),
                                if (canMutate && onToggleResolved != null)
                                  AppTooltip(
                                    message: thread.isResolved
                                        ? '重新打开'
                                        : '标记已解决',
                                    excludeFromSemantics: true,
                                    child: AppIconButton(
                                      key: Key(
                                        'shell.gitDiff.prReviewDrawerResolve.${thread.id}',
                                      ),
                                      semanticLabel: thread.isResolved
                                          ? '重新打开评审'
                                          : '解决评审',
                                      variant: SaButtonVariant.ghost,
                                      size: SaButtonSize.xs,
                                      onPress: isBusy
                                          ? null
                                          : () => onToggleResolved!(
                                              thread,
                                              !thread.isResolved,
                                            ),
                                      child: Icon(
                                        thread.isResolved
                                            ? LucideIcons.rotateCcw
                                            : LucideIcons.checkCircle2,
                                        size: 13,
                                        color: thread.isResolved
                                            ? sa.onSurfaceVariant
                                            : tokens.statusSuccess,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 3),
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    thread.comments.length > 1
                                        ? '@$author · ${thread.comments.length} 条回复'
                                        : '@$author',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.typography.body.xs.copyWith(
                                      fontSize: 11,
                                      color: tokens.textSecondary,
                                    ),
                                  ),
                                ),
                                if (isQueued)
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 5,
                                      vertical: 1,
                                    ),
                                    decoration: BoxDecoration(
                                      color: tokens.statusInfoSurface,
                                      borderRadius: BorderRadius.circular(
                                        AppVisualTokens.radius2xs,
                                      ),
                                      border: Border.all(
                                        color: tokens.statusInfoBorder,
                                      ),
                                    ),
                                    child: Text(
                                      '已排队',
                                      style: theme.typography.body.xs.copyWith(
                                        fontSize: 9.5,
                                        color: tokens.statusInfo,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                            if (preview.isNotEmpty) ...[
                              const SizedBox(height: 4),
                              Text(
                                preview,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: theme.typography.body.xs.copyWith(
                                  fontSize: 11.5,
                                  color: tokens.textPrimary,
                                  height: 1.35,
                                ),
                              ),
                            ],
                            if (itemError != null &&
                                itemError.trim().isNotEmpty) ...[
                              const SizedBox(height: 4),
                              Text(
                                itemError,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: theme.typography.body.xs.copyWith(
                                  fontSize: 10.5,
                                  color: tokens.dangerText,
                                ),
                              ),
                            ],
                          ],
                        ),
                      );
                    },
                  ),
          ),
          Container(
            key: const Key('shell.gitDiff.prReviewAutoFixFooter'),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: sa.outlineVariant)),
            ),
            child: Row(
              children: [
                Container(
                  width: 6,
                  height: 6,
                  decoration: BoxDecoration(
                    color: autoFixEnabled ? tokens.statusSuccess : sa.outline,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    autoFixEnabled ? 'Auto-fix 正在监听新的评审意见...' : 'Auto-fix 已关闭',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.typography.body.xs.copyWith(
                      fontSize: 11,
                      color: tokens.textSecondary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _FilterTab extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _FilterTab({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final sa = context.saTokens;
    final theme = context.theme;

    return Expanded(
      child: FocusableInteractiveControl(
        semanticLabel: label,
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 5),
          decoration: BoxDecoration(
            color: selected ? sa.surface : Colors.transparent,
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
          ),
          alignment: Alignment.center,
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.typography.body.xs.copyWith(
              fontSize: 10.5,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              color: selected ? sa.onSurface : sa.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }
}

class _PrReviewDrawerCardSurface extends StatefulWidget {
  final bool isSelected;
  final Color borderColor;
  final Color normalColor;
  final Color hoverColor;
  final Widget child;

  const _PrReviewDrawerCardSurface({
    required this.isSelected,
    required this.borderColor,
    required this.normalColor,
    required this.hoverColor,
    required this.child,
  });

  @override
  State<_PrReviewDrawerCardSurface> createState() =>
      _PrReviewDrawerCardSurfaceState();
}

class _PrReviewDrawerCardSurfaceState
    extends State<_PrReviewDrawerCardSurface> {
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
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: _hovered ? widget.hoverColor : widget.normalColor,
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
          border: Border.all(color: widget.borderColor),
        ),
        child: widget.child,
      ),
    );
  }
}
