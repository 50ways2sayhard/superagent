import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../../core/theme/app_theme.dart';

import 'package:material_ui/material_ui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/state/async_data_slice.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/widgets/action_feedback.dart';
import '../../../../core/widgets/animated_disclosure.dart';
import '../../../../core/widgets/app_divider.dart';
import '../../../../core/widgets/app_icon_button.dart';
import '../../../../core/widgets/async_state_widgets.dart';
import '../../../../core/widgets/dock_guardrails.dart';
import '../../../../core/widgets/dock_toolbar.dart';
import '../../../../core/widgets/focusable_interactive_control.dart';
import '../../../../core/widgets/layout_primitives.dart';
import '../../../../core/widgets/semantic_heading.dart';
import '../../state/ticket_detail_bloc.dart';
import '../../../../core/platform/system_fonts.dart';

import 'package:superagent_ui/superagent_ui.dart';

/// Reusable context snapshot viewer showing Token utilization, Prompt Cache
/// hit rate, Stable/Adaptive prompt zones, and admin main-session compaction.
///
/// Hosted both inside the Work stage's inline 4-tab [TicketInspectorPane] and
/// inside the Right Dock's pinned Active Context tab.
class ContextSnapshotView extends StatefulWidget {
  final TicketSummary? selectedTicket;
  final AsyncDataSlice<SessionContextView?>? _explicitContextSnapshotSlice;
  final SessionContextView? _contextSnapshotFallback;
  final bool _loadingContextFallback;
  final String? _contextErrorFallback;
  final String contextTarget;
  final bool compactingContext;
  final bool isAdmin;
  final String keyPrefix;

  const ContextSnapshotView({
    super.key,
    required this.selectedTicket,
    AsyncDataSlice<SessionContextView?>? contextSnapshotSlice,
    SessionContextView? contextSnapshot,
    required this.contextTarget,
    bool loadingContext = false,
    required this.compactingContext,
    String? contextError,
    this.isAdmin = false,
    this.keyPrefix = 'shell.inspector',
  }) : _explicitContextSnapshotSlice = contextSnapshotSlice,
       _contextSnapshotFallback = contextSnapshot,
       _loadingContextFallback = loadingContext,
       _contextErrorFallback = contextError;

  AsyncDataSlice<SessionContextView?> get contextSnapshotSlice =>
      _explicitContextSnapshotSlice ??
      AsyncDataSlice<SessionContextView?>(
        data: _contextSnapshotFallback,
        isLoading: _loadingContextFallback,
        hasLoaded: _contextSnapshotFallback != null,
        error: _contextErrorFallback,
      );

  SessionContextView? get contextSnapshot => contextSnapshotSlice.data;
  bool get loadingContext => contextSnapshotSlice.isLoading;
  String? get contextError => contextSnapshotSlice.error;

  @override
  State<ContextSnapshotView> createState() => _ContextSnapshotViewState();
}

class _ContextSnapshotViewState extends State<ContextSnapshotView> {
  final Set<String> _expandedContextSections = {};
  String? _autoFetchedContextKey;

