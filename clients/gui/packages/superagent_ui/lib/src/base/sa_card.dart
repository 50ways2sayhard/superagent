import 'package:flutter/widgets.dart';

import '../theme/sa_motion.dart';
import '../theme/sa_tokens.dart';

/// Flat `1px` hairline-bordered card container (zero heavy drop shadows).
class SaCard extends StatefulWidget {
  const SaCard({
    required this.child,
    this.padding = const EdgeInsets.all(SaTokens.spaceLg),
    this.low = false,
    this.backgroundColor,
    this.borderColor,
    this.borderRadius,
    this.onTap,
    super.key,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final bool low;
  final Color? backgroundColor;
  final Color? borderColor;
  final BorderRadius? borderRadius;
  final VoidCallback? onTap;

  @override
  State<SaCard> createState() => _SaCardState();
}

class _SaCardState extends State<SaCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    final interactive = widget.onTap != null;
    final bg =
        widget.backgroundColor ??
        (interactive && _hovered
            ? t.surfaceContainerLow
            : (widget.low ? t.surfaceContainerLow : t.surface));
    final border =
        widget.borderColor ??
        (interactive && _hovered ? t.outline : t.outlineVariant);

    final body = AnimatedContainer(
      duration: SaMotion.navRow,
      curve: SaMotion.linear,
      padding: widget.padding,
      decoration: BoxDecoration(
        color: bg,
        borderRadius:
            widget.borderRadius ??
            BorderRadius.circular(SaTokens.radiusDefault),
        border: Border.all(color: border),
      ),
      child: widget.child,
    );

    if (!interactive) return body;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(onTap: widget.onTap, child: body),
    );
  }
}
