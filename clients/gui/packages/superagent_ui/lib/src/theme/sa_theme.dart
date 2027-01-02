import 'package:flutter/widgets.dart';

import 'sa_tokens.dart';
import 'sa_typography.dart';

/// Pure `widgets.dart` theme provider for [SaTokens].
///
/// Works seamlessly inside `WidgetsApp`, `FTheme` (`forui`), `CupertinoApp`,
/// or `MaterialApp` without depending on `package:flutter/material.dart`.
class SaTheme extends InheritedTheme {
  const SaTheme({required this.data, required super.child, super.key});

  /// Convenience constructor choosing [SaTokens.dark] or [SaTokens.light] from
  /// [brightness] and installing default SuperAgent body text styling.
  SaTheme.fromBrightness({
    required Brightness brightness,
    required Widget child,
    super.key,
  }) : data = brightness == Brightness.dark ? SaTokens.dark : SaTokens.light,
       super(
         child: DefaultTextHeightBehavior(
           textHeightBehavior: SaTypography.textHeightBehavior,
           child: DefaultTextStyle(
             style: SaTypography.bodyMd.copyWith(
               color: brightness == Brightness.dark
                   ? SaTokens.dark.onSurface
                   : SaTokens.light.onSurface,
             ),
             textHeightBehavior: SaTypography.textHeightBehavior,
             child: child,
           ),
         ),
       );

  final SaTokens data;

  static SaTokens of(BuildContext context) {
    final inherited = context.dependOnInheritedWidgetOfExactType<SaTheme>();
    if (inherited != null) return inherited.data;
    final brightness =
        MediaQuery.maybePlatformBrightnessOf(context) ?? Brightness.light;
    return brightness == Brightness.dark ? SaTokens.dark : SaTokens.light;
  }

  @override
  bool updateShouldNotify(SaTheme oldWidget) => data != oldWidget.data;

  @override
  Widget wrap(BuildContext context, Widget child) =>
      SaTheme(data: data, child: child);
}
