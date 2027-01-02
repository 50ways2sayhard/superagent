import 'package:flutter/widgets.dart';
import 'package:superagent_ui/superagent_ui.dart';

export '../platform/shortcut_platform.dart' show isMacOsShortcutPlatform;

/// Compact monospace keyboard shortcut keycap pill backed by [SaKeycap].
class ShortcutKeycap extends StatelessWidget {
  final String label;
  final bool active;
  final EdgeInsetsGeometry padding;

  const ShortcutKeycap({
    super.key,
    required this.label,
    this.active = false,
    this.padding = const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
  });

  @override
  Widget build(BuildContext context) {
    return SaKeycap(
      label,
      variant: active ? SaKeycapVariant.elevated : SaKeycapVariant.flat,
    );
  }
}
