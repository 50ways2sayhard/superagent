import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:forui/forui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/ui_labels.dart';
import '../../../../core/widgets/animated_disclosure.dart';
import '../../../../core/widgets/focusable_interactive_control.dart';
import '../../../../core/widgets/run_timing_bar.dart';
import '../../state/ticket_detail_bloc.dart';

/// Shared routing explanation card rendering outcome, reason, and note.
class TicketRoutingWhyCard extends StatelessWidget {
  final WhyExplanation why;

  const TicketRoutingWhyCard({super.key, required this.why});

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    return FCard(
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '分单结论：${whyOutcomeLabel(why.outcome)}',
              style: theme.typography.body.xs.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            if (why.reason != null && why.reason!.trim().isNotEmpty) ...[
              const SizedBox(height: 2),
              Text('判断依据：${why.reason}', style: theme.typography.body.xs),
            ],
            if (why.note != null && why.note!.trim().isNotEmpty)
              Text('说明：${why.note}', style: theme.typography.body.xs),
          ],
        ),
      ),
    );
  }
}

/// Shared run analysis panel rendering timing bar, side effects, and step list.
class TicketRunAnalysisPanel extends StatelessWidget {
  final String assignmentId;
  final RunAnalysisView analysis;
  final bool stepsExpanded;
  final VoidCallback onToggleSteps;
  final String disclosureKeyPrefix;

  const TicketRunAnalysisPanel({
    super.key,
    required this.assignmentId,
    required this.analysis,
    required this.stepsExpanded,
    required this.onToggleSteps,
    required this.disclosureKeyPrefix,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final tb = analysis.timingBreakdown;
    final hasTiming = tb.totalMs > 0;
    final hasEffects = analysis.effects.isNotEmpty;
    final hasSteps = analysis.steps.isNotEmpty;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (hasTiming)
          RunTimingBar(
            key: Key('shell.inspector.runTiming.$assignmentId'),
            timing: tb,
          ),
        if (hasEffects) ...[
          if (hasTiming) const SizedBox(height: 6),
          Wrap(
            key: Key('shell.inspector.runEffects.$assignmentId'),
            spacing: 4,
            runSpacing: 4,
            children: [
              for (final eff in analysis.effects)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: eff.failed ? tokens.dangerSurface : tokens.hover,
                    borderRadius: BorderRadius.circular(4),
                    border: Border.all(
                      color: eff.failed
                          ? tokens.alertBorder
                          : tokens.borderSubtle,
                    ),
                  ),
                  child: Text(
                    '${eff.kind}: ${eff.target}${eff.count > 1 ? ' ×${eff.count}' : ''}${eff.failed ? ' [失败]' : ''}',
                    style: theme.typography.body.xs.copyWith(
                      fontFamily: 'monospace',
                      fontSize: 10.5,
                      color: eff.failed
                          ? tokens.dangerText
                          : theme.colors.foreground,
                    ),
                  ),
                ),
            ],
          ),
        ],
        if (hasSteps) ...[
          if (hasTiming || hasEffects) const SizedBox(height: 6),
          FocusableInteractiveControl(
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
            expanded: stepsExpanded,
            onTap: onToggleSteps,
            child: Text(
              stepsExpanded
                  ? '收起步骤明细 (${analysis.stepCount})'
                  : '展开步骤明细 (${analysis.stepCount})',
              style: theme.typography.body.xs.copyWith(
                fontSize: 11,
                color: theme.colors.primary,
              ),
            ),
          ),
          AnimatedDisclosure(
            key: ValueKey('$disclosureKeyPrefix-$assignmentId'),
            expanded: stepsExpanded,
            builder: (_) => Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final step in analysis.steps)
                    Text(
                      '${step.index}. [${step.kind}] ${step.label}${step.failed ? ' (失败)' : ''}',
                      style: theme.typography.body.xs.copyWith(
                        fontFamily: 'monospace',
                        fontSize: 10.5,
                        color: step.failed
                            ? theme.colors.destructive
                            : tokens.textSecondary,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// Shared expandable raw JSON disclosure for trace entries.
class TicketRawJsonDisclosure extends StatelessWidget {
  final Map<String, dynamic> data;
  final bool expanded;
  final VoidCallback onToggle;
  final Key? toggleKey;
  final Key? disclosureKey;

  const TicketRawJsonDisclosure({
    super.key,
    required this.data,
    required this.expanded,
    required this.onToggle,
    this.toggleKey,
    this.disclosureKey,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        FocusableInteractiveControl(
          key: toggleKey,
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
          expanded: expanded,
          onTap: onToggle,
          child: Text(
            expanded ? '收起原始数据' : '查看原始数据',
            style: theme.typography.body.xs.copyWith(
              fontSize: 11,
              color: theme.colors.primary,
            ),
          ),
        ),
        AnimatedDisclosure(
          key: disclosureKey,
          expanded: expanded,
          builder: (_) => Padding(
            padding: const EdgeInsets.only(top: 4),
            child: SelectableText(
              const JsonEncoder.withIndent('  ').convert(data),
              style: theme.typography.body.xs.copyWith(
                fontFamily: 'monospace',
                fontSize: 10.5,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Shared quality feedback chip bar and confirmation display.
class TicketQualityFeedbackBar extends StatelessWidget {
  static const List<String> feedbackLabels = [
    'correct',
    'false_wake',
    'missed_wake',
    'bad_output',
  ];

  final String ticketId;
  final Set<String> submittedLabels;
  final String buttonKeyPrefix;
  final void Function(String label, String displayLabel)? onFeedbackSubmitted;

  const TicketQualityFeedbackBar({
    super.key,
    required this.ticketId,
    required this.submittedLabels,
    required this.buttonKeyPrefix,
    this.onFeedbackSubmitted,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final label in feedbackLabels)
              () {
                final submitted = submittedLabels.contains(label);
                final displayLabel = feedbackLabelText(label);
                return FButton(
                  key: Key('$buttonKeyPrefix.$label'),
                  variant: submitted
                      ? FButtonVariant.primary
                      : FButtonVariant.outline,
                  size: FButtonSizeVariant.xs,
                  mainAxisSize: MainAxisSize.min,
                  prefix: submitted
                      ? const Icon(FLucideIcons.check, size: 12)
                      : null,
                  onPress: () {
                    context.read<TicketDetailBloc>().add(
                      TicketFeedbackSubmitted(ref: ticketId, label: label),
                    );
                    onFeedbackSubmitted?.call(label, displayLabel);
                  },
                  child: Text(displayLabel),
                );
              }(),
          ],
        ),
        if (submittedLabels.isNotEmpty) ...[
          const SizedBox(height: 6),
          Row(
            key: const Key('shell.feedback.confirmation'),
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(FLucideIcons.check, size: 12, color: theme.colors.primary),
              const SizedBox(width: 4),
              Text(
                '已记录反馈',
                style: theme.typography.body.xs.copyWith(
                  color: theme.colors.primary,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }
}
