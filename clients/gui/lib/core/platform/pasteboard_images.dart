import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'image_picker.dart';
import 'pasteboard_images_stub.dart'
    if (dart.library.js_interop) 'pasteboard_images_web.dart'
    as web_impl;

/// One image read from the system pasteboard or browser paste event.
class PasteboardImage {
  final Uint8List bytes;
  final String mimeType;
  final String name;
  final bool unreadable;
  final bool tooLarge;

  const PasteboardImage({
    required this.bytes,
    required this.mimeType,
    this.name = '',
    this.unreadable = false,
    this.tooLarge = false,
  });
}

/// Callback invoked when asynchronous platform paste events deliver images.
typedef PasteImagesCallback = void Function(List<PasteboardImage> images);

/// Predicate returned by [PasteAcceptedCallback] and checked before/after async
/// blob reads so stale pastes (e.g. after a session switch) are discarded.
typedef PasteReadGuard = bool Function();

/// Synchronous hook invoked when a platform paste event with supported image
/// entries is accepted, prior to starting asynchronous blob reads.
typedef PasteAcceptedCallback = PasteReadGuard Function();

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

/// Injectable platform port for reading images off the clipboard and listening
/// to asynchronous browser paste events on Web.
abstract interface class PasteboardImagesPort {
  bool get isSupported;
  Future<List<PasteboardImage>> readImages();

  /// Registers a lifecycle-managed listener for asynchronous platform paste
  /// events (such as browser DOM `paste` events on Web).
  ///
  /// When [shouldHandle] is provided and returns `false`, the platform listener
  /// ignores the event without calling `preventDefault()` or reading blobs.
  ///
  /// When [onPasteAccepted] is provided, it is invoked synchronously when a
  /// paste event with supported image entries is accepted, returning a
  /// [PasteReadGuard] checked before/after asynchronous reads to abort stale
  /// deliveries (for example after a session switch).
  ///
  /// When [maxImageBytes] is provided, implementations should avoid reading
  /// blobs whose reported size exceeds [maxImageBytes] into memory and emit a
  /// [PasteboardImage] with [PasteboardImage.tooLarge] set to `true` instead.
  ///
  /// Returns a callback that unregisters the listener.
  VoidCallback listenForPasteImages(
    PasteImagesCallback onImages, {
    bool Function()? shouldHandle,
    PasteAcceptedCallback? onPasteAccepted,
    int? maxImageBytes = defaultMaxPickedImageBytes,
  });
}

/// Default [PasteboardImagesPort] backed by [NativePasteboardImages] on macOS
/// and the browser DOM `paste` event listener on Web.
class NativePasteboardImagesPort implements PasteboardImagesPort {
  const NativePasteboardImagesPort();

  @override
  bool get isSupported =>
      NativePasteboardImages.isSupported || web_impl.isWebPasteSupported;

  @override
  Future<List<PasteboardImage>> readImages() =>
      NativePasteboardImages.readImages();

  @override
  VoidCallback listenForPasteImages(
    PasteImagesCallback onImages, {
    bool Function()? shouldHandle,
    PasteAcceptedCallback? onPasteAccepted,
    int? maxImageBytes = defaultMaxPickedImageBytes,
  }) => web_impl.listenForWebPasteImages(
    (rawImages) {
      onImages([
        for (final img in rawImages)
          PasteboardImage(
            bytes: img.bytes,
            mimeType: img.mimeType,
            name: img.name,
            unreadable: img.unreadable,
            tooLarge: img.tooLarge,
          ),
      ]);
    },
    shouldHandle: shouldHandle,
    onPasteAccepted: onPasteAccepted,
    maxImageBytes: maxImageBytes,
  );
}
