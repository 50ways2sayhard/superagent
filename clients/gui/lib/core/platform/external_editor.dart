import 'external_editor_stub.dart'
    if (dart.library.io) 'external_editor_io.dart'
    as impl;

/// Injectable platform port for opening a local file or repository directory
/// in the user's configured desktop IDE / editor or revealing it in the OS
/// file manager.
abstract interface class ExternalEditorPort {
  bool get isSupported;
  Future<bool> openInIde(String path);
  Future<bool> revealInFileManager(String path);
}

/// Default [ExternalEditorPort] backed by desktop OS process launching (or a
/// no-op unsupported stub on Web).
class PlatformExternalEditorPort implements ExternalEditorPort {
  const PlatformExternalEditorPort();

  @override
  bool get isSupported => impl.isExternalEditorSupported;

  @override
  Future<bool> openInIde(String path) => impl.openPathInExternalEditor(path);

  @override
  Future<bool> revealInFileManager(String path) =>
      impl.revealPathInFileManager(path);
}
