import 'package:flutter/widgets.dart';
import 'package:forui/forui.dart';

import '../theme/app_visual_tokens.dart';

/// Thin one-pixel separator matching the shell's existing dense layouts.
///
/// Forui's default divider carries large vertical padding intended for loose
/// content sections. Workbench rows and inspector lists already own their
/// spacing, so this wrapper keeps only the themed line itself.
class AppDivider extends StatelessWidget {
  final Color? color;

  const AppDivider({super.key, this.color});

  @override
  Widget build(BuildContext context) => FDivider(
    style: .delta(
      color: color ?? context.visualTokens.hairline,
      padding: const .value(EdgeInsets.zero),
    ),
  );
}
