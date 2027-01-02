import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../core/theme/app_theme.dart';

import 'package:material_ui/material_ui.dart';
import 'package:superagent_ui/superagent_ui.dart';

import '../models/hub_models.dart';
import '../theme/app_visual_tokens.dart';
import 'accessible_interactive_viewer.dart';
import 'focusable_interactive_control.dart';
import 'app_dialog.dart';

/// Formats a concise accessible label for a pasted [ImageAttachmentView] using
/// its 1-based position, total count, and MIME subtype.
String imageAttachmentSemanticLabel(
  ImageAttachmentView image, {
  required int index,
  required int total,
  String prefix = '图片附件',
}) {
  final trimmed = image.mimeType.trim();
  String subtype = '';
  if (trimmed.isNotEmpty) {
    final slash = trimmed.indexOf('/');
    final raw = slash >= 0 ? trimmed.substring(slash + 1) : trimmed;
    subtype = raw.split(';').first.trim().toUpperCase();
  }
  final position = total > 0 ? '${index + 1}/$total' : '${index + 1}';
  return subtype.isNotEmpty
      ? '$prefix $position ($subtype)'
      : '$prefix $position';
}

/// Fixed-size thumbnails of pasted image attachments, in order, below a message
/// body. Tapping one opens a dialog with the image at a larger size.
class MessageImageThumbnails extends StatelessWidget {
  final List<ImageAttachmentView> images;
  final double size;

  const MessageImageThumbnails({
    super.key,
    required this.images,
    this.size = 96,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    if (images.isEmpty) return const SizedBox.shrink();
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (var i = 0; i < images.length; i++)
          _ImageThumb(
            key: Key('shell.messageImage.${images[i].hashCode}.$i'),
            image: images[i],
            index: i,
            total: images.length,
            size: size,
            borderColor: context.visualTokens.borderSubtle,
            backgroundColor: theme.colors.secondary,
          ),
      ],
    );
  }
}

class _ImageThumb extends StatelessWidget {
  final ImageAttachmentView image;
  final int index;
  final int total;
  final double size;
  final Color borderColor;
  final Color backgroundColor;

  const _ImageThumb({
    super.key,
    required this.image,
    required this.index,
    required this.total,
    required this.size,
    required this.borderColor,
    required this.backgroundColor,
  });

  String get _semanticLabel =>
      imageAttachmentSemanticLabel(image, index: index, total: total);

  void _open(BuildContext context) {
    final label = _semanticLabel;
    showAppDialog<void>(
      context: context,
      builder: (ctx) => SaDialog.custom(
        clipBehavior: Clip.antiAlias,
        constraints: const BoxConstraints(maxWidth: 900, maxHeight: 700),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 280, minHeight: 220),
          child: AccessibleInteractiveViewer(
            key: const Key('shell.messageImage.lightbox.viewer'),
            autofocus: true,
            minScale: 0.5,
            maxScale: 5.0,
            semanticLabel: label,
            onClose: () => Navigator.of(ctx).pop(),
            closeSemanticLabel: '关闭图片预览',
            closeKey: const Key('shell.messageImage.lightbox.close'),
            zoomOutKey: const Key('shell.messageImage.lightbox.zoomOut'),
            zoomResetKey: const Key('shell.messageImage.lightbox.zoomReset'),
            zoomInKey: const Key('shell.messageImage.lightbox.zoomIn'),
            panUpKey: const Key('shell.messageImage.lightbox.panUp'),
            panDownKey: const Key('shell.messageImage.lightbox.panDown'),
            panLeftKey: const Key('shell.messageImage.lightbox.panLeft'),
            panRightKey: const Key('shell.messageImage.lightbox.panRight'),
            child: Center(
              child: Image.memory(
                image.decodeBytes(),
                semanticLabel: label,
                gaplessPlayback: true,
                errorBuilder: (_, _, _) => const Padding(
                  padding: EdgeInsets.all(24),
                  child: Text('图片无法解码'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bytes = image.decodeBytes();
    final label = _semanticLabel;
    final clickable = bytes.isNotEmpty;
    return FocusableInteractiveControl(
      enabled: clickable,
      button: clickable,
      onTap: clickable ? () => _open(context) : null,
      borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
      semanticLabel: clickable ? label : '$label（无法解码）',
      semanticHint: clickable ? '点击放大查看' : null,
      excludeSemantics: true,
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: backgroundColor,
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
        ),
        foregroundDecoration: BoxDecoration(
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
          border: Border.all(color: borderColor),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(
            AppVisualTokens.innerRadius(AppVisualTokens.radiusMd),
          ),
          child: bytes.isEmpty
              ? Center(
                  child: Icon(
                    LucideIcons.imageOff,
                    size: 20,
                    color: borderColor,
                  ),
                )
              : Image.memory(
                  bytes,
                  width: size,
                  height: size,
                  fit: BoxFit.cover,
                  semanticLabel: label,
                  gaplessPlayback: true,
                  errorBuilder: (_, _, _) => Center(
                    child: Icon(
                      LucideIcons.image,
                      size: 20,
                      color: borderColor,
                    ),
                  ),
                ),
        ),
      ),
    );
  }
}
