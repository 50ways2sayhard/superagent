import 'package:material_ui/material_ui.dart';
import 'package:forui/forui.dart';

import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/models/hub_models.dart';
import '../../../core/widgets/animated_disclosure.dart';
import '../../../core/widgets/app_icon_button.dart';
import '../../../core/widgets/app_tooltip.dart';
import '../../../core/widgets/copy_button.dart';
import '../../../core/widgets/formatting.dart';
import '../../../core/widgets/layout_primitives.dart';
import '../../../core/widgets/markdown_message_body.dart';
import '../../../core/widgets/quote_intent_scope.dart';
import '../../../core/widgets/status_indicators.dart';
import '../../../core/models/composer_reply_target.dart';
import '../state/card_summary_formatter.dart';

/// Strips a redundant leading [stepTag] echo from a child-report summary when
/// [stepTag] is already rendered directly in the receipt's metadata prefix.
String cleanChildReportReceiptSummary(String raw, {String? stepTag}) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return '';
  final tag = stepTag?.trim();
  if (tag == null || tag.isEmpty) return trimmed;

  var result = trimmed;
  if (result.startsWith(tag)) {
    final rest = result.substring(tag.length);
    final match = RegExp(r'^(?:\s+[-—:：·]?\s*|[:：·—]+\s*)(.+)$')
        .firstMatch(rest);
    if (match != null) {
      final stripped = match.group(1)!.trim();
      if (stripped.isNotEmpty) result = stripped;
    }
  }

  // Some upstream receipts also echo the step tag a second time later in the
  // same line (e.g. "PASS · s8_svr_account_verify PASS") — the header above
  // already shows the tag once, so drop everything from the second echo on.
  final repeat = RegExp('[·:：\\-—]\\s*${RegExp.escape(tag)}\\b')
      .firstMatch(result);
  if (repeat != null && repeat.start > 0) {
    final head = result.substring(0, repeat.start).trim();
    if (head.isNotEmpty) result = head;
  }
  return result;
}

/// Option A collapsed 1-line receipt tile for `origin == child_report` entries
/// in Plan and Main channels. Renders collapsed by default so intermediate
/// child-ticket reports do not compete with direct orchestrator replies, while
/// expanding in-place on tap to inspect the full markdown output.
class ChildReportReceiptTile extends StatefulWidget {
  final ConversationItemView item;
  final String? avatar;
  final String? stepKey;
  final String? stepTitle;
  final Key? bubbleKey;
  final bool highlighted;
  final VoidCallback? onOpenTicket;
  final VoidCallback? onReply;
  final Key? replyButtonKey;
  final ComposerReplyTarget? quoteTarget;

  const ChildReportReceiptTile({
    super.key,
    required this.item,
    this.avatar,
    this.stepKey,
    this.stepTitle,
    this.bubbleKey,
    this.highlighted = false,
    this.onOpenTicket,
    this.onReply,
    this.replyButtonKey,
    this.quoteTarget,
  });

  @override
  State<ChildReportReceiptTile> createState() => _ChildReportReceiptTileState();
}

class _ChildReportReceiptTileState extends State<ChildReportReceiptTile> {
  bool _expanded = false;

  String _statusLabel(String? raw) => switch (raw) {
    'waiting' => '待补充',
    'blocked' => '受阻',
    'failed' => '失败',
    'dropped' => '已放弃',
    _ => '已完成',
  };

  bool _isDangerStatus(String? raw) =>
      raw == 'blocked' || raw == 'failed' || raw == 'dropped';

  bool _isWarningStatus(String? raw) => raw == 'waiting';

