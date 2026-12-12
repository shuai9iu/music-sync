import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../models/track.dart';

class MetadataTagger {
  static Future<void> embedMetadata({
    required String filePath,
    required Track track,
    String? lyrics,
    Dio? dio,
  }) async {
    final lower = filePath.toLowerCase();
    if (!lower.endsWith('.mp3') && !lower.endsWith('.flac')) {
      return;
    }

    Uint8List? coverBytes;
    var coverMime = 'image/jpeg';
    if (track.coverUrl != null && track.coverUrl!.isNotEmpty) {
      try {
        final client = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 8),
              receiveTimeout: const Duration(seconds: 12),
              responseType: ResponseType.bytes,
            ));
        final resp = await client.get<List<int>>(track.coverUrl!);
        if (resp.data != null && resp.data!.isNotEmpty) {
          coverBytes = Uint8List.fromList(resp.data!);
          if (coverBytes.length >= 4 &&
              coverBytes[0] == 0x89 &&
              coverBytes[1] == 0x50) {
            coverMime = 'image/png';
          }
        }
      } catch (_) {
        // Cover download is best-effort.
      }
    }

    final file = File(filePath);
    if (!await file.exists()) return;
    final bytes = await file.readAsBytes();

    Uint8List? updated;
    if (lower.endsWith('.mp3')) {
      updated = _tagMp3(bytes, track, coverBytes, coverMime, lyrics);
    } else if (lower.endsWith('.flac')) {
      updated = _tagFlac(bytes, track, coverBytes, coverMime, lyrics);
    }

    if (updated != null) {
      final tmp = File('$filePath.tag.tmp');
      await tmp.writeAsBytes(updated, flush: true);
      await tmp.rename(filePath);
    }
  }

  static Uint8List _encodeUtf16LeWithBom(String text) {
    final units = text.codeUnits;
    final out = Uint8List(2 + units.length * 2);
    out[0] = 0xFF;
    out[1] = 0xFE;
    for (var i = 0; i < units.length; i++) {
      out[2 + i * 2] = units[i] & 0xFF;
      out[2 + i * 2 + 1] = (units[i] >> 8) & 0xFF;
    }
    return out;
  }

  static Uint8List _id3TextFrame(String id, String value) {
    final payload = BytesBuilder(copy: false)
      ..addByte(0x01) // UTF-16 with BOM
      ..add(_encodeUtf16LeWithBom(value));
    final body = payload.takeBytes();
    final header = Uint8List(10);
    header.setRange(0, 4, ascii.encode(id));
    header[4] = (body.length >> 24) & 0xFF;
    header[5] = (body.length >> 16) & 0xFF;
    header[6] = (body.length >> 8) & 0xFF;
    header[7] = body.length & 0xFF;
    return Uint8List.fromList([...header, ...body]);
  }

  static Uint8List _id3UsltFrame(String lyrics) {
    final payload = BytesBuilder(copy: false)
      ..addByte(0x01) // UTF-16 with BOM
      ..add(ascii.encode('und'))
      ..add([0xFF, 0xFE, 0x00, 0x00]) // empty descriptor
      ..add(_encodeUtf16LeWithBom(lyrics));
    final body = payload.takeBytes();
    final header = Uint8List(10);
    header.setRange(0, 4, ascii.encode('USLT'));
    header[4] = (body.length >> 24) & 0xFF;
    header[5] = (body.length >> 16) & 0xFF;
    header[6] = (body.length >> 8) & 0xFF;
    header[7] = body.length & 0xFF;
    return Uint8List.fromList([...header, ...body]);
  }

  static Uint8List _id3ApicFrame(Uint8List image, String mime) {
    final payload = BytesBuilder(copy: false)
      ..addByte(0x00) // ISO-8859-1 mime
      ..add(ascii.encode(mime))
      ..addByte(0x00)
      ..addByte(0x03) // Front cover
      ..addByte(0x00) // empty description
      ..add(image);
    final body = payload.takeBytes();
    final header = Uint8List(10);
    header.setRange(0, 4, ascii.encode('APIC'));
    header[4] = (body.length >> 24) & 0xFF;
    header[5] = (body.length >> 16) & 0xFF;
    header[6] = (body.length >> 8) & 0xFF;
    header[7] = body.length & 0xFF;
    return Uint8List.fromList([...header, ...body]);
  }

  static Uint8List _tagMp3(
    Uint8List bytes,
    Track track,
    Uint8List? cover,
    String coverMime,
    String? lyrics,
  ) {
    var audioStart = 0;
    if (bytes.length >= 10 &&
        bytes[0] == 0x49 &&
        bytes[1] == 0x44 &&
        bytes[2] == 0x33) {
      final tagSize = ((bytes[6] & 0x7F) << 21) |
          ((bytes[7] & 0x7F) << 14) |
          ((bytes[8] & 0x7F) << 7) |
          (bytes[9] & 0x7F);
      audioStart = (10 + tagSize).clamp(0, bytes.length);
    }

    final frames = BytesBuilder(copy: false)
      ..add(_id3TextFrame('TIT2', track.title));
    if (track.artists.isNotEmpty) {
      frames.add(_id3TextFrame('TPE1', track.artists.join('/')));
    }
    if (track.album.isNotEmpty) {
      frames.add(_id3TextFrame('TALB', track.album));
    }
    if (lyrics != null && lyrics.trim().isNotEmpty) {
      frames.add(_id3UsltFrame(lyrics));
    }
    if (cover != null && cover.isNotEmpty) {
      frames.add(_id3ApicFrame(cover, coverMime));
    }

    final frameBytes = frames.takeBytes();
    final len = frameBytes.length;
    final id3Header = Uint8List(10);
    id3Header.setRange(0, 3, ascii.encode('ID3'));
    id3Header[3] = 0x03; // v2.3
    id3Header[4] = 0x00;
    id3Header[5] = 0x00;
    id3Header[6] = (len >> 21) & 0x7F;
    id3Header[7] = (len >> 14) & 0x7F;
    id3Header[8] = (len >> 7) & 0x7F;
    id3Header[9] = len & 0x7F;

    final out = BytesBuilder(copy: false)
      ..add(id3Header)
      ..add(frameBytes)
      ..add(Uint8List.sublistView(bytes, audioStart));
    return out.takeBytes();
  }

  static void _writeUint32LE(BytesBuilder b, int v) {
    b.add([v & 0xFF, (v >> 8) & 0xFF, (v >> 16) & 0xFF, (v >> 24) & 0xFF]);
  }

  static void _writeUint32BE(BytesBuilder b, int v) {
    b.add([(v >> 24) & 0xFF, (v >> 16) & 0xFF, (v >> 8) & 0xFF, v & 0xFF]);
  }

  static Uint8List _buildVorbisCommentBlock(Track track, String? lyrics) {
    final vendor = utf8.encode('MusicSync');
    final comments = <String>[
      'TITLE=${track.title}',
      if (track.artists.isNotEmpty) 'ARTIST=${track.artists.join('/')}',
      if (track.album.isNotEmpty) 'ALBUM=${track.album}',
      if (lyrics != null && lyrics.trim().isNotEmpty) 'LYRICS=$lyrics',
    ];
    final b = BytesBuilder(copy: false);
    _writeUint32LE(b, vendor.length);
    b.add(vendor);
    _writeUint32LE(b, comments.length);
    for (final c in comments) {
      final encoded = utf8.encode(c);
      _writeUint32LE(b, encoded.length);
      b.add(encoded);
    }
    return b.takeBytes();
  }

  static Uint8List _buildFlacPictureBlock(Uint8List cover, String mime) {
    final mimeBytes = ascii.encode(mime);
    final b = BytesBuilder(copy: false);
    _writeUint32BE(b, 3); // Front cover
    _writeUint32BE(b, mimeBytes.length);
    b.add(mimeBytes);
    _writeUint32BE(b, 0); // description length
    _writeUint32BE(b, 0); // width
    _writeUint32BE(b, 0); // height
    _writeUint32BE(b, 0); // color depth
    _writeUint32BE(b, 0); // colors
    _writeUint32BE(b, cover.length);
    b.add(cover);
    return b.takeBytes();
  }

  static Uint8List? _tagFlac(
    Uint8List bytes,
    Track track,
    Uint8List? cover,
    String coverMime,
    String? lyrics,
  ) {
    if (bytes.length < 4 ||
        bytes[0] != 0x66 ||
        bytes[1] != 0x4C ||
        bytes[2] != 0x61 ||
        bytes[3] != 0x43) {
      return null;
    }

    final keptBlocks = <({int type, Uint8List data})>[];
    var pos = 4;
    var isLast = false;
    while (!isLast && pos + 4 <= bytes.length) {
      final header = bytes[pos];
      isLast = (header & 0x80) != 0;
      final type = header & 0x7F;
      final len =
          (bytes[pos + 1] << 16) | (bytes[pos + 2] << 8) | bytes[pos + 3];
      pos += 4;
      if (pos + len > bytes.length) return null;
      if (type != 4 && type != 6 && type != 1) {
        keptBlocks.add((type: type, data: Uint8List.sublistView(bytes, pos, pos + len)));
      }
      pos += len;
    }

    final newBlocks = <({int type, Uint8List data})>[
      ...keptBlocks,
      (type: 4, data: _buildVorbisCommentBlock(track, lyrics)),
      if (cover != null && cover.isNotEmpty)
        (type: 6, data: _buildFlacPictureBlock(cover, coverMime)),
    ];

    final out = BytesBuilder(copy: false)..add(ascii.encode('fLaC'));
    for (var i = 0; i < newBlocks.length; i++) {
      final block = newBlocks[i];
      final lastFlag = i == newBlocks.length - 1 ? 0x80 : 0x00;
      final len = block.data.length;
      out.add([
        lastFlag | (block.type & 0x7F),
        (len >> 16) & 0xFF,
        (len >> 8) & 0xFF,
        len & 0xFF,
      ]);
      out.add(block.data);
    }
    out.add(Uint8List.sublistView(bytes, pos));
    return out.takeBytes();
  }
}
