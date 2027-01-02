import 'package:flutter/widgets.dart';

import '../atoms/sa_icon.dart';
import '../atoms/sa_status_dot.dart';
import '../theme/sa_motion.dart';
import '../theme/sa_tokens.dart';
import '../theme/sa_typography.dart';

/// Alias matching `docs/components/sachip_sadisclosure.md`.
typedef SaDisclosure = SaToolDisclosure;

/// Collapsible tool-call summary row animating with `240ms ease-panel`
/// (instant height snap + `150ms linear` opacity fade under reduced motion).
class SaToolDisclosure extends StatefulWidget {
  const SaToolDisclosure({
    required this.title,
    required this.summary,
    required this.logs,
    this.initiallyExpanded = false,
    this.status = SaStatusKind.verified,
    this.reducedMotionOverride,
    super.key,
  });

  final String title;
  final String summary;
  final List<String> logs;
  final bool initiallyExpanded;
  final SaStatusKind status;
  final bool? reducedMotionOverride;

  @override
  State<SaToolDisclosure> createState() => _SaToolDisclosureState();
}

class _SaToolDisclosureState extends State<SaToolDisclosure> {
  late bool _expanded = widget.initiallyExpanded;
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    final geoDur = SaMotion.geometryDuration(
      context,
      SaMotion.disclosure,
      reducedOverride: widget.reducedMotionOverride,
    );
    final opDur = SaMotion.opacityDuration(
      context,
      SaMotion.disclosure,
      reducedOverride: widget.reducedMotionOverride,
    );
    final curve = SaMotion.resolveCurve(
      context,
      SaMotion.easePanel,
      reducedOverride: widget.reducedMotionOverride,
    );

    final logPanel = Container(
      key: const ValueKey<bool>(true),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        color: t.surfaceContainerLow,
        border: Border(top: BorderSide(color: t.outlineVariant)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          for (var i = 0; i < widget.logs.length; i++) ...<Widget>[
            if (i > 0) const SizedBox(height: 4),
            Text(
              widget.logs[i],
              style: SaTypography.monoSm.copyWith(color: t.onSurfaceVariant),
            ),
          ],
        ],
      ),
    );

    final outerRadius = BorderRadius.circular(SaTokens.radiusDefault);
    final innerRadius = BorderRadius.circular(SaTokens.radiusDefault - 1);
    return Container(
      decoration: BoxDecoration(color: t.surface, borderRadius: outerRadius),
      foregroundDecoration: BoxDecoration(
        borderRadius: outerRadius,
        border: Border.all(color: t.outlineVariant),
      ),
      child: ClipRRect(
        borderRadius: innerRadius,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            MouseRegion(
              cursor: SystemMouseCursors.click,
              onEnter: (_) => setState(() => _hovered = true),
              onExit: (_) => setState(() => _hovered = false),
              child: GestureDetector(
                onTap: () => setState(() => _expanded = !_expanded),
                child: AnimatedContainer(
                  duration: SaMotion.navRow,
                  curve: SaMotion.linear,
                  color: _hovered
                      ? t.surfaceContainerLow
                      : t.surfaceContainerLow.withValues(alpha: 0),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 9,
                  ),
                  child: Row(
                    children: <Widget>[
                      AnimatedRotation(
                        duration: geoDur,
                        curve: curve,
                        turns: _expanded ? 0.25 : 0.0,
                        child: SaIcon(
                          SaIconKind.chevronRight,
                          size: 16,
                          color: t.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(width: 6),
                      SaStatusDot(
                        kind: widget.status,
                        size: 6,
                        reducedMotionOverride: widget.reducedMotionOverride,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          widget.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: SaTypography.labelMd.copyWith(
                            color: t.onSurface,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        widget.summary,
                        style: SaTypography.monoSm.copyWith(
                          color: t.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (geoDur == Duration.zero)
              AnimatedSwitcher(
                duration: opDur,
                switchInCurve: SaMotion.linear,
                switchOutCurve: SaMotion.linear,
                child: _expanded ? logPanel : const SizedBox.shrink(),
              )
            else
              AnimatedSize(
                duration: geoDur,
                curve: curve,
                alignment: Alignment.topCenter,
                child: _expanded ? logPanel : const SizedBox.shrink(),
              ),
          ],
        ),
      ),
    );
  }
}
