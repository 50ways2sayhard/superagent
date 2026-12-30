import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';

/// MIME types accepted by the composer image staging pipeline and Hub RPC.
const Set<String> supportedImageMimeTypes = {
  'image/png',
  'image/jpeg',
  'image/gif',
  'image/webp',
};

/// Default per-image decoded byte limit enforced before reading file contents
/// into memory (matches Hub `MAX_IMAGE_BYTES` = 4 MiB).
const int defaultMaxPickedImageBytes = 4 << 20;

/// A single image file selected by the user (or adapted from the pasteboard)
/// prior to composer validation and staging.
class PickedImageFile {
  final String name;
  final Uint8List bytes;
  final String? mimeType;
  final bool unreadable;
  final bool tooLarge;

  const PickedImageFile({
    required this.name,
    required this.bytes,
    this.mimeType,
    this.unreadable = false,
    this.tooLarge = false,
  });
}

/// Normalizes a picked or pasted image's MIME type into one of
/// [supportedImageMimeTypes], or returns `null` if the format is unsupported.
///
/// When non-empty [bytes] are provided, magic-byte sniffing is authoritative
/// (matching Hub `parseImageInput`) so renamed or non-image files cannot bypass
/// validation. When [bytes] are omitted or empty, prefers explicit [mimeType]
/// (stripping parameters and aliasing `image/jpg` to `image/jpeg`) and falls
/// back to [fileName] extension when [mimeType] is omitted or generic
/// (`application/octet-stream`).
String? normalizeSupportedImageMimeType({
  String? mimeType,
  String? fileName,
  Uint8List? bytes,
}) {
  if (bytes != null && bytes.isNotEmpty) {
    return _sniffImageMimeType(bytes);
  }

  final rawMime = mimeType?.split(';').first.trim().toLowerCase() ?? '';
  if (rawMime.isNotEmpty && rawMime != 'application/octet-stream') {
    final canonical = rawMime == 'image/jpg' ? 'image/jpeg' : rawMime;
    return supportedImageMimeTypes.contains(canonical) ? canonical : null;
  }

  final name = fileName?.trim().toLowerCase() ?? '';
  final dot = name.lastIndexOf('.');
  if (dot >= 0 && dot < name.length - 1) {
    final ext = name.substring(dot + 1);
    return switch (ext) {
      'png' => 'image/png',
      'jpg' || 'jpeg' => 'image/jpeg',
      'gif' => 'image/gif',
      'webp' => 'image/webp',
      _ => null,
    };
  }

  return null;
}

/// Resolves a supported image MIME type for a browser clipboard file entry
/// before calling `preventDefault()` or reading blob bytes.
///
/// Prefers [itemType] when non-empty and not generic
/// (`application/octet-stream`), then falls back to [fileType], and finally
/// to the [fileName] extension via [normalizeSupportedImageMimeType].
/// Returns `null` for unsupported formats (such as `image/tiff`,
/// `image/svg+xml`, `image/heic`, or non-image files).
String? resolvePastedFileImageMimeType({
  String? itemType,
  String? fileType,
  String? fileName,
}) {
  final rawItem = itemType?.split(';').first.trim().toLowerCase() ?? '';
  final effectiveMime =
      rawItem.isNotEmpty && rawItem != 'application/octet-stream'
      ? rawItem
      : fileType;
  return normalizeSupportedImageMimeType(
    mimeType: effectiveMime,
    fileName: fileName,
  );
}

