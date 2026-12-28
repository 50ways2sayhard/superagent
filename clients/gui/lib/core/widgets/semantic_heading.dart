import 'package:flutter/widgets.dart';

/// Wraps visual heading content with programmatic heading semantics
/// (`Semantics(header: true)` and optional `headingLevel` 1..6) so screen
/// readers can list and navigate section headings (WCAG 2.2 SC 1.3.1, 2.4.6).
class SemanticHeading extends StatelessWidget {
  final Widget child;

  /// Optional heading level (1–6). Values outside 1..6 are clamped into range.
  final int? level;

  /// Optional override label announced by assistive technologies. When omitted,
  /// the descendant text node supplies the heading label.
  final String? label;

  const SemanticHeading({
    super.key,
    required this.child,
    this.level,
    this.label,
  });

  @override
  Widget build(BuildContext context) {
    final normalizedLabel = label?.trim();
    return Semantics(
      header: true,
      headingLevel: level?.clamp(1, 6),
      label: normalizedLabel != null && normalizedLabel.isNotEmpty
          ? normalizedLabel
          : null,
      child: child,
    );
  }
}
