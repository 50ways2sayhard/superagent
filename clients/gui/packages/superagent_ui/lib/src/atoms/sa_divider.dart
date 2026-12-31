import 'package:flutter/widgets.dart';

import '../theme/sa_tokens.dart';
import '../theme/sa_typography.dart';

/// `1px` hairline divider matching `docs/components/sadivider.md`.
class SaDivider extends StatelessWidget {
  const SaDivider({this.margin = EdgeInsets.zero, super.key})
    : label = null,
      vertical = false,
      height = null;

  /// Horizontal divider with a centered `11px` monospace label (e.g. `今日 14:20`).
  const SaDivider.labeled(
    this.label, {
    this.margin = EdgeInsets.zero,
    super.key,
  }) : vertical = false,
       height = null;

  /// Inline vertical hairline divider (default height `14px`).
  const SaDivider.vertical({
    this.height = 14,
    this.margin = EdgeInsets.zero,
    super.key,
  }) : label = null,
       vertical = true;

  final String? label;
  final bool vertical;
  final double? height;
  final EdgeInsetsGeometry margin;

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    final lineColor = t.outlineVariant;

    if (vertical) {
      return Semantics(
        child: Padding(
          padding: margin,
          child: Container(width: 1, height: height ?? 14, color: lineColor),
        ),
      );
    }

    if (label != null) {
      return Semantics(
        label: label,
        child: Padding(
          padding: margin,
          child: Row(
            children: <Widget>[
              Expanded(child: Container(height: 1, color: lineColor)),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: Text(
                  label!,
                  textHeightBehavior: SaTypography.textHeightBehavior,
                  style: SaTypography.monoSm.copyWith(
                    color: t.onSurfaceVariant,
                    fontSize: 11,
                  ),
                ),
              ),
              Expanded(child: Container(height: 1, color: lineColor)),
            ],
          ),
        ),
      );
    }

    return Padding(
      padding: margin,
      child: Container(height: 1, width: double.infinity, color: lineColor),
    );
  }
}
