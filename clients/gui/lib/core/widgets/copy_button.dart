import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:forui/forui.dart';

import 'app_icon_button.dart';

/// Copies [text] to the clipboard; the icon flips to a check briefly as feedback.
class CopyButton extends StatefulWidget {
  final String text;

  const CopyButton({super.key, required this.text});

  @override
  State<CopyButton> createState() => _CopyButtonState();
}

class _CopyButtonState extends State<CopyButton> {
  bool _copied = false;
  Timer? _revertTimer;

  @override
  void dispose() {
    _revertTimer?.cancel();
    super.dispose();
  }

  void _copy() {
    Clipboard.setData(ClipboardData(text: widget.text));
    setState(() => _copied = true);
    _revertTimer?.cancel();
    _revertTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) {
        setState(() => _copied = false);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    return AppIconButton(
      semanticLabel: _copied ? '已复制' : '复制内容',
      variant: FButtonVariant.ghost,
      size: FButtonSizeVariant.xs,
      onPress: _copy,
      child: Icon(
        _copied ? FLucideIcons.check : FLucideIcons.copy,
        size: 13,
        color: _copied ? theme.colors.primary : theme.colors.mutedForeground,
      ),
    );
  }
}
