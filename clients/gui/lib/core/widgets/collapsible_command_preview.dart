import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../core/theme/app_theme.dart';

import 'package:material_ui/material_ui.dart';

import '../theme/app_visual_tokens.dart';
import '../platform/system_fonts.dart';

import 'package:superagent_ui/superagent_ui.dart';

/// Displays a shell command in monospace, collapsing multi-line or long
/// commands behind a compact expand/collapse toggle.
class CollapsibleCommandPreview extends StatefulWidget {
  final String command;
  final int collapsedMaxLines;
  final Key? toggleKey;
  final Color? backgroundColor;

  const CollapsibleCommandPreview({
    super.key,
    required this.command,
    this.collapsedMaxLines = 4,
    this.toggleKey,
    this.backgroundColor,
  });

  @override
  State<CollapsibleCommandPreview> createState() =>
      _CollapsibleCommandPreviewState();
}

class _CollapsibleCommandPreviewState extends State<CollapsibleCommandPreview> {
  bool _expanded = false;

  @override
  void didUpdateWidget(covariant CollapsibleCommandPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.command != widget.command) {
      _expanded = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final command = widget.command;
    final lines = command.trimRight().split('\n');
    final isCollapsible =
        lines.length > widget.collapsedMaxLines || command.length > 240;
    final textStyle = buildMonoTextStyle(
      base: theme.typography.body.xs,
      color: theme.colors.mutedForeground,
    );

    final Widget content;
    if (!isCollapsible) {
      content = Text(command, style: textStyle);
    } else {
      final expandLabel = lines.length > widget.collapsedMaxLines
          ? '展开完整命令（共 ${lines.length} 行）'
          : '展开完整命令';
      content = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_expanded)
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 280),
              child: SingleChildScrollView(
                child: SelectableText(command, style: textStyle),
              ),
            )
          else
            Text(
              command,
              maxLines: widget.collapsedMaxLines,
              overflow: TextOverflow.ellipsis,
              style: textStyle,
            ),
          const SizedBox(height: 4),
          SaButton.custom(
            key: widget.toggleKey,
            variant: SaButtonVariant.ghost,
            size: SaButtonSize.xs,
            mainAxisSize: MainAxisSize.min,
            leading: Icon(
              _expanded ? LucideIcons.chevronUp : LucideIcons.chevronDown,
              size: 12,
            ),
            onPressed: () => setState(() => _expanded = !_expanded),
            child: Text(_expanded ? '收起命令' : expandLabel),
          ),
        ],
      );
    }

    if (widget.backgroundColor == null) {
      return content;
    }
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: widget.backgroundColor,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
      ),
      child: content,
    );
  }
}
