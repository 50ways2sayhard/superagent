import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../../../core/theme/app_theme.dart';

import 'terminal_adapter.dart';

const bool kTerminalNativeSupported = false;

TerminalEmulatorAdapter createTerminalEmulatorAdapter() =>
    StubTerminalEmulatorAdapter();

/// Web fallback: libghostty-vt is FFI-only, so the terminal tab degrades to an
/// honest unsupported notice instead of crashing the Web build.
class StubTerminalEmulatorAdapter implements TerminalEmulatorAdapter {
  @override
  void Function(Uint8List bytes)? onOutput;
  @override
  void Function(int cols, int rows)? onResize;
  @override
  void Function(String title)? onTitleChanged;
  @override
  void Function()? onBell;

  @override
  ({int cols, int rows})? get currentSize => null;

  @override
  void writeBytes(Uint8List bytes) {}

  @override
  void clear() {}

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
    final theme = context.theme;
    return Center(
      key: key ?? const Key('shell.terminal.unsupported'),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Text(
          '当前 Web 端暂不支持内置终端，请在桌面端客户端使用',
          textAlign: TextAlign.center,
          style: theme.typography.body.sm.copyWith(
            color: theme.colors.mutedForeground,
          ),
        ),
      ),
    );
  }
}