  void _ensureContextLoaded(BuildContext context, TicketSummary? selected) {
    final effectiveTarget = selected == null ? 'main' : widget.contextTarget;
    final snap = widget.contextSnapshot;
    final key = '${selected?.id ?? "main"}:$effectiveTarget';
    if (_autoFetchedContextKey == key ||
        widget.loadingContext ||
        (snap != null &&
            ((effectiveTarget == 'main' && snap.target == 'main') ||
                (effectiveTarget == 'ticket' &&
                    selected != null &&
                    snap.target == selected.id)))) {
      return;
    }
    _autoFetchedContextKey = key;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      context.read<TicketDetailBloc?>()?.add(
        TicketContextRequested(target: effectiveTarget),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final selected = widget.selectedTicket;
    _ensureContextLoaded(context, selected);

    final theme = context.theme;
    final tokens = context.visualTokens;
    final slice = widget.contextSnapshotSlice;
    final effectiveTarget = selected == null ? 'main' : widget.contextTarget;

    final prefix = widget.keyPrefix;
    final compactKey = prefix == 'shell.inspector'
        ? const Key('shell.context.compactMainSession')
        : Key('$prefix.compactMainSession');

    return Column(
      key: Key('$prefix.contextTab'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DockToolbar(
          key: Key('$prefix.contextToolbar'),
          leading: selected != null
              ? Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: AlignmentDirectional.centerStart,
                    child: SegmentedPillControl<String>(
                      items: [
                        SegmentedPillItem<String>(
                          value: 'ticket',
                          label: '当前工单',
                          key: Key('$prefix.contextTarget.ticket'),
                        ),
                        SegmentedPillItem<String>(
                          value: 'main',
                          label: '主会话',
                          key: Key('$prefix.contextTarget.main'),
                        ),
                      ],
                      selected: effectiveTarget,
                      onSelected: (target) {
                        _autoFetchedContextKey = '${selected.id}:$target';
                        context.read<TicketDetailBloc?>()?.add(
                          TicketContextRequested(target: target),
                        );
                      },
                    ),
                  ),
                )
              : SemanticHeading(
                  level: 2,
                  child: Text(
                    '主会话上下文',
                    key: Key('$prefix.contextTarget.main'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.typography.body.xs.copyWith(
                      fontWeight: FontWeight.w600,
                      color: theme.colors.mutedForeground,
                    ),
                  ),
                ),
          trailingActions: [
            if (effectiveTarget == 'main' && widget.isAdmin)
              DockToolbarAction(
                key: compactKey,
                icon: LucideIcons.minimize2,
                label: '压缩上下文',
                tooltip: '手动压缩主会话历史（保留核心定论与 L0 状态简报）',
                semanticLabel: '压缩上下文',
                showLabelInRegular: true,
                loading: widget.compactingContext,
                onPress: widget.compactingContext
                    ? null
                    : () => unawaited(_handleCompactMainSession(context)),
              ),
            DockToolbarAction(
              key: Key('$prefix.contextRefresh'),
              icon: LucideIcons.refreshCw,
              label: '刷新上下文快照',
              semanticLabel: '刷新上下文快照',
              onPress: widget.loadingContext
                  ? null
                  : () => context.read<TicketDetailBloc?>()?.add(
                      TicketContextRequested(target: effectiveTarget),
                    ),
            ),
          ],
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 16),
            children: [
              AsyncSliceSection<SessionContextView?>(
                slice: slice,
                isEmpty: (s) => s == null,
                errorTitle: '加载上下文快照失败',
                staleErrorTitle: '上下文快照刷新失败',
                errorCardKey: Key('$prefix.contextErrorBanner'),
                retryButtonKey: Key('$prefix.contextErrorRetry'),
                staleBannerKey: Key('$prefix.contextStaleError'),
                onRetry: () => context.read<TicketDetailBloc?>()?.add(
                  TicketContextRequested(target: effectiveTarget),
                ),
                loadingBuilder: (_) => const Padding(
                  padding: EdgeInsets.symmetric(vertical: 24),
                  child: Center(
                    child: AsyncLoadingIndicator(label: '正在加载上下文快照…'),
                  ),
                ),
                emptyBuilder: (_) => Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: tokens.card,
                    borderRadius: BorderRadius.circular(
                      AppVisualTokens.radiusSm,
                    ),
                    border: Border.all(color: tokens.borderSubtle),
                  ),
                  child: Text(
                    '点击右上角刷新按钮加载当前会话上下文分段与 Token 水位。',
                    style: theme.typography.body.xs.copyWith(
                      color: theme.colors.mutedForeground,
                    ),
                  ),
                ),
                contentBuilder: (context, snap) {
                  if (snap == null) return const SizedBox.shrink();
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _buildTokenBarCard(context, snap),
                      const SizedBox(height: 14),
                      _buildContextZoneCard(
                        context,
                        zoneKey: Key('$prefix.contextZone.stable'),
                        zoneId: 'stable',
                        title: 'Stable · 缓存前缀',
                        subtitle: '高度稳定，最大化 Prompt Cache 命中',
                        accentColor: tokens.statusSuccess,
                        zone: snap.stable,
                      ),
                      const SizedBox(height: 14),
                      _buildContextZoneCard(
                        context,
                        zoneKey: Key('$prefix.contextZone.adaptive'),
                        zoneId: 'adaptive',
                        title: 'Adaptive · 动态尾部',
                        subtitle: '按回合变化，置于前缀之后',
                        accentColor: tokens.statusInfo,
                        zone: snap.adaptive,
                      ),
                    ],
                  );
                },
              ),
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _handleCompactMainSession(BuildContext context) async {
    final detailBloc = context.read<TicketDetailBloc?>();
    await DockActionConfirm.confirmAndRun(
      context,
      title: '压缩主会话上下文？',
      description: '将压缩当前主会话历史，仅保留核心定论与 L0 状态简报；压缩后的历史明细无法恢复。',
      confirmLabel: '压缩上下文',
      destructive: true,
      busy: widget.compactingContext,
      isBusy: () => widget.compactingContext,
      confirmButtonKey: const Key('shell.context.confirmCompactMainSession'),
      onConfirmed: () {
        if (detailBloc == null || detailBloc.isClosed) return;
        detailBloc.add(const TicketMainContextCompactRequested());
      },
    );
  }

