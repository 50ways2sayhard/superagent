import 'dart:convert';

import 'package:equatable/equatable.dart';
import 'package:flutter/foundation.dart';

/// A pasted image attachment, carried base64-encoded in client payloads and
/// conversation/ticket input messages.
class ImageAttachmentView extends Equatable {
  final String data;
  final String mimeType;
  final int bytes;

  const ImageAttachmentView({
    required this.data,
    required this.mimeType,
    required this.bytes,
  });

  factory ImageAttachmentView.fromJson(Map<String, dynamic> json) {
    return ImageAttachmentView(
      data: json['data'] as String? ?? '',
      mimeType: json['mimeType'] as String? ?? '',
      bytes: (json['bytes'] as num?)?.toInt() ?? 0,
    );
  }

  factory ImageAttachmentView.fromBytes(Uint8List bytes, String mimeType) {
    return ImageAttachmentView(
      data: base64Encode(bytes),
      mimeType: mimeType,
      bytes: bytes.length,
    );
  }

  Map<String, dynamic> toJson() => {
    'data': data,
    'mimeType': mimeType,
    'bytes': bytes,
  };

  Uint8List decodeBytes() {
    try {
      return base64Decode(data);
    } catch (_) {
      return Uint8List(0);
    }
  }

  @override
  List<Object?> get props => [data, mimeType, bytes];
}
