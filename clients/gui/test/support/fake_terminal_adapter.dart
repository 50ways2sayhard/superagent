import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:superagent_gui/features/terminal/adapter/terminal_adapter.dart';

/// In-memory terminal emulator adapter for widget tests: records written
/// bytes, exposes controllable resize/title hooks, and never touches native
/// terminal libraries.
class FakeTerminalEmulatorAdapter implements TerminalEmulatorAdapter {
  final List<int> written = [];
  @override
  void Function(Uint8List bytes)? onOutput;
  @override
  void Function(int cols, int rows)? onResize;
  @override
  void Function(String title)? onTitleChanged;
  @override
  void Function()? onBell;

  int cols = 80;
  int rows = 24;

  @override
  ({int cols, int rows})? get currentSize => (cols: cols, rows: rows);

  void resizeTo(int nextCols, int nextRows) {
    cols = nextCols;
    rows = nextRows;
    onResize?.call(nextCols, nextRows);
  }

  String get writtenText => String.fromCharCodes(written);

  @override
  void writeBytes(Uint8List bytes) => written.addAll(bytes);
  @override
  void clear() => written.clear();
  @override
  void applyStyle({
    required AppThemeData theme,
    String? monoFontFamily,
    required double monoFontSize,
  }) {}
  @override
  void dispose() {}
  @override
  Widget buildView({
    Key? key,
    required FocusNode focusNode,
    required BuildContext context,
    TextStyle? textStyle,
  }) {
    return Focus(
      focusNode: focusNode,
      child: GestureDetector(
        key: key ?? const Key('fake.terminal.view'),
        behavior: HitTestBehavior.opaque,
        onTap: focusNode.requestFocus,
        child: const SizedBox.expand(),
      ),
    );
  }
}
