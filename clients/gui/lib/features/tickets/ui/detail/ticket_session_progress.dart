import 'package:material_ui/material_ui.dart';
import 'package:forui/forui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/platform/system_fonts.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/widgets/animated_disclosure.dart';
import '../../../../core/widgets/focusable_interactive_control.dart';
import '../../../../core/widgets/markdown_message_body.dart';
import '../../../../core/widgets/status_indicators.dart';
import '../../../conversation/ui/activity_widgets.dart';

enum _ToolFamily { command, read, edit, other }

_ToolFamily _toolFamily(String toolName) {
  final n = toolName.trim().toLowerCase();
  if (const {
    'bash',
    'shell',
    'exec',
    'command_execution',
    'run_command',
  }.contains(n)) {
    return _ToolFamily.command;
  }
  if (const {
    'read',
    'read_file',
    'file_read',
    'view',
    'cat',
    'grep',
    'glob',
    'search',
  }.contains(n)) {
    return _ToolFamily.read;
  }
  if (const {
    'edit',
    'edit_file',
    'multiedit',
    'multi_edit',
    'write',
    'write_file',
    'notebookedit',
    'file_change',
    'patch',
  }.contains(n)) {
    return _ToolFamily.edit;
  }
  return _ToolFamily.other;
}

/// What a settled run did, in one line: "运行了 12 个命令，读取了 2 个文件，并使用了 1 个其他工具".
String ticketSessionSummaryLine(List<TicketActivity> activities) {
  var commands = 0;
  var reads = 0;
  var edits = 0;
  var others = 0;
  for (final a in activities) {
    if (!a.isTool) continue;
    switch (_toolFamily(a.toolName)) {
      case _ToolFamily.command:
        commands++;
      case _ToolFamily.read:
        reads++;
      case _ToolFamily.edit:
        edits++;
      case _ToolFamily.other:
        others++;
    }
  }
  final parts = <String>[
    if (commands > 0) '运行了 $commands 个命令',
    if (reads > 0) '读取了 $reads 个文件',
    if (edits > 0) '修改了 $edits 个文件',
    if (others > 0) '使用了 $others 个其他工具',
  ];
  if (parts.isEmpty) return '${activities.length} 个过程步骤';
  if (parts.length == 1) return parts.single;
  return '${parts.sublist(0, parts.length - 1).join('，')}，并${parts.last}';
}

/// Splits a run's steps into one window per timeline reply: everything between
/// the previous reply (or the start of the ticket) and this reply, so every
/// step belongs to exactly one reply and its summary can sit right above that
/// reply. Steps after the last reply are the still-open turn.
({Map<int, List<TicketActivity>> byItem, List<TicketActivity> trailing})
splitActivitiesByReply(
  List<ConversationItemView> items,
  List<TicketActivity> activity,
) {
  final byItem = <int, List<TicketActivity>>{};
  var cursor = 0;
  var lower = -1;
  for (final item in items) {
    // An ask only opens a window; its steps belong to the reply that answers.
    if (item.isPerson) continue;
    final bucket = <TicketActivity>[];
    while (cursor < activity.length && activity[cursor].at <= item.at) {
      final step = activity[cursor];
      if (step.at > lower) bucket.add(step);
      cursor++;
    }
    if (bucket.isNotEmpty) byItem[item.id] = bucket;
    lower = item.at;
  }
  final trailing = cursor < activity.length
      ? activity.sublist(cursor)
      : const <TicketActivity>[];
  return (byItem: byItem, trailing: trailing);
}

/// The one line a finished run collapses to; tap it to replay every step.
class TicketSessionSummaryRow extends StatelessWidget {
  final String text;
  final bool expanded;
  final VoidCallback onTap;

  /// Overrides the row key so a second surface (e.g. the 对话 tab's settled
  /// footer) does not collide with the `执行过程` tab's row.
  final Key? rowKey;

  const TicketSessionSummaryRow({
    super.key,
    required this.text,
    required this.expanded,
    required this.onTap,
    this.rowKey,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    return FocusableInteractiveControl(
      key: rowKey ?? const Key('shell.execution.settledSummary'),
      borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
      expanded: expanded,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          children: [
            Icon(FLucideIcons.listChecks, size: 13, color: tokens.textTertiary),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                text,
                style: context.theme.typography.body.xs.copyWith(
                  fontSize: 12.5,
                  color: tokens.textSecondary,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: 6),
            AnimatedDisclosureChevron(
              expanded: expanded,
              size: 12,
              color: tokens.textTertiary,
            ),
          ],
        ),
      ),
    );
  }
}

/// Nested step list under a summary row: one hairline rail on the left plus an
/// indent, so replayed steps read as children of the summary they belong to.
class TicketSessionStepNest extends StatelessWidget {
  final Widget child;

