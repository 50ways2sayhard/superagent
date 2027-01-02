import 'package:flutter/widgets.dart';

import '../atoms/sa_badge.dart';
import '../atoms/sa_status_dot.dart';
import '../theme/sa_motion.dart';
import '../theme/sa_tokens.dart';
import '../theme/sa_typography.dart';

/// Item descriptor for [SaDispatchStrip].
@immutable
class SaDispatchItem {
  const SaDispatchItem({
    required this.id,
    required this.title,
    required this.status,
    this.badgeLabel,
    this.badgeVariant = SaBadgeVariant.neutral,
    this.metaText,
    this.highlightMeta = false,
    this.onTap,
  });

  final String id;
  final String title;
  final SaStatusKind status;
  final String? badgeLabel;
  final SaBadgeVariant badgeVariant;
  final String? metaText;
  final bool highlightMeta;
  final VoidCallback? onTap;
}

/// Hairline-separated parallel dispatch strip for the Main Session hub.
class SaDispatchStrip extends StatelessWidget {
  const SaDispatchStrip({
    required this.title,
    required this.summary,
    required this.items,
    this.reducedMotionOverride,
    super.key,
  });

  final String title;
  final String summary;
  final List<SaDispatchItem> items;
  final bool? reducedMotionOverride;

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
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
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: t.surfaceContainerLow,
                border: Border(bottom: BorderSide(color: t.outlineVariant)),
              ),
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                spacing: 12,
                runSpacing: 4,
                children: <Widget>[
                  Text(
                    title,
                    style: SaTypography.labelSm.copyWith(
                      color: t.onSurfaceVariant,
                    ),
                  ),
                  Text(
                    summary,
                    style: SaTypography.monoSm.copyWith(
                      color: t.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            for (var i = 0; i < items.length; i++) ...<Widget>[
              if (i > 0) Container(height: 1, color: t.outlineVariant),
              _DispatchRow(
                item: items[i],
                reducedMotionOverride: reducedMotionOverride,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _DispatchRow extends StatefulWidget {
  const _DispatchRow({required this.item, this.reducedMotionOverride});

  final SaDispatchItem item;
  final bool? reducedMotionOverride;

  @override
  State<_DispatchRow> createState() => _DispatchRowState();
}

class _DispatchRowState extends State<_DispatchRow> {
  bool _hovered = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    final item = widget.item;
    final clickable = item.onTap != null;
    final pressedTint = t.onSurface.withValues(alpha: t.isDark ? 0.14 : 0.10);
    return MouseRegion(
      cursor: clickable ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() {
        _hovered = false;
        _pressed = false;
      }),
      child: GestureDetector(
        onTapDown: clickable ? (_) => setState(() => _pressed = true) : null,
        onTapUp: clickable ? (_) => setState(() => _pressed = false) : null,
        onTapCancel: clickable ? () => setState(() => _pressed = false) : null,
        onTap: item.onTap,
        child: AnimatedContainer(
          duration: _pressed ? SaMotion.resizeHandle : SaMotion.navRow,
          curve: SaMotion.linear,
          color: _pressed
              ? pressedTint
              : _hovered
              ? t.hoverOverlay
              : t.hoverOverlay.withValues(alpha: 0),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          child: Row(
            children: <Widget>[
              SaStatusDot(
                kind: item.status,
                reducedMotionOverride: widget.reducedMotionOverride,
              ),
              const SizedBox(width: 8),
              Text(
                item.id,
                style: SaTypography.monoSm.copyWith(color: t.onSurfaceVariant),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  item.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: SaTypography.bodyMd.copyWith(color: t.onSurface),
                ),
              ),
              if (item.badgeLabel != null) ...<Widget>[
                const SizedBox(width: 8),
                SaBadge(label: item.badgeLabel!, variant: item.badgeVariant),
              ],
              if (item.metaText != null) ...<Widget>[
                const SizedBox(width: 8),
                Text(
                  item.metaText!,
                  style: SaTypography.monoSm.copyWith(
                    color: item.highlightMeta
                        ? t.secondary
                        : t.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
