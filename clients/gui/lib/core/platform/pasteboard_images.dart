import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// One image read from the system pasteboard.
class PasteboardImage {
  final Uint8List bytes;
  final String mimeType;

  const PasteboardImage({required this.bytes, required this.mimeType});
}

/// Platform bridge for reading images off the desktop clipboard. Flutter's own
/// Clipboard API exposes text only, so desktop image pastes go through the
/// native `superagent/pasteboard` channel (implemented for macOS).
class NativePasteboardImages {
  static const MethodChannel channel = MethodChannel('superagent/pasteboard');

  /// True when this platform has a native pasteboard-images implementation.
  static bool get isSupported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;

  /// Reads every image currently on the clipboard, or an empty list when there
  /// are none or the platform has no implementation.
  static Future<List<PasteboardImage>> readImages() async {
    if (!isSupported) return const [];
    try {
      final raw = await channel.invokeMethod<List<dynamic>>('readImages');
      if (raw == null) return const [];
      final out = <PasteboardImage>[];
      for (final entry in raw) {
        if (entry is! Map) continue;
        final bytes = entry['bytes'];
        final mimeType = entry['mimeType'];
        if (bytes is Uint8List &&
            bytes.isNotEmpty &&
            mimeType is String &&
            mimeType.isNotEmpty) {
          out.add(PasteboardImage(bytes: bytes, mimeType: mimeType));
        }
      }
      return out;
    } on MissingPluginException {
      return const [];
    } on PlatformException {
      return const [];
    }
  }
}

/// Injectable platform port for reading images off the desktop clipboard.
abstract interface class PasteboardImagesPort {
  bool get isSupported;
  Future<List<PasteboardImage>> readImages();
}

/// Default [PasteboardImagesPort] backed by [NativePasteboardImages].
class NativePasteboardImagesPort implements PasteboardImagesPort {
  const NativePasteboardImagesPort();

  @override
  bool get isSupported => NativePasteboardImages.isSupported;

  @override
  Future<List<PasteboardImage>> readImages() =>
      NativePasteboardImages.readImages();
}
