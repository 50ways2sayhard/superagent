import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../../core/theme/app_theme.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/ui_labels.dart';
import '../../../../core/widgets/animated_disclosure.dart';
import '../../../../core/widgets/focusable_interactive_control.dart';
import '../../../../core/widgets/run_timing_bar.dart';
import '../../state/ticket_detail_bloc.dart';
import '../../../../core/platform/system_fonts.dart';

import 'package:superagent_ui/superagent_ui.dart';

/// Shared routing explanation card rendering outcome, reason, and note.
class TicketRoutingWhyCard extends StatelessWidget {
  final WhyExplanation why;

  const TicketRoutingWhyCard({super.key, required this.why});

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    return SaCard(
      padding: EdgeInsets.zero,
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
  final bool monospaceLegend;
  final bool showEffectsHeading;
  final Key? stepsToggleKey;
  final String disclosureKeyPrefix;
  final Color? failedEffectTextColor;
  final Color? stepTextColor;
  final double stepBottomSpacing;

  const TicketRunAnalysisPanel({
    super.key,
    required this.assignmentId,
    required this.analysis,
    required this.stepsExpanded,
    required this.onToggleSteps,
    this.monospaceLegend = false,
    this.showEffectsHeading = false,
    this.stepsToggleKey,
    required this.disclosureKeyPrefix,
    this.failedEffectTextColor,
    this.stepTextColor,
    this.stepBottomSpacing = 0,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final tb = analysis.timingBreakdown;
    final hasTiming = tb.totalMs > 0;
    final hasEffects = analysis.effects.isNotEmpty;
    final hasSteps = analysis.steps.isNotEmpty;
    final failedColor = failedEffectTextColor ?? theme.colors.destructive;
    final normalStepColor = stepTextColor ?? tokens.textSecondary;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (hasTiming)
          RunTimingBar(
            key: Key('shell.inspector.runTiming.$assignmentId'),
            timing: tb,
            monospaceLegend: monospaceLegend,
          ),
        if (hasEffects) ...[
          if (hasTiming) const SizedBox(height: 6),
          if (showEffectsHeading) ...[
            Text(
              '副作用 (${analysis.effects.length})',
              style: theme.typography.body.xs.copyWith(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: theme.colors.mutedForeground,
              ),
            ),
            const SizedBox(height: 4),
          ],
          Wrap(
            key: Key('shell.inspector.runEffects.$assignmentId'),
            spacing: 4,
            runSpacing: 4,
            children: [
              for (final eff in analysis.effects)
                // live-region-static
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: eff.failed ? tokens.dangerSurface : tokens.hover,
                    borderRadius: BorderRadius.circular(
                      AppVisualTokens.radius2xs,
                    ),
                    border: Border.all(
                      color: eff.failed
                          ? tokens.alertBorder
                          : tokens.borderSubtle,
                    ),
                  ),
                  child: Text(
                    '${eff.kind}: ${eff.target}${eff.count > 1 ? ' ×${eff.count}' : ''}${eff.failed ? ' [失败]' : ''}',
                    style: buildMonoTextStyle(
                      base: theme.typography.body.xs,
                      fontSize: 10.5,
                      color: eff.failed ? failedColor : theme.colors.foreground,
                    ),
                    maxLines: showEffectsHeading ? 1 : null,
                    overflow: showEffectsHeading ? TextOverflow.ellipsis : null,
                  ),
                ),
            ],
          ),
        ],
        if (hasSteps) ...[
          if (hasTiming || hasEffects) const SizedBox(height: 6),
          FocusableInteractiveControl(
            key: stepsToggleKey,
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
                    Padding(
                      padding: EdgeInsets.only(bottom: stepBottomSpacing),
                      child: Text(
                        '${step.index}. [${step.kind}] ${step.label}${step.failed ? ' (失败)' : ''}',
                        style: buildMonoTextStyle(
                          base: theme.typography.body.xs,
                          fontSize: 10.5,
                          color: step.failed
                              ? theme.colors.destructive
                              : normalStepColor,
                        ),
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
  final double fontSize;

  const TicketRawJsonDisclosure({
    super.key,
    required this.data,
    required this.expanded,
    required this.onToggle,
    this.toggleKey,
    this.disclosureKey,
    this.fontSize = 10.5,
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
              style: buildMonoTextStyle(
                base: theme.typography.body.xs,
                fontSize: fontSize,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Confirmation display mode for [TicketQualityFeedbackBar].
enum FeedbackConfirmationMode {
  /// Compact check-icon row shown whenever any feedback label is recorded.
  genericBadge,

  /// Single-line text showing the most recently recorded feedback label.
  lastLabelText,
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
  final String? lastFeedbackLabel;
  final String buttonKeyPrefix;
  final FeedbackConfirmationMode confirmationMode;
  final void Function(String label, String displayLabel)? onFeedbackSubmitted;

  const TicketQualityFeedbackBar({
    super.key,
    required this.ticketId,
    required this.submittedLabels,
    this.lastFeedbackLabel,
    required this.buttonKeyPrefix,
    this.confirmationMode = FeedbackConfirmationMode.genericBadge,
    this.onFeedbackSubmitted,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final lastLabel = lastFeedbackLabel;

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
                return SaButton.custom(
                  key: Key('$buttonKeyPrefix.$label'),
                  variant: submitted
                      ? SaButtonVariant.primary
                      : SaButtonVariant.outline,
                  size: SaButtonSize.xs,
                  mainAxisSize: MainAxisSize.min,
                  leading: submitted
                      ? const Icon(LucideIcons.check, size: 12)
                      : null,
                  onPressed: () {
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
        if (confirmationMode == FeedbackConfirmationMode.genericBadge &&
            submittedLabels.isNotEmpty) ...[
          const SizedBox(height: 6),
          Row(
            key: const Key('shell.feedback.confirmation'),
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(LucideIcons.check, size: 12, color: theme.colors.primary),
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
        ] else if (confirmationMode == FeedbackConfirmationMode.lastLabelText &&
            lastLabel != null) ...[
          const SizedBox(height: 6),
          Text(
            '已记录反馈：${feedbackLabelText(lastLabel)}',
            key: const Key('shell.feedback.confirmation'),
            style: theme.typography.body.xs.copyWith(
              color: theme.colors.primary,
            ),
          ),
        ],
      ],
    );
  }
}
