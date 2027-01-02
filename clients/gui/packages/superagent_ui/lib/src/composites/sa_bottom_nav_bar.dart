import 'package:flutter/widgets.dart';

import '../theme/sa_motion.dart';
import '../theme/sa_tokens.dart';
import '../theme/sa_typography.dart';

/// Item descriptor/widget for [SaBottomNavBar].
class SaBottomNavItem extends StatelessWidget {
  const SaBottomNavItem({required this.icon, required this.label, super.key});

  final Widget icon;
  final Widget label;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[icon, const SizedBox(height: 3), label],
    );
  }
}

/// Pure `widgets.dart` compact bottom navigation bar matching `SaTokens`
/// monochrome hairline aesthetics.
class SaBottomNavBar extends StatelessWidget {
  const SaBottomNavBar({
    required this.index,
    required this.onChange,
    required this.items,
    super.key,
  });

  /// Selected item index, or `-1` when no bottom tab is active.
  final int index;
  final ValueChanged<int> onChange;
  final List<SaBottomNavItem> items;

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    return Container(
      decoration: BoxDecoration(
        color: t.surface,
        border: Border(top: BorderSide(color: t.outlineVariant)),
      ),
      child: SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 54),
          child: Row(
            children: <Widget>[
              for (var i = 0; i < items.length; i++)
                Expanded(
                  child: _SaBottomNavButton(
                    item: items[i],
                    selected: i == index,
                    onTap: () => onChange(i),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SaBottomNavButton extends StatefulWidget {
  const _SaBottomNavButton({
    required this.item,
    required this.selected,
    required this.onTap,
  });

  final SaBottomNavItem item;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_SaBottomNavButton> createState() => _SaBottomNavButtonState();
}

class _SaBottomNavButtonState extends State<_SaBottomNavButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    final fg = widget.selected
        ? t.onSurface
        : (_hovered ? t.onSurface : t.onSurfaceVariant);
    return Semantics(
      button: true,
      selected: widget.selected,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: SelectionContainer.disabled(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
              child: AnimatedDefaultTextStyle(
                duration: SaMotion.navRow,
                curve: SaMotion.linear,
                style: SaTypography.labelSm.copyWith(
                  fontSize: 11,
                  fontWeight: widget.selected
                      ? SaTypography.weightSemibold
                      : SaTypography.weightMedium,
                  color: fg,
                ),
                child: IconTheme(
                  data: IconThemeData(color: fg, size: 19),
                  child: widget.item,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
