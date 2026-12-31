import 'dart:typed_data';

import 'package:flutter/semantics.dart' show SemanticsRole;
import 'package:material_ui/material_ui.dart';

import '../../../core/theme/app_theme.dart';

import 'package:ghostty_dart_flutter/ghostty_dart_flutter.dart';

import '../../../core/platform/system_fonts.dart';
import '../../../core/platform/text_selection_colors.dart';
import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/widgets/semantic_heading.dart';
import 'terminal_adapter.dart';

import 'package:superagent_ui/superagent_ui.dart';

import '../../../core/widgets/app_dialog.dart';

const bool kTerminalNativeSupported = true;

TerminalEmulatorAdapter createTerminalEmulatorAdapter() =>
    GhosttyTerminalEmulatorAdapter();

AnsiPalette _paletteFor(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  return AnsiPalette(
    black: dark ? const Color(0xFF3b4252) : const Color(0xFF000000),
    red: dark ? const Color(0xFFbf616a) : const Color(0xFFc51e14),
    green: dark ? const Color(0xFFa3be8c) : const Color(0xFF1dc121),
    yellow: dark ? const Color(0xFFebcb8b) : const Color(0xFFc7c400),
    blue: dark ? const Color(0xFF81a1c1) : const Color(0xFF0a3dc2),
    magenta: dark ? const Color(0xFFb48ead) : const Color(0xFFc839c5),
    cyan: dark ? const Color(0xFF88c0d0) : const Color(0xFF20c5c6),
    white: dark ? const Color(0xFFe5e9f0) : const Color(0xFFc7c7c7),
    brightBlack: dark ? const Color(0xFF4c566a) : const Color(0xFF686868),
    brightRed: dark ? const Color(0xFFbf616a) : const Color(0xFFfd6f60),
    brightGreen: dark ? const Color(0xFFa3be8c) : const Color(0xFF60f48c),
    brightYellow: dark ? const Color(0xFFebcb8b) : const Color(0xFFfef44d),
    brightBlue: dark ? const Color(0xFF81a1c1) : const Color(0xFF6a76fb),
    brightMagenta: dark ? const Color(0xFFb48ead) : const Color(0xFFfd77f9),
    brightCyan: dark ? const Color(0xFF8fbcbb) : const Color(0xFF67fdff),
    brightWhite: dark ? const Color(0xFFeceff4) : const Color(0xFFffffff),
  );
}

class AnsiPalette {
  final Color black;
  final Color red;
  final Color green;
  final Color yellow;
  final Color blue;
  final Color magenta;
  final Color cyan;
  final Color white;
  final Color brightBlack;
  final Color brightRed;
  final Color brightGreen;
  final Color brightYellow;
  final Color brightBlue;
  final Color brightMagenta;
  final Color brightCyan;
  final Color brightWhite;

  const AnsiPalette({
    required this.black,
    required this.red,
    required this.green,
    required this.yellow,
    required this.blue,
    required this.magenta,
    required this.cyan,
    required this.white,
    required this.brightBlack,
    required this.brightRed,
    required this.brightGreen,
    required this.brightYellow,
    required this.brightBlue,
    required this.brightMagenta,
    required this.brightCyan,
    required this.brightWhite,
  });
}

/// Desktop terminal emulator backed by libghostty-vt through
/// `ghostty_dart_flutter`.
class GhosttyTerminalEmulatorAdapter implements TerminalEmulatorAdapter {
  final VtTerminalController controller;
  TextStyle _textStyle = const TextStyle(fontSize: 13, height: 1.2);

  GhosttyTerminalEmulatorAdapter() : controller = VtTerminalController();

  @override
  void Function(Uint8List bytes)? get onOutput => controller.onOutput;
  @override
  set onOutput(void Function(Uint8List bytes)? cb) {
    controller.onOutput = cb == null
        ? null
        : (data) => cb(Uint8List.fromList(data));
  }

  @override
  void Function(int cols, int rows)? get onResize => _onResize;
  void Function(int cols, int rows)? _onResize;
  @override
  set onResize(void Function(int cols, int rows)? cb) {
    _onResize = cb;
    controller.onResize = cb == null
        ? null
        : (cols, rows, _, _) => cb(cols, rows);
  }

