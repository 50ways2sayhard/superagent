import 'dart:async';

import 'package:flutter/services.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/app_visual_tokens.dart';
import 'action_feedback.dart';
import 'app_tooltip.dart';
import '../platform/system_fonts.dart';

/// Compact monospace command chip that copies [command] to the clipboard on tap
/// with check-icon, tooltip, semantics, and optional toast feedback.
///
/// The text child is wrapped in [Flexible] with [TextOverflow.ellipsis] so it
/// never causes a `RenderFlex` overflow inside narrow cards or compact
/// viewports.
class CopyableCommandChip extends StatefulWidget {
  final String command;
  final String? displayText;
  final String? tooltip;

  const CopyableCommandChip({
    super.key,
    required this.command,
    this.displayText,
    this.tooltip,
  });

  @override
  State<CopyableCommandChip> createState() => _CopyableCommandChipState();
}

class _CopyableCommandChipState extends State<CopyableCommandChip> {
  bool _copied = false;
  Timer? _revertTimer;

  @override
  void dispose() {
    _revertTimer?.cancel();
    super.dispose();
  }

  void _copy() {
    unawaited(Clipboard.setData(ClipboardData(text: widget.command)));
    ActionToastScope.maybeOf(context)?.showInfo('已复制: ${widget.command}');
    setState(() => _copied = true);
    _revertTimer?.cancel();
    _revertTimer = Timer(const Duration(milliseconds: 1500), () {
      if (mounted) {
        setState(() => _copied = false);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final label = widget.displayText ?? widget.command;
    final tooltipText = _copied ? '已复制' : (widget.tooltip ?? '复制命令: $label');
    return AppTooltip(
      message: tooltipText,
      child: Semantics(
        button: true,
        label: tooltipText,
        child: FButton(
          variant: FButtonVariant.outline,
          size: FButtonSizeVariant.xs,
          mainAxisSize: MainAxisSize.min,
          suffix: Icon(
            _copied ? FLucideIcons.check : FLucideIcons.copy,
            size: 12,
            color: _copied
                ? tokens.statusSuccess
                : theme.colors.mutedForeground,
          ),
          onPress: _copy,
          child: Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              softWrap: false,
              style: buildMonoTextStyle(
                base: theme.typography.body.xs,
                fontSize: 11,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
