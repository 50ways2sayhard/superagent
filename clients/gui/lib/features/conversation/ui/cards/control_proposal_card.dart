import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:forui/forui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/platform/system_fonts.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/widgets/action_feedback.dart';
import '../../../../core/widgets/editorial_card_primitives.dart';
import '../../../../core/widgets/focusable_interactive_control.dart';
import '../../../../core/widgets/form_error_banner.dart';
import '../../../../core/widgets/status_indicators.dart';
import '../../../connect/state/connection_bloc.dart';
import '../../../main_session/state/main_session_bloc.dart';
import '../../../shell/state/shell_layout_cubit.dart';
import '../../../shell/ui/ui_action_coordinator.dart';

class ControlProposalCard extends StatefulWidget {
  final ControlProposalCardMeta card;

  const ControlProposalCard({super.key, required this.card});

  @override
  State<ControlProposalCard> createState() => _ControlProposalCardState();
}

class _ControlProposalCardState extends State<ControlProposalCard> {
  bool _submitting = false;
  String? _error;
  ControlProposalCardMeta? _localOverride;

  ControlProposalCardMeta get _card {
    final local = _localOverride;
    if (local != null && local.proposalId == widget.card.proposalId) {
      return local;
    }
    return widget.card;
  }

  @override
  void didUpdateWidget(covariant ControlProposalCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.card.status != widget.card.status ||
        oldWidget.card.proposalId != widget.card.proposalId) {
      _localOverride = null;
      _error = null;
    }
  }

  Future<void> _confirm() async {
    final connBloc = context.read<ConnectionBloc?>();
    final mainSession = context.read<MainSessionBloc?>();
    if (connBloc?.state.isConnected != true ||
        mainSession == null ||
        _submitting) {
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      final updated = await mainSession.confirmProposal(_card.proposalId);
      if (!mounted || updated == null) return;
      final merged = _card.copyWith(
        status: updated.status,
        resolvedAt: updated.resolvedAt,
        resolvedBy: updated.resolvedBy,
      );
      setState(() {
        _submitting = false;
        _localOverride = merged;
      });
      ActionToastScope.maybeOf(context)?.showInfo('变更已应用');
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = formatHubError(e, fallbackPrefix: '应用变更失败');
      });
      mainSession.add(const MainSessionPolled());
    }
  }

  Future<void> _cancel() async {
    final connBloc = context.read<ConnectionBloc?>();
    final mainSession = context.read<MainSessionBloc?>();
    if (connBloc?.state.isConnected != true ||
        mainSession == null ||
        _submitting) {
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      final updated = await mainSession.cancelProposal(_card.proposalId);
      if (!mounted || updated == null) return;
      final merged = _card.copyWith(
        status: updated.status,
        resolvedAt: updated.resolvedAt,
        resolvedBy: updated.resolvedBy,
      );
      setState(() {
        _submitting = false;
        _localOverride = merged;
      });
      ActionToastScope.maybeOf(context)?.showInfo('已取消变更提案');
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = formatHubError(e, fallbackPrefix: '取消失败');
      });
      context.read<MainSessionBloc?>()?.add(const MainSessionPolled());
    }
  }

  String? _riskLabel(ControlProposalCardMeta c) {
    if (!c.isPending) return null;
    if (c.isTerminalCommand) return '命令执行';
    if (c.isDestructive) return '破坏性操作';
    return null;
  }

  String _statusLabel(String status) => switch (status) {
    'pending' => '待确认',
    'applied' => '已应用',
    'rejected' => '已取消',
    'expired' => '已过期',
    'stale' => '配置已冲突',
    _ => status,
  };

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final card = _card;
    final isDark = theme.colors.brightness == Brightness.dark;
    final statusLabel = _statusLabel(card.status);
    final (
      StatusTone statusTone,
      IconData? statusIconOverride,
    ) = switch (card.status) {
      'applied' => (StatusTone.success, null),
      'rejected' => (StatusTone.muted, FLucideIcons.circleX),
      'expired' => (StatusTone.warning, null),
      'stale' => (StatusTone.attention, null),
      _ => (
        StatusTone.attention,
        card.isTerminalCommand
            ? FLucideIcons.terminal
            : card.isDestructive
            ? FLucideIcons.triangleAlert
            : null,
      ),
    };
    final riskLabel = _riskLabel(card);
    final sourceTicketId = card.sourceTicketId?.trim();
    final hasSourceTicket = sourceTicketId != null && sourceTicketId.isNotEmpty;

    final Widget? sourceTicketChip = hasSourceTicket
        ? FocusableInteractiveControl(
            key: Key('shell.controlProposal.sourceTicket.${card.proposalId}'),
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
            semanticLabel: '来自工单 $sourceTicketId',
            onTap: () {
              final width = MediaQuery.sizeOf(context).width;
              UiActionCoordinator.dispatch(
                context,
                UiActionEvent(
                  actionId: 'proposal-source-${card.proposalId}',
                  kind: 'open_ticket',
                  label: '来自工单 $sourceTicketId',
                  payload: {'ticketId': sourceTicketId},
                  at: DateTime.now().millisecondsSinceEpoch,
                ),
                sizeClass: WindowSizeClass.fromWidth(width),
              );
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: tokens.hover,
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    FLucideIcons.ticket,
                    size: 11,
                    color: tokens.textSecondary,
                  ),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      '来自工单 $sourceTicketId',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.typography.body.xs.copyWith(
                        color: tokens.textSecondary,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          )
        : null;

    final pendingActions = card.isPending
        ? <Widget>[
            FButton(
              key: Key('shell.controlProposal.cancel.${card.proposalId}'),
              size: FButtonSizeVariant.xs,
              variant: FButtonVariant.outline,
              mainAxisSize: MainAxisSize.min,
              onPress: _submitting ? null : _cancel,
              child: const Text('取消'),
            ),
            FButton(
              key: Key('shell.controlProposal.confirm.${card.proposalId}'),
              size: FButtonSizeVariant.xs,
              variant: card.isDestructive
                  ? FButtonVariant.destructive
                  : FButtonVariant.primary,
              mainAxisSize: MainAxisSize.min,
              onPress: _submitting ? null : _confirm,
              child: Text(_submitting ? '应用中…' : '确认应用'),
            ),
          ]
        : const <Widget>[];

    return EditorialCardSurface(
      cardKey: Key('shell.controlProposal.${card.proposalId}'),
      variant: card.isPending
          ? EditorialCardVariant.elevated
          : EditorialCardVariant.soft,
      radius: 16.0,
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          EditorialMetaHeader(
            leading: StatusIcon(
              tone: statusTone,
              size: 13.5,
              iconOverride: statusIconOverride,
            ),
            statusLabel: statusLabel,
            statusKey: Key('shell.controlProposal.status.${card.proposalId}'),
            statusMuted: !card.isPending,
            extraWidgets: [
              if (riskLabel != null) ...[
                Text(
                  '·',
                  style: TextStyle(fontSize: 12, color: tokens.textTertiary),
                ),
                Text(
                  riskLabel,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: card.isDestructive
                        ? tokens.dangerText
                        : tokens.statusWarning,
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 10),
          Text(
            card.summary,
            style: theme.typography.body.md.copyWith(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              height: 1.35,
              color: tokens.textPrimary,
            ),
          ),
          if (card.diff.items.isNotEmpty) ...[
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: isDark ? tokens.codeBg : tokens.softCard,
                border: Border.all(color: tokens.hairline),
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (var i = 0; i < card.diff.items.length; i++) ...[
                    if (i > 0) const SizedBox(height: 10),
                    _diffItemRow(theme, tokens, card.diff.items[i]),
                  ],
                ],
              ),
            ),
          ],
          if (card.diff.warnings.isNotEmpty) ...[
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: BoxDecoration(
                color: tokens.statusWarningSurface,
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (var i = 0; i < card.diff.warnings.length; i++) ...[
                    if (i > 0) const SizedBox(height: 4),
                    Text(
                      '• ${card.diff.warnings[i]}',
                      style: theme.typography.body.xs.copyWith(
                        fontSize: 12.5,
                        height: 1.55,
                        color: tokens.textPrimary,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 10),
            FormErrorBanner.inline(
              message: _error!,
              style: theme.typography.body.xs.copyWith(
                height: 1.5,
                color: tokens.dangerText,
              ),
            ),
          ],
          if (hasSourceTicket || pendingActions.isNotEmpty) ...[
            const SizedBox(height: 12),
            EditorialCardFooter(
              leading: sourceTicketChip,
              actions: pendingActions,
            ),
          ],
        ],
      ),
    );
  }

  Widget _diffItemRow(
    FThemeData theme,
    AppVisualTokens tokens,
    ControlProposalDiffItem item,
  ) {
    final isCodeField = item.field == 'command' || item.field == 'cwd';
    final baseLineStyle = isCodeField
        ? buildMonoTextStyle(
            fontSize: 12.5,
            height: 1.65,
            color: theme.colors.foreground,
          )
        : theme.typography.body.sm.copyWith(
            fontSize: 12.5,
            height: 1.65,
            color: theme.colors.foreground,
          );
    if (item.snippet != null && item.snippet!.trim().isNotEmpty) {
      final rawLines = item.snippet!.split('\n');
      final lines = [
        for (final line in rawLines)
          if (line.trim().isNotEmpty) line,
      ];
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${item.field}（变更摘要）',
            style: theme.typography.body.xs.copyWith(
              fontWeight: FontWeight.w600,
              height: 1.4,
              color: theme.colors.mutedForeground,
            ),
          ),
          const SizedBox(height: 8),
          for (var i = 0; i < lines.length; i++) ...[
            if (i > 0) const SizedBox(height: 6),
            _diffSnippetLine(lines[i], style: baseLineStyle, tokens: tokens),
          ],
        ],
      );
    }
    final detail = item.before != null && item.after != null
        ? '${item.before} → ${item.after}'
        : item.after ?? item.before ?? '';
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: '${item.field}: ',
            style: theme.typography.body.sm.copyWith(
              fontSize: 12.5,
              height: 1.6,
              fontWeight: FontWeight.w600,
              color: theme.colors.mutedForeground,
            ),
          ),
          TextSpan(
            text: detail,
            style: isCodeField
                ? buildMonoTextStyle(
                    fontSize: 12.5,
                    height: 1.6,
                    color: theme.colors.foreground,
                  )
                : theme.typography.body.sm.copyWith(
                    fontSize: 12.5,
                    height: 1.6,
                    color: theme.colors.foreground,
                  ),
          ),
        ],
      ),
    );
  }

  Widget _diffSnippetLine(
    String line, {
    required TextStyle style,
    required AppVisualTokens tokens,
  }) {
    final isRemoved = line.startsWith('- ');
    final isAdded = line.startsWith('+ ');
    if (!isRemoved && !isAdded) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        child: Text(line, style: style),
      );
    }
    final bg = isRemoved ? tokens.diffRemovedSurface : tokens.diffAddedSurface;
    final markerColor = isRemoved
        ? tokens.diffRemovedMarker
        : tokens.diffAddedMarker;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            isRemoved ? '−' : '+',
            style: style.copyWith(
              fontWeight: FontWeight.w700,
              color: markerColor,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(child: Text(line.substring(2), style: style)),
        ],
      ),
    );
  }
}
