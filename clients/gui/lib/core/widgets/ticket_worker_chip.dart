import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../core/theme/app_theme.dart';

import '../theme/app_visual_tokens.dart';
import '../models/hub_models.dart';
import '../ui_labels.dart';
import 'app_tooltip.dart';

/// Echoes the worker that actually ran a ticket's latest run.
///
/// A Role may be given several workers; this is the one the Hub placed the run
/// on. Display only — the chip never takes taps, so it can sit inside a
/// tappable tile or card.
class TicketWorkerChip extends StatelessWidget {
  final TicketWorker worker;

  const TicketWorkerChip({super.key, required this.worker});

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final label = worker.profile.trim();
    if (label.isEmpty) return const SizedBox.shrink();
    final what = worker.isReview ? '审查' : '执行';

    return AppTooltip(
      message: '$what $executorLabel：$label（agent：${worker.agent}）',
      child: Container(
        constraints: const BoxConstraints(maxWidth: 96),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          color: tokens.hoverSubtle,
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              worker.isReview ? LucideIcons.scanEye : LucideIcons.cpu,
              size: 10.5,
              color: tokens.textTertiary,
            ),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.typography.body.xs.copyWith(
                  fontSize: 11,
                  color: tokens.textSecondary,
                  height: 1.2,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
