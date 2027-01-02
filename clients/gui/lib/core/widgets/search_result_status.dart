import '../../core/theme/app_theme.dart';

import 'package:material_ui/material_ui.dart';

import 'live_status_region.dart';

/// Shared dynamic search count and empty-filter status wrapper backed by
/// [LiveStatusRegion] with [LiveStatusKind.status] and a configurable
/// [minInterval] (default 500ms) so rapid typing updates visual text
/// immediately while throttling screen reader announcements (WCAG 2.2 ARIA22 /
/// SC 4.1.3).
///
/// Interactive controls such as clear-filter buttons must remain outside
/// [SearchResultStatus] because [LiveStatusRegion] sets
/// `excludeSemantics: true`.
class SearchResultStatus extends StatelessWidget {
  /// Status message announced to assistive technologies (and rendered as
  /// [Text] when [child] is omitted).
  final String message;

  /// Optional custom visual child (for example an [FBadge]). When omitted,
  /// renders a [Text] widget displaying [message].
  final Widget? child;

  /// Optional key applied to the default [Text] widget when [child] is null.
  final Key? textKey;

  /// Optional style applied to the default [Text] widget when [child] is null.
  final TextStyle? style;

  /// Optional text alignment applied to the default [Text] widget.
  final TextAlign? textAlign;

  /// Optional maxLines applied to the default [Text] widget.
  final int? maxLines;

  /// Optional overflow applied to the default [Text] widget.
  final TextOverflow? overflow;

  /// Minimum interval between semantic announcements. Defaults to 500ms.
  final Duration minInterval;

  /// Whether repeated identical announcements are ignored.
  final bool deduplicate;

  /// Optional callback invoked whenever a semantic label is committed.
  final ValueChanged<String>? onAnnounced;

  const SearchResultStatus({
    super.key,
    required this.message,
    this.child,
    this.textKey,
    this.style,
    this.textAlign,
    this.maxLines,
    this.overflow,
    this.minInterval = const Duration(milliseconds: 500),
    this.deduplicate = true,
    this.onAnnounced,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final visualChild =
        child ??
        Text(
          message,
          key: textKey,
          textAlign: textAlign,
          maxLines: maxLines,
          overflow: overflow,
          style:
              style ??
              theme.typography.body.xs.copyWith(
                color: theme.colors.mutedForeground,
              ),
        );

    return LiveStatusRegion(
      label: message,
      kind: LiveStatusKind.status,
      minInterval: minInterval,
      deduplicate: deduplicate,
      onAnnounced: onAnnounced,
      child: visualChild,
    );
  }
}
