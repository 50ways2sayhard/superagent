import 'package:flutter/widgets.dart';

import '../atoms/sa_badge.dart';
import '../atoms/sa_icon.dart';
import '../atoms/sa_quiet_tag.dart';
import '../theme/sa_motion.dart';
import '../theme/sa_tokens.dart';
import '../theme/sa_typography.dart';

/// Descriptor for an artifact entry inside [SaArtifactList].
@immutable
class SaArtifactItem {
  const SaArtifactItem({
    required this.title,
    required this.meta,
    required this.tag,
    this.icon,
    this.pinned = false,
    this.highlight = false,
    this.onTap,
  });

  final String title;
  final String meta;
  final String tag;
  final Widget? icon;
  final bool pinned;
  final bool highlight;
  final VoidCallback? onTap;
}

/// Right-dock artifact list following the Anti-Dashboard hierarchy:
/// **1 pinned bordered focal card** + **hairline-separated secondary rows**.
class SaArtifactList extends StatefulWidget {
  const SaArtifactList({
    required this.title,
    required this.items,
    this.collapsedCount = 4,
    this.initiallyExpanded = false,
    super.key,
  });

  final String title;
  final List<SaArtifactItem> items;
  final int collapsedCount;
  final bool initiallyExpanded;

  @override
  State<SaArtifactList> createState() => _SaArtifactListState();
}

class _SaArtifactListState extends State<SaArtifactList> {
  late bool _expanded = widget.initiallyExpanded;

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    final pinned = widget.items.where((e) => e.pinned).toList();
    final rest = widget.items.where((e) => !e.pinned).toList();
    final maxSecondary = (widget.collapsedCount - pinned.length).clamp(
      0,
      rest.length,
    );
    final visibleRest = _expanded ? rest : rest.take(maxSecondary).toList();
    final canToggle = rest.length > maxSecondary;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: <Widget>[
            Text(
              '${widget.title} (${widget.items.length})',
              style: SaTypography.labelSm.copyWith(color: t.onSurfaceVariant),
            ),
            if (canToggle)
              MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  onTap: () => setState(() => _expanded = !_expanded),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    child: Text(
                      _expanded
                          ? '收起为前 ${widget.collapsedCount} 项'
                          : '展开全部 ${widget.items.length} 项',
                      style: SaTypography.labelSm.copyWith(
                        color: t.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 8),
        for (final item in pinned) ...<Widget>[
          _ArtifactRow(item: item, pinned: true),
          const SizedBox(height: 8),
        ],
        if (visibleRest.isNotEmpty)
          Container(
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: t.outlineVariant)),
            ),
            child: Column(
              children: <Widget>[
                for (final item in visibleRest)
                  _ArtifactRow(item: item, pinned: false),
              ],
            ),
          ),
      ],
    );
  }
}

class _ArtifactRow extends StatefulWidget {
  const _ArtifactRow({required this.item, required this.pinned});

  final SaArtifactItem item;
  final bool pinned;

  @override
  State<_ArtifactRow> createState() => _ArtifactRowState();
}

class _ArtifactRowState extends State<_ArtifactRow> {
  bool _hovered = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    final item = widget.item;
    final clickable = item.onTap != null;
    final pressedTint = t.onSurface.withValues(alpha: t.isDark ? 0.14 : 0.10);
    final bg = widget.pinned
        ? (_pressed
              ? t.surfaceContainer
              : _hovered
              ? t.surfaceContainerLow
              : t.surface)
        : (_pressed
              ? pressedTint
              : _hovered
              ? t.hoverOverlay
              : t.hoverOverlay.withValues(alpha: 0));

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
          padding: EdgeInsets.symmetric(
            horizontal: widget.pinned ? 10 : 4,
            vertical: widget.pinned ? 10 : 9,
          ),
          decoration: widget.pinned
              ? BoxDecoration(
                  color: bg,
                  borderRadius: BorderRadius.circular(SaTokens.radiusDefault),
                  border: Border.all(
                    color: _hovered ? t.outline : t.outlineVariant,
                  ),
                )
              : BoxDecoration(
                  color: bg,
                  border: Border(bottom: BorderSide(color: t.outlineVariant)),
                ),
          child: Row(
            children: <Widget>[
              IconTheme(
                data: IconThemeData(color: t.onSurfaceVariant, size: 15),
                child:
                    item.icon ??
                    SaIcon(
                      SaIconKind.fileText,
                      size: 15,
                      color: t.onSurfaceVariant,
                    ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      item.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: SaTypography.bodySm.copyWith(
                        color: t.onSurface,
                        fontWeight: widget.pinned
                            ? FontWeight.w600
                            : FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      item.meta,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: SaTypography.monoSm.copyWith(
                        color: t.onSurfaceVariant,
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              if (item.highlight)
                SaBadge(label: item.tag, variant: SaBadgeVariant.warning)
              else
                SaQuietTag(label: item.tag),
            ],
          ),
        ),
      ),
    );
  }
}
