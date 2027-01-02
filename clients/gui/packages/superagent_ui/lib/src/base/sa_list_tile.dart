import 'package:flutter/widgets.dart';

import '../theme/sa_motion.dart';
import '../theme/sa_tokens.dart';
import '../theme/sa_typography.dart';
import 'sa_animated_surface.dart';

/// Hairline-divided grouped list container matching
/// `docs/components/salisttile_salistgroup.md`.
class SaListGroup extends StatelessWidget {
  const SaListGroup({required this.children, this.header, super.key});

  final List<Widget> children;
  final String? header;

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    final outerRadius = BorderRadius.circular(SaTokens.radiusDefault);
    final innerRadius = BorderRadius.circular(SaTokens.radiusDefault - 1);

    final list = Container(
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
            for (var i = 0; i < children.length; i++) ...<Widget>[
              if (i > 0) Container(height: 1, color: t.outlineVariant),
              children[i],
            ],
          ],
        ),
      ),
    );

    if (header == null) return list;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.only(left: 2, bottom: 6),
          child: Text(
            header!,
            style: SaTypography.labelSm.copyWith(color: t.onSurfaceVariant),
          ),
        ),
        list,
      ],
    );
  }
}

/// High-density single or dual-line list item matching
/// `docs/components/salisttile_salistgroup.md`.
class SaListTile extends StatefulWidget {
  const SaListTile({
    required this.title,
    this.subtitle,
    this.monoSubtitle = false,
    this.leading,
    this.trailing,
    this.selected = false,
    this.disabled = false,
    this.onTap,
    super.key,
  });

  final String title;
  final String? subtitle;
  final bool monoSubtitle;
  final Widget? leading;
  final Widget? trailing;
  final bool selected;
  final bool disabled;
  final VoidCallback? onTap;

  @override
  State<SaListTile> createState() => _SaListTileState();
}

class _SaListTileState extends State<SaListTile> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    final interactive = widget.onTap != null && !widget.disabled;
    final bg = widget.selected
        ? t.overlaySelectedBg
        : (_hovered && interactive ? t.overlayHoverBg : null);

    return Semantics(
      selected: widget.selected,
      enabled: !widget.disabled,
      button: interactive,
      child: Opacity(
        opacity: widget.disabled ? SaTokens.opacityDisabled : 1.0,
        child: MouseRegion(
          cursor: interactive
              ? SystemMouseCursors.click
              : SystemMouseCursors.basic,
          onEnter: interactive ? (_) => setState(() => _hovered = true) : null,
          onExit: interactive ? (_) => setState(() => _hovered = false) : null,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: interactive ? widget.onTap : null,
            child: SaAnimatedSurface(
              baseColor: t.surface,
              color: bg,
              borderWidth: 0,
              duration: SaMotion.navRow,
              curve: SaMotion.linear,
              padding: const EdgeInsets.symmetric(
                horizontal: SaTokens.spaceMd,
                vertical: SaTokens.spaceSm + 2,
              ),
              child: Row(
                children: <Widget>[
                  if (widget.leading != null) ...<Widget>[
                    IconTheme(
                      data: IconThemeData(
                        color: widget.selected
                            ? t.onSurface
                            : t.onSurfaceVariant,
                        size: 16,
                      ),
                      child: widget.leading!,
                    ),
                    const SizedBox(width: SaTokens.spaceMd),
                  ],
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Text(
                          widget.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textHeightBehavior: SaTypography.textHeightBehavior,
                          style: SaTypography.bodySm.copyWith(
                            color: t.onSurface,
                            fontWeight: SaTypography.weightMedium,
                          ),
                        ),
                        if (widget.subtitle != null) ...<Widget>[
                          const SizedBox(height: 2),
                          Text(
                            widget.subtitle!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textHeightBehavior: SaTypography.textHeightBehavior,
                            style:
                                (widget.monoSubtitle
                                        ? SaTypography.monoSm
                                        : SaTypography.labelSm)
                                    .copyWith(
                                      color: t.onSurfaceVariant,
                                      fontWeight: SaTypography.weightRegular,
                                    ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (widget.trailing != null) ...<Widget>[
                    const SizedBox(width: SaTokens.spaceMd),
                    IconTheme(
                      data: IconThemeData(color: t.onSurfaceVariant, size: 16),
                      child: widget.trailing!,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