  /// `false` leaves the steps at the top level: no summary row to nest under.
  final bool enabled;

  const TicketSessionStepNest({
    super.key,
    required this.child,
    this.enabled = true,
  });

  @override
  Widget build(BuildContext context) {
    if (!enabled) return child;
    return Padding(
      padding: const EdgeInsets.only(left: 7, top: 2),
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(
            left: BorderSide(color: context.visualTokens.hairline, width: 1),
          ),
        ),
        child: Padding(padding: const EdgeInsets.only(left: 13), child: child),
      ),
    );
  }
}

/// One step of a Ticket Session run, flat: narration reads as plain text and a
/// tool call is a single quiet line (icon · name · target). Tapping the line
/// opens what it actually ran — full command, diff/params, output, error — so
/// the timeline stays scannable without losing detail.
class TicketSessionStepRow extends StatefulWidget {
  final TicketActivity activity;

  /// This step is the one currently in flight.
  final bool live;
  final String? monoFontFamily;
  final double monoFontSize;

  const TicketSessionStepRow({
    super.key,
    required this.activity,
    this.live = false,
    this.monoFontFamily,
    this.monoFontSize = defaultMonoFontSize,
  });

  @override
  State<TicketSessionStepRow> createState() => _TicketSessionStepRowState();
}

class _TicketSessionStepRowState extends State<TicketSessionStepRow> {
  // Null until the reader flips it: a failed call opens on its own so the
  // error is never hidden behind a tap.
  bool? _expanded;
  bool _thinkingExpanded = false;

  TextStyle _mono(BuildContext context, {Color? color}) {
    return buildMonoTextStyle(
      fontFamilyOverride: widget.monoFontFamily,
      fontSize: (widget.monoFontSize - 1.5).clamp(10.0, 18.0),
      height: 1.45,
      color: color ?? context.visualTokens.textPrimary,
    );
  }

