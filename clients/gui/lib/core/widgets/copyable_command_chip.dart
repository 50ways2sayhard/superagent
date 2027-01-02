import 'package:flutter/widgets.dart';
import 'package:superagent_ui/superagent_ui.dart';

import 'action_feedback.dart';
import 'app_tooltip.dart';

/// Compact monospace command chip backed by [SaCommandChip] from
/// `superagent_ui`, preserving tooltip and toast feedback.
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
  @override
  Widget build(BuildContext context) {
    final label = widget.displayText ?? widget.command;
    final tooltipText = widget.tooltip ?? '复制命令: $label';
    return AppTooltip(
      message: tooltipText,
      child: SaCommandChip(
        command: widget.command,
        prompt: widget.displayText == null ? r'$' : '',
        onCopied: () {
          ActionToastScope.maybeOf(context)?.showInfo('已复制: ${widget.command}');
        },
      ),
    );
  }
}
