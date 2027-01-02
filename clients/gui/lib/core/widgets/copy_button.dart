import 'package:flutter/widgets.dart';
import 'package:superagent_ui/superagent_ui.dart';

/// Copies [text] (or the lazily computed [textBuilder] result) to the
/// clipboard; backed by [SaCopyButton] from `superagent_ui` (1500ms green
/// checkmark feedback).
class CopyButton extends StatelessWidget {
  final String? text;
  final ValueGetter<String>? textBuilder;

  const CopyButton({super.key, this.text, this.textBuilder})
    : assert(
        text != null || textBuilder != null,
        'Either text or textBuilder must be provided.',
      );

  @override
  Widget build(BuildContext context) {
    return SaCopyButton(
      text: text,
      textBuilder: textBuilder,
      semanticLabel: '复制内容',
      copiedLabel: '已复制',
    );
  }
}
