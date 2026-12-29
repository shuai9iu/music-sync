import 'dart:convert';
import 'dart:typed_data';

import 'package:charset/charset.dart' show gbk;

import '../models/sync_target.dart';

/// Sidecar encoding is independent of embedded ID3 / Vorbis lyrics.
class LrcCodec {
  static Uint8List encode(String text, LrcEncoding encoding) {
    final clean = text
        .replaceFirst(RegExp(r'^\uFEFF'), '')
        .replaceAll(RegExp(r'\r\n?|\n'), '\n')
        .replaceFirst(RegExp(r'\n+$'), '')
        .replaceAll('\n', '\r\n');
    final value = '$clean\r\n';
    switch (encoding) {
      case LrcEncoding.utf8Bom:
        return utf8.encode('\uFEFF$value');
      case LrcEncoding.utf16le:
        final bytes = ByteData((value.length + 1) * 2)
          ..setUint16(0, 0xfeff, Endian.little);
        for (var i = 0; i < value.length; i++) {
          bytes.setUint16(2 + 2 * i, value.codeUnitAt(i), Endian.little);
        }
        return bytes.buffer.asUint8List();
      case LrcEncoding.gbk:
        final bytes = gbk.encode(value);
        // The encoder substitutes unsupported characters without reporting it.
        // Never silently destroy text when migrating a user's existing file.
        if (gbk.decode(bytes) != value) {
          throw const FormatException(
            '歌词含 GBK 不支持的字符，请改用 UTF-8 BOM 或 UTF-16LE',
          );
        }
        return Uint8List.fromList(bytes);
    }
  }

  static String decode(Uint8List raw, {LrcEncoding? encoding}) {
    if (raw.length >= 2 &&
        ((raw[0] == 0xff && raw[1] == 0xfe) ||
            (raw[0] == 0xfe && raw[1] == 0xff))) {
      if (raw.length.isOdd) throw const FormatException('UTF-16 歌词不完整');
      final bytes = ByteData.sublistView(raw);
      final endian = raw[0] == 0xff ? Endian.little : Endian.big;
      return String.fromCharCodes([
        for (var i = 2; i < raw.length; i += 2) bytes.getUint16(i, endian),
      ]);
    }
    if (encoding == LrcEncoding.gbk) return gbk.decode(raw);
    try {
      return utf8.decode(raw);
    } on FormatException {
      if (encoding != null) rethrow;
      return gbk.decode(raw);
    }
  }
}
