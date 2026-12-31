import 'package:flutter/widgets.dart';

import '../theme/sa_motion.dart';
import '../theme/sa_tokens.dart';
import '../theme/sa_typography.dart';

/// Descriptor for a tab inside [SaSegmentedTabs].
@immutable
class SaTabItem {
  const SaTabItem({required this.label, this.icon, this.count});

  final String label;
  final Widget? icon;
  final int? count;
}

/// Compact segmented control & right-dock tab bar using `140ms linear` transitions.
class SaSegmentedTabs extends StatelessWidget {
  const SaSegmentedTabs({
    required this.items,
    required this.selectedIndex,
    required this.onChanged,
    super.key,
  });

  final List<SaTabItem> items;
  final int selectedIndex;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: t.surfaceContainer,
        borderRadius: BorderRadius.circular(SaTokens.radiusSm),
        border: Border.all(color: t.outlineVariant),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          for (var i = 0; i < items.length; i++)
            _SegButton(
              item: items[i],
              selected: i == selectedIndex,
              onTap: () => onChanged(i),
            ),
        ],
      ),
    );
  }
}

class _SegButton extends StatefulWidget {
  const _SegButton({
    required this.item,
    required this.selected,
    required this.onTap,
  });

  final SaTabItem item;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_SegButton> createState() => _SegButtonState();
}

class _SegButtonState extends State<_SegButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    final fg = widget.selected || _hovered ? t.onSurface : t.onSurfaceVariant;
    final selectedBg = t.isDark ? t.surfaceBright : t.surface;
    final bg = widget.selected ? selectedBg : selectedBg.withValues(alpha: 0);

    return Semantics(
      button: true,
      selected: widget.selected,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: SaMotion.navRow,
            curve: SaMotion.linear,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(SaTokens.radiusXs),
              boxShadow: widget.selected && !t.isDark
                  ? const <BoxShadow>[
                      BoxShadow(
                        color: Color(0x0F000000),
                        blurRadius: 3,
                        offset: Offset(0, 1),
                      ),
                    ]
                  : null,
            ),
            child: IconTheme(
              data: IconThemeData(color: fg, size: 14),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  if (widget.item.icon != null) ...<Widget>[
                    widget.item.icon!,
                    const SizedBox(width: 5),
                  ],
                  Text(
                    widget.item.label,
                    textHeightBehavior: SaTypography.textHeightBehavior,
                    style: SaTypography.labelSm.copyWith(color: fg),
                  ),
                  if (widget.item.count != null) ...<Widget>[
                    const SizedBox(width: 5),
                    Text(
                      '${widget.item.count}',
                      textHeightBehavior: SaTypography.textHeightBehavior,
                      style: SaTypography.monoSm.copyWith(
                        color: t.onSurfaceVariant,
                      ),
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
