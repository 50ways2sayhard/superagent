import 'package:flutter/widgets.dart';

import '../atoms/sa_icon.dart';
import '../base/sa_button.dart';
import '../base/sa_callout.dart';

/// Lifecycle states for [SaDecisionGate].
enum SaDecisionGateState { pending, approved, rejected }

/// High-signal approval gate callout for human-in-the-loop plan transitions.
class SaDecisionGate extends StatelessWidget {
  const SaDecisionGate({
    required this.state,
    required this.title,
    required this.description,
    this.approveLabel = '批准并执行',
    this.rejectLabel = '驳回修订',
    this.approvedLabel = '执行中…',
    this.onApprove,
    this.onReject,
    this.reducedMotionOverride,
    super.key,
  });

  final SaDecisionGateState state;
  final String title;
  final String description;
  final String approveLabel;
  final String rejectLabel;
  final String approvedLabel;
  final VoidCallback? onApprove;
  final VoidCallback? onReject;
  final bool? reducedMotionOverride;

  @override
  Widget build(BuildContext context) {
    final (tone, iconKind) = switch (state) {
      SaDecisionGateState.pending => (SaCalloutTone.tertiary, SaIconKind.gavel),
      SaDecisionGateState.approved => (
        SaCalloutTone.secondary,
        SaIconKind.checkCircle,
      ),
      SaDecisionGateState.rejected => (SaCalloutTone.error, SaIconKind.reply),
    };

    return SaCallout(
      tone: tone,
      icon: SaIcon(iconKind, size: 16),
      title: title,
      body: Text(description),
      reducedMotionOverride: reducedMotionOverride,
      trailing: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: <Widget>[
          if (state == SaDecisionGateState.pending && onReject != null)
            SaButton(
              label: rejectLabel,
              variant: SaButtonVariant.secondary,
              size: SaButtonSize.sm,
              onPressed: onReject,
            ),
          SaButton(
            label: state == SaDecisionGateState.approved
                ? approvedLabel
                : approveLabel,
            variant: SaButtonVariant.primary,
            size: SaButtonSize.sm,
            onPressed: state == SaDecisionGateState.approved ? null : onApprove,
          ),
        ],
      ),
    );
  }
}
