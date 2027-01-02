import 'package:flutter/widgets.dart';
import 'package:superagent_ui/superagent_ui.dart';

/// Thin one-pixel separator backed by [SaDivider] from `superagent_ui`.
class AppDivider extends StatelessWidget {
  final Color? color;

  const AppDivider({super.key, this.color});

  @override
  Widget build(BuildContext context) {
    if (color != null) {
      return Container(height: 1, width: double.infinity, color: color);
    }
    return const SaDivider();
  }
}
