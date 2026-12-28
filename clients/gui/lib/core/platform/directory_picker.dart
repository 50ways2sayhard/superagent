import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Platform bridge to the native macOS `NSOpenPanel` folder/file picker.
class NativeDirectoryPicker {
  static const MethodChannel channel = MethodChannel(
    'superagent/directory_picker',
  );

  /// True when [rawUrl] points to the local machine (so local Finder paths match Hub paths).
  static bool isLoopbackHubUrl(String rawUrl) {
    final uri = Uri.tryParse(rawUrl.trim());
    final host = uri?.host.toLowerCase() ?? '';
    return host == 'localhost' ||
        host == '127.0.0.1' ||
        host == '::1' ||
        host == '[::1]';
  }

  /// True when the native OS picker sheet can run and targets the same filesystem as the Hub.
  static bool shouldPreferNative({
    required String hubUrl,
    bool? isWebOverride,
    TargetPlatform? platformOverride,
  }) {
    final web = isWebOverride ?? kIsWeb;
    if (web) return false;
    final platform = platformOverride ?? defaultTargetPlatform;
    return platform == TargetPlatform.macOS && isLoopbackHubUrl(hubUrl);
  }

  static Future<String?> _invokePicker(
    String method, {
    String? initialDirectory,
    String? prompt,
    bool imagesOnly = false,
  }) async {
    final raw = await channel.invokeMethod<String>(method, {
      if (initialDirectory != null && initialDirectory.trim().isNotEmpty)
        'initialDirectory': initialDirectory.trim(),
      if (prompt != null && prompt.trim().isNotEmpty) 'prompt': prompt.trim(),
      if (imagesOnly) 'imagesOnly': true,
    });
    final trimmed = raw?.trim();
    return trimmed == null || trimmed.isEmpty ? null : trimmed;
  }

  /// Opens the native folder selection sheet, returning the selected path or `null` if cancelled.
  static Future<String?> pickDirectory({
    String? initialDirectory,
    String? prompt,
  }) => _invokePicker(
    'pickDirectory',
    initialDirectory: initialDirectory,
    prompt: prompt,
  );

  /// Opens the native file selection sheet, returning the selected path or `null` if cancelled.
  static Future<String?> pickFile({
    String? initialDirectory,
    String? prompt,
    bool imagesOnly = false,
  }) => _invokePicker(
    'pickFile',
    initialDirectory: initialDirectory,
    prompt: prompt,
    imagesOnly: imagesOnly,
  );
}

/// Injectable platform port for native folder/file selection dialogs.
abstract interface class DirectoryPickerPort {
  bool shouldPreferNative({required String hubUrl});
  Future<String?> pickDirectory({String? initialDirectory, String? prompt});
  Future<String?> pickFile({
    String? initialDirectory,
    String? prompt,
    bool imagesOnly = false,
  });
}

/// Default [DirectoryPickerPort] backed by [NativeDirectoryPicker].
class NativeDirectoryPickerPort implements DirectoryPickerPort {
  const NativeDirectoryPickerPort();

  @override
  bool shouldPreferNative({required String hubUrl}) =>
      NativeDirectoryPicker.shouldPreferNative(hubUrl: hubUrl);

  @override
  Future<String?> pickDirectory({String? initialDirectory, String? prompt}) =>
      NativeDirectoryPicker.pickDirectory(
        initialDirectory: initialDirectory,
        prompt: prompt,
      );

  @override
  Future<String?> pickFile({
    String? initialDirectory,
    String? prompt,
    bool imagesOnly = false,
  }) => NativeDirectoryPicker.pickFile(
    initialDirectory: initialDirectory,
    prompt: prompt,
    imagesOnly: imagesOnly,
  );
}

/// Derives a valid `@project` slug from a chosen filesystem path.
String suggestProjectNameFromPath(String rawPath) {
  var cleaned = rawPath.trim().replaceAll(RegExp(r'[/\\]+$'), '');
  if (cleaned.isEmpty || cleaned == '~') return '';
  final parts = cleaned.split(RegExp(r'[/\\]+')).where((p) => p.isNotEmpty);
  if (parts.isEmpty) return '';
  final last = parts.last;
  if (last == '~' || RegExp(r'^[A-Za-z]:$').hasMatch(last)) return '';
  final sanitized = last
      .replaceAll(RegExp(r'[\s@]+'), '-')
      .replaceAll(RegExp(r'^-+|-+$'), '');
  return sanitized;
}
