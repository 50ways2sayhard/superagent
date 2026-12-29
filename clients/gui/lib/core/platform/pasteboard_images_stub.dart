import 'dart:typed_data';

typedef WebPastedImage = ({Uint8List bytes, String mimeType});
typedef WebPasteImagesCallback = void Function(List<WebPastedImage> images);

bool get isWebPasteSupported => false;

void Function() listenForWebPasteImages(
  WebPasteImagesCallback onImages, {
  bool Function()? shouldHandle,
}) => () {};
