import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_ui/superagent_ui.dart';

/// Opens a [SaDialog] route while preserving the opener's [FTheme] (including
/// `FAccessibilityScope`) and [SaTheme] across the [Navigator] boundary during
/// the incremental migration away from `forui`.
Future<T?> showAppDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
  bool useRootNavigator = false,
  String barrierLabel = '关闭弹窗',
  bool? reducedMotionOverride,
}) {
  final navigator = Navigator.of(context, rootNavigator: useRootNavigator);
  final capturedFTheme = FTheme.capture(from: context, to: navigator.context);
  final saTokens = SaTheme.of(context);
  final mediaQuery = MediaQuery.maybeOf(context);
  return showSaDialog<T>(
    context: context,
    barrierDismissible: barrierDismissible,
    useRootNavigator: useRootNavigator,
    barrierLabel: barrierLabel,
    reducedMotionOverride: reducedMotionOverride,
    builder: (dialogContext) {
      Widget content = capturedFTheme.wrap(
        SaTheme(data: saTokens, child: builder(dialogContext)),
      );
      if (mediaQuery != null) {
        content = MediaQuery(data: mediaQuery, child: content);
      }
      return content;
    },
  );
}