  @override
  void Function(String title)? get onTitleChanged => controller.onTitleChanged;
  @override
  set onTitleChanged(void Function(String title)? cb) {
    controller.onTitleChanged = cb;
  }

  @override
  void Function()? get onBell => controller.onBell;
  @override
  set onBell(void Function()? cb) {
    controller.onBell = cb;
  }

  @override
  ({int cols, int rows})? get currentSize =>
      (cols: controller.cols, rows: controller.rows);

  @override
  void writeBytes(Uint8List bytes) => controller.writeBytes(bytes);

  @override
  void clear() {
    controller.writeBytes(Uint8List.fromList(const [0x1b, 0x63])); // RIS reset
  }

  @override
  void applyStyle({
    required AppThemeData theme,
    String? monoFontFamily,
    required double monoFontSize,
  }) {
    final brightness = theme.colors.background.computeLuminance() < 0.5
        ? Brightness.dark
        : Brightness.light;
    final palette = _paletteFor(brightness);
    controller.theme = VtTerminalTheme(
      cursor: theme.colors.primary,
      selection: textSelectionHighlight(brightness),
      foreground: theme.colors.foreground,
      background: theme.colors.background,
      black: palette.black,
      red: palette.red,
      green: palette.green,
      yellow: palette.yellow,
      blue: palette.blue,
      magenta: palette.magenta,
      cyan: palette.cyan,
      white: palette.white,
      brightBlack: palette.brightBlack,
      brightRed: palette.brightRed,
      brightGreen: palette.brightGreen,
      brightYellow: palette.brightYellow,
      brightBlue: palette.brightBlue,
      brightMagenta: palette.brightMagenta,
      brightCyan: palette.brightCyan,
      brightWhite: palette.brightWhite,
      searchHitBackground:
          (theme.colors.brightness == Brightness.dark
                  ? AppVisualTokens.dark
                  : AppVisualTokens.light)
              .searchHitSurface,
      searchHitBackgroundCurrent: theme.colors.primary,
      searchHitForeground: theme.colors.background,
    );
    _textStyle = buildMonoTextStyle(
      fontFamilyOverride: monoFontFamily,
      fontSize: monoFontSize,
      height: 1.2,
      color: theme.colors.foreground,
    );
  }

  @override
  Widget buildView({
    Key? key,
    required FocusNode focusNode,
    required BuildContext context,
    TextStyle? textStyle,
  }) {
    return SizedBox.expand(
      key: key,
      child: VtTerminalView(
        controller: controller,
        focusNode: focusNode,
        textStyle: textStyle ?? _textStyle,
        autofocus: false,
        keyboardAppearance: Theme.of(context).brightness == Brightness.dark
            ? Brightness.dark
            : Brightness.light,
        onUnsafePaste: (text) async {
          final lines = text.split('\n').length;
          final confirmed = await showAppDialog<bool>(
            context: context,
            builder: (dialogContext) => Semantics(
              role: SemanticsRole.dialog,
              container: true,
              explicitChildNodes: true,
              scopesRoute: true,
              namesRoute: true,
              label: '粘贴多行内容？',
              child: SaDialog.custom(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SemanticHeading(
                        level: 2,
                        child: Text(
                          '粘贴多行内容？',
                          style: dialogContext.theme.typography.body.md
                              .copyWith(fontWeight: FontWeight.w600),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text('即将粘贴 $lines 行文本到终端。粘贴的内容可能包含会立即执行的命令，请确认来源可信。'),
                      const SizedBox(height: 14),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          SaButton.custom(
                            variant: SaButtonVariant.outline,
                            size: SaButtonSize.xs,
                            onPressed: () =>
                                Navigator.of(dialogContext).pop(false),
                            child: const Text('取消'),
                          ),
                          const SizedBox(width: 8),
                          SaButton.custom(
                            size: SaButtonSize.xs,
                            onPressed: () =>
                                Navigator.of(dialogContext).pop(true),
                            child: const Text('粘贴'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
          return confirmed == true;
        },
      ),
    );
  }

  @override
  void dispose() {
    controller.dispose();
  }
}