String? _sniffImageMimeType(Uint8List bytes) {
  // PNG: 89 50 4E 47 0D 0A 1A 0A
  if (bytes.length >= 8 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4E &&
      bytes[3] == 0x47 &&
      bytes[4] == 0x0D &&
      bytes[5] == 0x0A &&
      bytes[6] == 0x1A &&
      bytes[7] == 0x0A) {
    return 'image/png';
  }
  // JPEG: FF D8 FF
  if (bytes.length >= 3 &&
      bytes[0] == 0xFF &&
      bytes[1] == 0xD8 &&
      bytes[2] == 0xFF) {
    return 'image/jpeg';
  }
  // GIF: GIF87a / GIF89a
  if (bytes.length >= 6 &&
      bytes[0] == 0x47 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x38 &&
      (bytes[4] == 0x37 || bytes[4] == 0x39) &&
      bytes[5] == 0x61) {
    return 'image/gif';
  }
  // WebP: RIFF....WEBP
  if (bytes.length >= 12 &&
      bytes[0] == 0x52 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x46 &&
      bytes[8] == 0x57 &&
      bytes[9] == 0x45 &&
      bytes[10] == 0x42 &&
      bytes[11] == 0x50) {
    return 'image/webp';
  }
  return null;
}

/// Reads [files] returned by `file_selector` into [PickedImageFile] values.
///
/// Checks `file.length()` before `file.readAsBytes()` (guarded in case a
/// platform does not support `length()`). When [maxImageBytes] is provided and
/// the reported length exceeds it, skips `readAsBytes()` and returns a
/// [PickedImageFile] with [PickedImageFile.tooLarge] set to `true` and empty
/// bytes so callers can surface the limit error without allocating the file.
Future<List<PickedImageFile>> readPickedXFiles(
  List<XFile> files, {
  int? maxImageBytes = defaultMaxPickedImageBytes,
}) async {
  if (files.isEmpty) return const [];
  final picked = <PickedImageFile>[];
  for (final file in files) {
    if (maxImageBytes != null) {
      int? length;
      try {
        length = await file.length();
      } catch (_) {
        // Platform or XFile implementation may not support length(); fall
        // through to readAsBytes() where stageComposerImages enforces limits.
        length = null;
      }
      if (length != null && length > maxImageBytes) {
        picked.add(
          PickedImageFile(
            name: file.name,
            bytes: Uint8List(0),
            mimeType: file.mimeType,
            tooLarge: true,
          ),
        );
        continue;
      }
    }
    try {
      final bytes = await file.readAsBytes();
      picked.add(
        PickedImageFile(name: file.name, bytes: bytes, mimeType: file.mimeType),
      );
    } catch (_) {
      picked.add(
        PickedImageFile(
          name: file.name,
          bytes: Uint8List(0),
          mimeType: file.mimeType,
          unreadable: true,
        ),
      );
    }
  }
  return picked;
}

/// Injectable platform port for cross-platform image file selection.
abstract interface class ImagePickerPort {
  /// Opens the platform image picker and returns the selected files, or an
  /// empty list if the user cancelled.
  ///
  /// When [maxImageBytes] is provided, implementations should avoid reading
  /// files whose reported length exceeds [maxImageBytes] into memory and mark
  /// them with [PickedImageFile.tooLarge] instead.
  Future<List<PickedImageFile>> pickImages({int? maxImageBytes});
}

/// Default [ImagePickerPort] backed by the official `file_selector` plugin.
class FileSelectorImagePickerPort implements ImagePickerPort {
  const FileSelectorImagePickerPort();

  static const XTypeGroup _supportedImageGroup = XTypeGroup(
    label: 'Images',
    extensions: ['png', 'jpg', 'jpeg', 'gif', 'webp'],
    mimeTypes: ['image/png', 'image/jpeg', 'image/gif', 'image/webp'],
    uniformTypeIdentifiers: [
      'public.png',
      'public.jpeg',
      'com.compuserve.gif',
      'org.webmproject.webp',
    ],
  );

  @override
  Future<List<PickedImageFile>> pickImages({
    int? maxImageBytes = defaultMaxPickedImageBytes,
  }) async {
    final files = await openFiles(acceptedTypeGroups: [_supportedImageGroup]);
    return readPickedXFiles(files, maxImageBytes: maxImageBytes);
  }
}
