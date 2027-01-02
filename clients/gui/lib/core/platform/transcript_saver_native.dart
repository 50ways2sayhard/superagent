import 'dart:convert';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';

Future<String?> saveMarkdownFile({
  required String filename,
  required String content,
}) async {
  final location = await getSaveLocation(
    suggestedName: filename,
    acceptedTypeGroups: const [
      XTypeGroup(
        label: 'Markdown',
        extensions: ['md'],
        mimeTypes: ['text/markdown'],
      ),
    ],
  );
  if (location == null) return null;
  final bytes = Uint8List.fromList(utf8.encode(content));
  final file = XFile.fromData(bytes, name: filename, mimeType: 'text/markdown');
  await file.saveTo(location.path);
  return location.path;
}
