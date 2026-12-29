import 'dart:typed_data';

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

bool get isWebPasteSupported => false;

void Function() listenForWebPasteImages(
  WebPasteImagesCallback onImages, {
  bool Function()? shouldHandle,
  WebPasteAcceptedCallback? onPasteAccepted,
  int? maxImageBytes,
}) => () {};
