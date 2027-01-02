import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../../../core/theme/app_theme.dart';

import 'terminal_adapter_stub.dart'
    if (dart.library.ffi) 'terminal_adapter_native.dart'
    as impl;

/// Whether this platform can run the libghostty-vt native emulator.
const bool kTerminalNativeSupported = impl.kTerminalNativeSupported;

/// Platform-specific factory (native on desktop, graceful stub on Web).
TerminalEmulatorAdapter createTerminalEmulatorAdapter() =>
    impl.createTerminalEmulatorAdapter();

/// Narrow seam between the dock terminal tab and the emulator implementation.
/// Both the ghostty native adapter and the web stub implement this; the
/// session registry only ever talks to the interface.
abstract class TerminalEmulatorAdapter {
  void writeBytes(Uint8List bytes);
  void clear();
  void applyStyle({
    required AppThemeData theme,
    String? monoFontFamily,
    required double monoFontSize,
  });
  void dispose();

  /// The emulator's current viewport dimensions, when it has laid out.
  /// Null on platforms without a real emulator (web stub).
  ({int cols, int rows})? get currentSize;

  void Function(Uint8List bytes)? onOutput;
  void Function(int cols, int rows)? onResize;
  void Function(String title)? onTitleChanged;
  void Function()? onBell;

  Widget buildView({
    Key? key,
    required FocusNode focusNode,
    required BuildContext context,
    TextStyle? textStyle,
  });
}
