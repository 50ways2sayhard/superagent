import 'package:material_ui/material_ui.dart';

import '../../core/theme/app_theme.dart';

import '../models/hub_models.dart';
import '../platform/system_fonts.dart';
import '../theme/app_visual_tokens.dart';
import '../ui_labels.dart';

/// Shared stacked horizontal timing breakdown bar + legend used across
/// diagnostics and execution log views.
///
/// Category colors (`生成`, `读搜`, `命令`, `工具`) are read from
/// [AppVisualTokens] so Light and Dark themes stay consistent everywhere.
class RunTimingBar extends StatelessWidget {
  final RunTimingBreakdown timing;
  final bool monospaceLegend;

  const RunTimingBar({
    super.key,
    required this.timing,
    this.monospaceLegend = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final segments = <({String label, int ms, Color color})>[
      if (timing.generationMs > 0)
        (label: '生成', ms: timing.generationMs, color: tokens.timingGeneration),
      if (timing.readSearchMs > 0)
        (label: '读搜', ms: timing.readSearchMs, color: tokens.timingReadSearch),
      if (timing.commandMs > 0)
        (label: '命令', ms: timing.commandMs, color: tokens.timingCommand),
      if (timing.toolMs > 0)
        (label: '工具', ms: timing.toolMs, color: tokens.timingTool),
    ];
    if (segments.isEmpty) return const SizedBox.shrink();

    final total = timing.totalMs <= 0
        ? segments.fold<int>(0, (sum, seg) => sum + seg.ms).clamp(1, 100000000)
        : timing.totalMs;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(AppVisualTokens.radius2xs),
          child: SizedBox(
            height: 7,
            child: Row(
              children: [
                for (final seg in segments)
                  Expanded(
                    flex: ((seg.ms / total) * 1000).round().clamp(1, 1000),
                    child: Container(color: seg.color),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 4),
        Wrap(
          spacing: 8,
          runSpacing: 2,
          children: [
            for (final seg in segments)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      color: seg.color,
                      borderRadius: BorderRadius.circular(
                        AppVisualTokens.radiusMicro,
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  Text(
                    '${seg.label} ${formatDurationHuman(seg.ms)}',
                    style: monospaceLegend
                        ? buildMonoTextStyle(
                            base: theme.typography.body.xs,
                            fontSize: 10.5,
                            color: tokens.textTertiary,
                          )
                        : theme.typography.body.xs.copyWith(
                            fontSize: 10.5,
                            color: tokens.textTertiary,
                          ),
                  ),
                ],
              ),
          ],
        ),
      ],
    );
  }
}
