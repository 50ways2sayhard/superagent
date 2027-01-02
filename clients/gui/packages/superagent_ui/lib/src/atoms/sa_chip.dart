import 'package:flutter/widgets.dart';

import '../theme/sa_motion.dart';
import '../theme/sa_tokens.dart';
import '../theme/sa_typography.dart';
import 'sa_icon.dart';

/// Compact removable context chip matching `docs/components/sachip_sadisclosure.md`.
///
/// Used inside composer scope bars and message headers to identify attached
/// files, plans, or sessions (e.g. `@plan:plansession`).
class SaChip extends StatelessWidget {
  const SaChip({
    required this.label,
    this.leading,
    this.onRemove,
    this.removeSemanticLabel,
    this.mono = true,
    super.key,
  });

  final String label;
  final Widget? leading;
  final VoidCallback? onRemove;
  final String? removeSemanticLabel;
  final bool mono;

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    final bg = t.isDark ? t.surfaceContainerHigh : t.surfaceContainer;
    final border = t.isDark ? t.overlayBorder : t.outlineVariant;

    return Container(
      height: 24,
      padding: EdgeInsets.only(left: 8, right: onRemove != null ? 4 : 8),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(SaTokens.radiusFull),
        border: Border.all(color: border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (leading != null) ...<Widget>[
            IconTheme(
              data: IconThemeData(color: t.onSurfaceVariant, size: 12),
              child: leading!,
            ),
            const SizedBox(width: 4),
          ],
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textHeightBehavior: SaTypography.textHeightBehavior,
              style: (mono ? SaTypography.monoSm : SaTypography.labelSm)
                  .copyWith(color: t.onSurface),
            ),
          ),
          if (onRemove != null) ...<Widget>[
            const SizedBox(width: 4),
            _ChipRemoveButton(
              semanticLabel: removeSemanticLabel ?? '移除 $label',
              onTap: onRemove!,
            ),
          ],
        ],
      ),
    );
  }
}

class _ChipRemoveButton extends StatefulWidget {
  const _ChipRemoveButton({required this.semanticLabel, required this.onTap});

  final String semanticLabel;
  final VoidCallback onTap;

  @override
  State<_ChipRemoveButton> createState() => _ChipRemoveButtonState();
}

class _ChipRemoveButtonState extends State<_ChipRemoveButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    return Semantics(
      button: true,
      label: widget.semanticLabel,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: SaMotion.navRow,
            curve: SaMotion.linear,
            width: 16,
            height: 16,
            decoration: BoxDecoration(
              color: _hovered
                  ? t.hoverOverlay
                  : t.hoverOverlay.withValues(alpha: 0),
              shape: BoxShape.circle,
            ),
            alignment: Alignment.center,
            child: SaIcon(
              SaIconKind.close,
              size: 12,
              color: _hovered ? t.onSurface : t.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }
}
