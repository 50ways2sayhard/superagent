import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

typedef WebPastedImage = ({Uint8List bytes, String mimeType});
typedef WebPasteImagesCallback = void Function(List<WebPastedImage> images);

bool get isWebPasteSupported => true;

void Function() listenForWebPasteImages(
  WebPasteImagesCallback onImages, {
  bool Function()? shouldHandle,
}) {
  var cancelled = false;

  Future<void> readFiles(
    List<({web.File file, String mimeType})> entries,
  ) async {
    final images = <WebPastedImage>[];
    for (final entry in entries) {
      if (cancelled) return;
      try {
        final buffer = await entry.file.arrayBuffer().toDart;
        if (cancelled) return;
        final bytes = buffer.toDart.asUint8List();
        if (bytes.isEmpty) continue;
        final mimeType = entry.mimeType.isNotEmpty
            ? entry.mimeType
            : entry.file.type.trim().toLowerCase();
        images.add((bytes: bytes, mimeType: mimeType));
      } catch (_) {
        // Ignore unreadable blob entries and continue with remaining images.
      }
    }
    if (!cancelled && images.isNotEmpty) {
      onImages(images);
    }
  }

  final web.EventListener listener = (web.Event event) {
    if (cancelled) return;
    if (shouldHandle != null && !shouldHandle()) return;

    final clipboardEvent = event as web.ClipboardEvent;
    final clipboardData = clipboardEvent.clipboardData;
    if (clipboardData == null) return;

    final items = clipboardData.items;
    final imageFiles = <({web.File file, String mimeType})>[];
    for (var i = 0; i < items.length; i++) {
      final item = items[i];
      if (item.kind != 'file') continue;
      final itemType = item.type.trim().toLowerCase();
      if (!itemType.startsWith('image/')) continue;
      final file = item.getAsFile();
      if (file != null) {
        imageFiles.add((file: file, mimeType: itemType));
      }
    }

    if (imageFiles.isEmpty) {
      // No image entries on the clipboard: do not preventDefault() so normal
      // plain-text paste works natively without duplication.
      return;
    }

    event.preventDefault();
    unawaited(readFiles(imageFiles));
  }.toJS;

  web.window.addEventListener('paste', listener);
  return () {
    if (cancelled) return;
    cancelled = true;
    web.window.removeEventListener('paste', listener);
  };
}
