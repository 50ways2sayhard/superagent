import 'package:material_ui/material_ui.dart';
import 'package:superagent_ui/superagent_ui.dart';

import '../theme/app_theme.dart';

/// Opens a [SaDialog] route while preserving the opener's [AppTheme],
/// [SaTheme], and [MediaQuery] across the [Navigator] boundary.
Future<T?> showAppDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
  bool useRootNavigator = false,
  String barrierLabel = '关闭弹窗',
  bool? reducedMotionOverride,
}) {
  final appTheme = AppTheme.of(context);
  final saTokens = SaTheme.of(context);
  final mediaQuery = MediaQuery.maybeOf(context);
  return showSaDialog<T>(
    context: context,
    barrierDismissible: barrierDismissible,
    useRootNavigator: useRootNavigator,
    barrierLabel: barrierLabel,
    reducedMotionOverride: reducedMotionOverride,
    builder: (dialogContext) {
      Widget content = AppTheme(
        data: appTheme,
        child: SaTheme(
          data: saTokens,
          child: DefaultTextStyle(
            style: appTheme.typography.body.sm,
            child: IconTheme(
              data: IconThemeData(color: appTheme.colors.foreground),
              child: builder(dialogContext),
            ),
          ),
        ),
      );
      if (mediaQuery != null) {
        content = MediaQuery(data: mediaQuery, child: content);
      }
      return content;
    },
  );
}
