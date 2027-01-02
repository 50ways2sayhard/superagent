import 'package:flutter/widgets.dart';
import 'package:superagent_ui/superagent_ui.dart';

/// Copies [text] to the clipboard; backed by [SaCopyButton] from
/// `superagent_ui` (1500ms green checkmark feedback).
class CopyButton extends StatelessWidget {
  final String text;

  const CopyButton({super.key, required this.text});

  @override
  Widget build(BuildContext context) {
    return SaCopyButton(text: text, semanticLabel: '复制内容', copiedLabel: '已复制');
  }
}