  Widget _buildTokenBarCard(BuildContext context, SessionContextView snap) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final ratio = snap.utilizationRatio.clamp(0.0, 1.0);
    final barColor = ratio > 0.85
        ? tokens.dangerText
        : ratio > 0.65
        ? tokens.statusWarning
        : theme.colors.primary;
    final metaParts = <String>[
      if (snap.modelId != null && snap.modelId!.isNotEmpty) snap.modelId!,
      if (snap.role != null && snap.role!.isNotEmpty)
        snap.role!
      else
        snap.target,
    ];
    return Container(
      key: Key('${widget.keyPrefix}.contextTokenBar'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: tokens.card,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: double.infinity,
            child: Wrap(
              spacing: 8,
              runSpacing: 4,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  'Token 水位',
                  style: theme.typography.body.xs.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  '${(snap.utilizationRatio * 100).toStringAsFixed(1)}%',
                  style: theme.typography.body.sm.copyWith(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: barColor,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          SaProgress(
            value: ratio,
            showPercentage: false,
            height: 5,
            trackColor: tokens.hairline,
            fillColor: barColor,
          ),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: Wrap(
              spacing: 8,
              runSpacing: 4,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  '${_formatTokenCount(snap.estimatedTokens)} / ${_formatTokenCount(snap.contextWindow)}',
                  style: theme.typography.body.xs.copyWith(
                    fontSize: 11.5,
                    color: theme.colors.mutedForeground,
                  ),
                ),
                if (snap.cacheStats != null)
                  Container(
                    key: Key('${widget.keyPrefix}.contextCacheBadge'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: tokens.statusSuccessSurface,
                      borderRadius: BorderRadius.circular(
                        AppVisualTokens.radius2xs,
                      ),
                    ),
                    child: Text(
                      '缓存命中 ${(snap.cacheStats!.hitRate * 100).round()}%',
                      style: theme.typography.body.xs.copyWith(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w500,
                        color: tokens.statusSuccess,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          if (metaParts.isNotEmpty) ...[
            const SizedBox(height: 7),
            Row(
              children: [
                Icon(
                  LucideIcons.cpu,
                  size: 11,
                  color: theme.colors.mutedForeground,
                ),
                const SizedBox(width: 5),
                Expanded(
                  child: Text(
                    metaParts.join(' · '),
                    style: theme.typography.body.xs.copyWith(
                      fontSize: 11,
                      color: theme.colors.mutedForeground,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildContextZoneCard(
    BuildContext context, {
    required Key zoneKey,
    required String zoneId,
    required String title,
    required String subtitle,
    required Color accentColor,
    required ContextZoneView zone,
  }) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    return Column(
      key: zoneKey,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(2, 0, 2, 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: accentColor,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      title,
                      style: theme.typography.body.xs.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  Text(
                    '${_formatTokenCount(zone.totalTokens)} tok',
                    style: theme.typography.body.xs.copyWith(
                      fontSize: 11,
                      color: theme.colors.mutedForeground,
                    ),
                  ),
                ],
              ),
              Padding(
                padding: const EdgeInsets.only(left: 13, top: 2),
                child: Text(
                  subtitle,
                  style: theme.typography.body.xs.copyWith(
                    fontSize: 10.5,
                    color: theme.colors.mutedForeground,
                  ),
                ),
              ),
            ],
          ),
        ),
        if (zone.sections.isNotEmpty)
          Container(
            decoration: BoxDecoration(
              color: tokens.card,
              borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
            ),
            foregroundDecoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
              border: Border.all(color: tokens.borderSubtle),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < zone.sections.length; i++)
                  () {
                    final sec = zone.sections[i];
                    final secKey = '$zoneId:${sec.id}';
                    final expanded = _expandedContextSections.contains(secKey);
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (i > 0) AppDivider(),
                        FocusableInteractiveControl(
                          key: Key(
                            '${widget.keyPrefix}.contextSection.$zoneId.${sec.id}',
                          ),
                          button: true,
                          expanded: expanded,
                          excludeSemantics: false,
                          onTap: () => setState(() {
                            if (expanded) {
                              _expandedContextSections.remove(secKey);
                            } else {
                              _expandedContextSections.add(secKey);
                            }
                          }),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 8,
                            ),
                            child: Row(
                              children: [
                                AnimatedDisclosureChevron(
                                  expanded: expanded,
                                  size: 13,
                                  color: theme.colors.mutedForeground,
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text.rich(
                                    TextSpan(
                                      children: [
                                        TextSpan(
                                          text: sec.label,
                                          style: theme.typography.body.xs
                                              .copyWith(
                                                fontSize: 12,
                                                fontWeight: FontWeight.w500,
                                                color: theme.colors.foreground,
                                              ),
                                        ),
                                        TextSpan(
                                          text: '  ${sec.id}',
                                          style: buildMonoTextStyle(
                                            base: theme.typography.body.xs,
                                            fontSize: 10.5,
                                            color: theme.colors.mutedForeground,
                                          ),
                                        ),
                                      ],
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  '${sec.tokens} tok',
                                  style: theme.typography.body.xs.copyWith(
                                    fontSize: 10.5,
                                    color: theme.colors.mutedForeground,
                                  ),
                                ),
                                const SizedBox(width: 2),
                                AppIconButton(
                                  key: Key(
                                    '${widget.keyPrefix}.contextCopy.$zoneId.${sec.id}',
                                  ),
                                  semanticLabel: '复制此段内容',
                                  variant: SaButtonVariant.ghost,
                                  size: SaButtonSize.xs,
                                  onPress: () {
                                    Clipboard.setData(
                                      ClipboardData(text: sec.text),
                                    );
                                    ActionToastScope.maybeOf(context)
                                        ?.showInfo('已复制「${sec.label}」');
                                  },
                                  child: Icon(
                                    LucideIcons.copy,
                                    size: 11,
                                    color: theme.colors.mutedForeground,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        AnimatedDisclosure(
                          key: ValueKey('ctx-section-$secKey'),
                          expanded: expanded,
                          builder: (_) => Padding(
                            padding: const EdgeInsets.fromLTRB(26, 0, 10, 10),
                            child: Container(
                              padding: const EdgeInsets.all(8),
                              decoration: BoxDecoration(
                                color: tokens.panel,
                                borderRadius: BorderRadius.circular(
                                  AppVisualTokens.radiusXs,
                                ),
                                border: Border.all(color: tokens.borderSubtle),
                              ),
                              child: SelectableText(
                                sec.text,
                                style: buildMonoTextStyle(
                                  base: theme.typography.body.xs,
                                  fontSize: 11,
                                  height: 1.45,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    );
                  }(),
              ],
            ),
          ),
      ],
    );
  }

  String _formatTokenCount(int n) {
    if (n >= 1000000) return '${(n / 1000000).toStringAsFixed(1)}M';
    if (n >= 1000) return '${(n / 1000).toStringAsFixed(1)}k';
    return '$n';
  }
}