  String _oneLineSummary() {
    final metaSummary = widget.item.originMeta?.summary?.trim();
    if (metaSummary != null && metaSummary.isNotEmpty) return metaSummary;
    final cleaned = formatCardSummaryMarkdown(widget.item.text, maxLines: 1)
        .replaceAll('**', '')
        .replaceAll('`', '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return cleaned.isNotEmpty ? cleaned : widget.item.text.trim();
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final item = widget.item;
    final speakerLabel = item.isRole
        ? (item.role ?? item.author)
        : (item.author == 'router' ? 'SuperAgent' : item.author);
    final effectiveStepKey = widget.stepKey?.trim().isNotEmpty == true
        ? widget.stepKey!.trim()
        : item.originMeta?.stepKey?.trim();
    final effectiveTicketId =
        item.ticketId?.trim() ?? item.originMeta?.ticketId?.trim();
    final stepTag = (effectiveStepKey != null && effectiveStepKey.isNotEmpty)
        ? effectiveStepKey
        : (effectiveTicketId != null && effectiveTicketId.isNotEmpty
              ? effectiveTicketId
              : null);
    final statusText = _statusLabel(item.status);
    final danger = _isDangerStatus(item.status);
    final warning = _isWarningStatus(item.status);
    final summary = cleanChildReportReceiptSummary(
      _oneLineSummary(),
      stepTag: stepTag,
    );
    final timeText = formatMessageTime(item.at);
    final borderRadius = BorderRadius.circular(AppVisualTokens.radiusMd);

    final statusTone = danger
        ? StatusTone.attention
        : warning
        ? StatusTone.warning
        : StatusTone.success;
    final statusColor = danger
        ? tokens.dangerText
        : warning
        ? tokens.statusWarning
        : tokens.textTertiary;

    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        key: widget.bubbleKey ?? Key('shell.conversation.${item.id}'),
        foregroundDecoration: highlightOverlayDecoration(
          context,
          borderRadius: borderRadius,
          highlighted: widget.highlighted,
        ),
        child: Column(
          key: Key('shell.conversation.childReport.${item.id}'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Material(
              type: MaterialType.transparency,
              borderRadius: borderRadius,
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                key: Key('shell.conversation.childReport.toggle.${item.id}'),
                onTap: () => setState(() => _expanded = !_expanded),
                borderRadius: borderRadius,
                hoverColor: tokens.hover,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      StatusIcon(tone: statusTone, size: 13.5, slotSize: 16),
                      const SizedBox(width: 8),
                      Text(
                        speakerLabel,
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.25,
                          leadingDistribution: TextLeadingDistribution.even,
                          fontWeight: FontWeight.w600,
                          color: tokens.textSecondary,
                        ),
                      ),
                      if (stepTag != null) ...[
                        const SizedBox(width: 4),
                        Text(
                          '· $stepTag',
                          style: TextStyle(
                            fontSize: 11.5,
                            height: 1.25,
                            leadingDistribution: TextLeadingDistribution.even,
                            color: tokens.textTertiary,
                          ),
                        ),
                      ],
                      const SizedBox(width: 6),
                      Text(
                        statusText,
                        style: TextStyle(
                          fontSize: 11.5,
                          height: 1.25,
                          leadingDistribution: TextLeadingDistribution.even,
                          fontWeight: FontWeight.w500,
                          color: statusColor,
                        ),
                      ),
                      if (summary.isNotEmpty) ...[
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            summary,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.5,
                              height: 1.3,
                              color: tokens.textPrimary,
                            ),
                          ),
                        ),
                      ] else
                        const Spacer(),
                      if (timeText != null) ...[
                        const SizedBox(width: 8),
                        Text(
                          timeText,
                          key: Key('shell.conversation.time.${item.id}'),
                          style: TextStyle(
                            fontSize: 11,
                            height: 1.2,
                            color: tokens.textTertiary,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                      if (widget.onOpenTicket != null) ...[
                        const SizedBox(width: 4),
                        AppTooltip(
                          message: widget.stepTitle?.isNotEmpty == true
                              ? '打开工单 · ${widget.stepTitle}'
                              : '查看工单详情',
                          excludeFromSemantics: true,
                          child: CompactInteractiveChip(
                            key: Key(
                              'plans.detail.conversation.ticketChip.${item.id}',
                            ),
                            onTap: widget.onOpenTicket,
                            borderRadius: BorderRadius.circular(5),
                            semanticLabel: widget.stepTitle?.isNotEmpty == true
                                ? '打开工单 · ${widget.stepTitle}'
                                : '查看工单详情',
                            builder: (context, hovered, _) => Container(
                              padding: const EdgeInsets.all(3),
                              decoration: BoxDecoration(
                                color: hovered
                                    ? tokens.hover
                                    : Colors.transparent,
                                borderRadius: BorderRadius.circular(5),
                              ),
                              child: Icon(
                                FLucideIcons.squareArrowOutUpRight,
                                size: 12.5,
                                color: tokens.textTertiary,
                              ),
                            ),
                          ),
                        ),
                      ],
                      const SizedBox(width: 2),
                      AnimatedDisclosureChevron(
                        expanded: _expanded,
                        style: DisclosureChevronStyle.downToUp,
                        size: 13.5,
                        color: tokens.textTertiary,
                      ),
                    ],
                  ),
                ),
              ),
            ),
            AnimatedDisclosure(
              expanded: _expanded,
              builder: (_) {
                final bodyWidget = MarkdownMessageBody(
                  data: item.text,
                  style: theme.typography.body.sm.copyWith(
                    fontSize: 13.5,
                    height: 1.55,
                    color: tokens.textPrimary,
                  ),
                );
                return Padding(
                  key: Key('shell.conversation.childReport.body.${item.id}'),
                  padding: const EdgeInsets.fromLTRB(36, 2, 12, 10),
                  child: Container(
                    padding: const EdgeInsets.only(left: 10),
                    decoration: BoxDecoration(
                      border: Border(
                        left: BorderSide(color: tokens.hairline, width: 2),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (widget.quoteTarget != null)
                          QuoteSourceScope(
                            target: widget.quoteTarget!,
                            child: bodyWidget,
                          )
                        else
                          bodyWidget,
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            CopyButton(
                              key: Key('shell.conversation.copy.${item.id}'),
                              text: item.text,
                            ),
                            if (widget.onReply != null) ...[
                              const SizedBox(width: 2),
                              AppIconButton(
                                key: widget.replyButtonKey,
                                semanticLabel: '回复',
                                variant: FButtonVariant.ghost,
                                size: FButtonSizeVariant.xs,
                                onPress: widget.onReply,
                                child: const Icon(
                                  FLucideIcons.messageCircleReply,
                                  size: 13,
                                ),
                              ),
                            ],
                            if (widget.onOpenTicket != null) ...[
                              const SizedBox(width: 6),
                              FButton(
                                variant: FButtonVariant.outline,
                                size: FButtonSizeVariant.xs,
                                mainAxisSize: MainAxisSize.min,
                                onPress: widget.onOpenTicket,
                                child: const Text('查看完整工单'),
                              ),
                            ],
                          ],
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}