  Widget _detailBox({
    required Key boxKey,
    required String text,
    required Color color,
    double maxHeight = 320,
    Color? background,
    Color? border,
  }) {
    return Container(
      key: boxKey,
      width: double.infinity,
      constraints: BoxConstraints(maxHeight: maxHeight),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(6),
        border: border == null ? null : Border.all(color: border),
      ),
      child: SingleChildScrollView(
        child: SelectableText(text, style: _mono(context, color: color)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final act = widget.activity;
    return Padding(
      key: Key('shell.execution.step.${act.id}'),
      padding: const EdgeInsets.only(bottom: 6),
      child: switch (act.kind) {
        'thinking' => _buildThinking(context, act),
        'todo' => _buildTodo(context, act),
        'text' => _buildNarration(context, act),
        _ => _buildTool(context, act),
      },
    );
  }

  Widget _buildThinking(BuildContext context, TicketActivity act) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final meta = act.meta;
    final stillThinking =
        widget.live && (meta?.status == null || act.isRunning);
    final dur = stillThinking ? null : formatActivityDuration(meta?.durationMs);
    final hasThinkingText = meta?.hasThinkingText == true;
    final row = Row(
      children: [
        Icon(FLucideIcons.sparkles, size: 12, color: tokens.textTertiary),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            stillThinking ? '正在思考…' : '思考',
            style: theme.typography.body.xs.copyWith(
              fontStyle: FontStyle.italic,
              color: tokens.textSecondary,
            ),
          ),
        ),
        if (dur != null) ...[
          Text(
            dur,
            style: theme.typography.body.xs.copyWith(
              fontSize: 10.5,
              fontFamily: 'monospace',
              color: tokens.textTertiary,
            ),
          ),
          const SizedBox(width: 6),
        ],
        if (hasThinkingText)
          FocusableInteractiveControl(
            key: Key('shell.execution.thinkingToggle.${act.id}'),
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
            expanded: _thinkingExpanded,
            onTap: () => setState(() => _thinkingExpanded = !_thinkingExpanded),
            child: Text(
              _thinkingExpanded ? '收起思考' : '查看思考',
              style: theme.typography.body.xs.copyWith(
                fontSize: 11,
                color: theme.colors.primary,
              ),
            ),
          ),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        stillThinking ? Shimmer(child: row) : row,
        if (hasThinkingText)
          AnimatedDisclosure(
            key: ValueKey('thinking-${act.id}'),
            expanded: _thinkingExpanded,
            builder: (_) => Padding(
              padding: const EdgeInsets.only(top: 6, left: 18),
              child: Container(
                key: Key('shell.execution.thinkingBody.${act.id}'),
                width: double.infinity,
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: tokens.hover.withValues(alpha: 0.65),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: SelectableText(
                  meta!.thinkingText!,
                  style: theme.typography.body.xs.copyWith(
                    color: tokens.textSecondary,
                    height: 1.5,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildTodo(BuildContext context, TicketActivity act) {
    final tokens = context.visualTokens;
    return Row(
      children: [
        Icon(FLucideIcons.listChecks, size: 12, color: tokens.textTertiary),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            act.meta?.target ?? act.text,
            style: context.theme.typography.body.xs.copyWith(
              color: tokens.textSecondary,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    );
  }

  Widget _buildNarration(BuildContext context, TicketActivity act) {
    final theme = context.theme;
    return MarkdownMessageBody(
      data: act.text,
      style: theme.typography.body.xs.copyWith(
        fontSize: 12.5,
        height: 1.55,
        color: context.visualTokens.textPrimary,
      ),
    );
  }

  Widget _buildTool(BuildContext context, TicketActivity act) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final isDark = theme.colors.brightness == Brightness.dark;
    final meta = act.meta;
    final visual = activityToolVisual(act.toolName);
    final isError = meta?.isError == true;
    final isRunning = meta?.isRunning == true;
    final errorColor = statusToneColors(StatusTone.attention, tokens).color;
    final dur = formatActivityDuration(meta?.durationMs);
    final target = (meta?.target ?? '').replaceAll(RegExp(r'\s+'), ' ').trim();
    final hasInput = meta?.hasInputSummary == true;
    final hasOutput = meta?.hasOutput == true;
    final errorDetail = isError && (meta?.detail?.trim().isNotEmpty ?? false)
        ? meta!.detail!
        : null;
    final hasDetail =
        hasInput || hasOutput || errorDetail != null || target.isNotEmpty;
    final expanded = _expanded ?? isError;

    final row = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Icon(
            visual.icon,
            size: 13,
            color: isError ? errorColor : tokens.textTertiary,
          ),
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Text.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: act.toolName,
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    color: isError ? errorColor : tokens.textSecondary,
                  ),
                ),
                if (target.isNotEmpty) ...[
                  const TextSpan(text: '  '),
                  TextSpan(
                    text: target,
                    style: _mono(context, color: tokens.textTertiary),
                  ),
                ],
              ],
            ),
            style: theme.typography.body.xs.copyWith(fontSize: 12),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (dur != null) ...[
          const SizedBox(width: 6),
          Text(
            dur,
            style: theme.typography.body.xs.copyWith(
              fontSize: 10.5,
              fontFamily: 'monospace',
              color: isError ? errorColor : tokens.textTertiary,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
        if (isError) ...[
          const SizedBox(width: 4),
          Icon(FLucideIcons.circleAlert, size: 12, color: errorColor),
        ],
      ],
    );
    final liveRow = widget.live && isRunning ? Shimmer(child: row) : row;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (hasDetail)
          FocusableInteractiveControl(
            key: Key('shell.execution.stepToggle.${act.id}'),
            borderRadius: BorderRadius.circular(6),
            expanded: expanded,
            onTap: () => setState(() => _expanded = !expanded),
            builder: (context, hovered, _) => AnimatedContainer(
              duration: FocusableInteractiveControl.transitionDuration(context),
              decoration: BoxDecoration(
                color: hovered ? tokens.hover : Colors.transparent,
                borderRadius: BorderRadius.circular(6),
              ),
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: liveRow,
            ),
          )
        else
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: liveRow,
          ),
        AnimatedDisclosure(
          key: ValueKey('detail-${act.id}'),
          expanded: expanded,
          builder: (_) => Padding(
            padding: const EdgeInsets.only(left: 19, top: 4, bottom: 2),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (hasInput)
                  _detailBox(
                    boxKey: Key('shell.execution.inputBody.${act.id}'),
                    text: meta!.inputSummary!,
                    color: tokens.textSecondary,
                    background: tokens.hover.withValues(alpha: 0.55),
                  )
                else if (target.isNotEmpty)
                  _detailBox(
                    boxKey: Key('shell.execution.command.${act.id}'),
                    text: '\$ $target',
                    color: tokens.textPrimary,
                    background: tokens.hover.withValues(alpha: 0.55),
                  ),
                if (errorDetail != null) ...[
                  const SizedBox(height: 4),
                  _detailBox(
                    boxKey: Key('shell.execution.errorBody.${act.id}'),
                    text: errorDetail,
                    color: errorColor,
                    background: errorColor.withValues(
                      alpha: isDark ? 0.14 : 0.08,
                    ),
                    border: errorColor.withValues(alpha: 0.35),
                  ),
                ],
                if (hasOutput) ...[
                  const SizedBox(height: 4),
                  _detailBox(
                    boxKey: Key('shell.execution.outputBody.${act.id}'),
                    text: meta!.output!,
                    color: tokens.textPrimary,
                    maxHeight: 280,
                    background: tokens.hover.withValues(alpha: 0.55),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}
