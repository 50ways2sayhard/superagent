import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'image_picker.dart';

typedef WebPastedImage = ({
  Uint8List bytes,
  String mimeType,
  String name,
  bool unreadable,
  bool tooLarge,
});
typedef WebPasteImagesCallback = void Function(List<WebPastedImage> images);
typedef WebPasteReadGuard = bool Function();
typedef WebPasteAcceptedCallback = WebPasteReadGuard Function();

bool get isWebPasteSupported => true;

void Function() listenForWebPasteImages(
  WebPasteImagesCallback onImages, {
  bool Function()? shouldHandle,
  WebPasteAcceptedCallback? onPasteAccepted,
  int? maxImageBytes = defaultMaxPickedImageBytes,
}) {
  var cancelled = false;

  Future<void> readFiles(
    List<({web.File file, String mimeType})> entries, {
    WebPasteReadGuard? canDeliver,
  }) async {
    final images = <WebPastedImage>[];
    for (final entry in entries) {
      if (cancelled || (canDeliver != null && !canDeliver())) return;
      final fileName = entry.file.name;
      if (maxImageBytes != null && entry.file.size > maxImageBytes) {
        images.add((
          bytes: Uint8List(0),
          mimeType: entry.mimeType,
          name: fileName,
          unreadable: false,
          tooLarge: true,
        ));
        continue;
      }
      try {
        final buffer = await entry.file.arrayBuffer().toDart;
        if (cancelled || (canDeliver != null && !canDeliver())) return;
        final bytes = buffer.toDart.asUint8List();
        if (bytes.isEmpty) {
          images.add((
            bytes: Uint8List(0),
            mimeType: entry.mimeType,
            name: fileName,
            unreadable: true,
            tooLarge: false,
          ));
          continue;
        }
        images.add((
          bytes: bytes,
          mimeType: entry.mimeType,
          name: fileName,
          unreadable: false,
          tooLarge: false,
        ));
      } catch (_) {
        if (cancelled || (canDeliver != null && !canDeliver())) return;
        images.add((
          bytes: Uint8List(0),
          mimeType: entry.mimeType,
          name: fileName,
          unreadable: true,
          tooLarge: false,
        ));
      }
    }
    if (!cancelled &&
        (canDeliver == null || canDeliver()) &&
        images.isNotEmpty) {
      onImages(images);
    }
  }

  final web.EventListener listener = (web.Event event) {
    if (cancelled) return;
    if (shouldHandle != null && !shouldHandle()) return;
    if (!event.isA<web.ClipboardEvent>()) return;

    final clipboardEvent = event as web.ClipboardEvent;
    final clipboardData = clipboardEvent.clipboardData;
    if (clipboardData == null) return;

    final items = clipboardData.items;
    final imageFiles = <({web.File file, String mimeType})>[];
    for (var i = 0; i < items.length; i++) {
      final item = items[i];
      if (item.kind != 'file') continue;
      final file = item.getAsFile();
      if (file == null) continue;
      final mimeType = resolvePastedFileImageMimeType(
        itemType: item.type,
        fileType: file.type,
        fileName: file.name,
      );
      if (mimeType == null) continue;
      imageFiles.add((file: file, mimeType: mimeType));
    }

    if (imageFiles.isEmpty) {
      // No supported image entries on the clipboard: do not preventDefault()
      // so normal plain-text paste works natively without duplication.
      return;
    }

    event.preventDefault();
    final canDeliver = onPasteAccepted?.call();
    unawaited(readFiles(imageFiles, canDeliver: canDeliver));
  }.toJS;

  web.window.addEventListener('paste', listener);
  return () {
    if (cancelled) return;
    cancelled = true;
    web.window.removeEventListener('paste', listener);
  };
}
