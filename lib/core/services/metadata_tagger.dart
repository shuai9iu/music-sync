import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:dio/io.dart';
import 'package:flutter/foundation.dart';

import '../models/track.dart';
import '../models/sync_target.dart';

class MetadataTagger {
  static Uint8List? _portableCover(Uint8List bytes) {
    final decoder = img.findDecoderForData(bytes);
    final info = decoder?.startDecode(bytes);
    if (info == null || info.width * info.height > 24000000) return null;
    final image = decoder!.decodeFrame(0);
    if (image == null) return null;
    final resized = math.max(image.width, image.height) <= 500
        ? image
        : img.copyResize(
            image,
            width: image.width >= image.height ? 500 : null,
            height: image.height > image.width ? 500 : null,
            interpolation: img.Interpolation.average,
          );
    return img.encodeJpg(resized, quality: 86);
  }

  static int? _year(Track track) {
    final year = int.tryParse('${track.extra['year']}');
    return year != null && year >= 1000 && year <= 9999 ? year : null;
  }

  static int? _number(Track track) {
    final number = int.tryParse('${track.extra['trackNumber']}');
    return number != null && number > 0 && number <= 65535 ? number : null;
  }

  static Future<Set<String>> missingFileFields(File file) async {
    final ext = p.extension(file.path).toLowerCase();
    if (!MetadataTagger.supportedExtensions.contains(ext)) return {};
    // MP3 ID3 frames are at the beginning. Other formats may put tags at the end.
    if (ext != '.mp3')
      return MetadataTagger.missingFields(await file.readAsBytes(), ext);
    final handle = await file.open();
    try {
      final header = await handle.read(10);
      if (header.length < 10 || latin1.decode(header.sublist(0, 3)) != 'ID3') {
        return MetadataTagger.missingFields(header, ext);
      }
      final size = header
          .skip(6)
          .fold(0, (value, byte) => (value << 7) | (byte & 127));
      await handle.setPosition(0);
      return MetadataTagger.missingFields(
        await handle.read(math.min(size + 10, 12 * 1024 * 1024)),
        ext,
      );
    } finally {
      await handle.close();
    }
  }

  static Set<String> missingMp3Fields(
    Uint8List bytes,
    Track track, {
    bool includeCover = true,
    bool includeLyrics = false,
  }) {
    final missing = <String>{};
    if (bytes.length < 10 ||
        bytes[0] != 0x49 ||
        bytes[1] != 0x44 ||
        bytes[2] != 0x33) {
      return {
        'title',
        if (track.artists.isNotEmpty) 'artist',
        if (track.album.isNotEmpty) 'album',
        if (includeCover && track.coverUrl?.isNotEmpty == true) 'cover',
        if (includeLyrics) 'lyrics',
      };
    }
    final major = bytes[3];
    if (major < 2 || major > 4) {
      return {
        'title',
        if (track.artists.isNotEmpty) 'artist',
        if (track.album.isNotEmpty) 'album',
      };
    }
    final tagSize =
        ((bytes[6] & 0x7f) << 21) |
        ((bytes[7] & 0x7f) << 14) |
        ((bytes[8] & 0x7f) << 7) |
        (bytes[9] & 0x7f);
    final end = (10 + tagSize).clamp(10, bytes.length);
    var position = 10;
    final found = <String>{};
    while (position + 10 <= end) {
      final id = ascii.decode(
        bytes.sublist(position, position + 4),
        allowInvalid: true,
      );
      if (id.trim().isEmpty) break;
      if (const {'TIT2', 'TPE1', 'TALB', 'APIC', 'USLT'}.contains(id)) {
        found.add(switch (id) {
          'TIT2' => 'title',
          'TPE1' => 'artist',
          'TALB' => 'album',
          'APIC' => 'cover',
          _ => 'lyrics',
        });
      }
      final frameSize = major == 4
          ? ((bytes[position + 4] & 0x7f) << 21) |
                ((bytes[position + 5] & 0x7f) << 14) |
                ((bytes[position + 6] & 0x7f) << 7) |
                (bytes[position + 7] & 0x7f)
          : (bytes[position + 4] << 24) |
                (bytes[position + 5] << 16) |
                (bytes[position + 6] << 8) |
                bytes[position + 7];
      if (frameSize <= 0 || position + 10 + frameSize > end) break;
      position += 10 + frameSize;
    }
    if (!found.contains('title')) missing.add('title');
    if (track.artists.isNotEmpty && !found.contains('artist'))
      missing.add('artist');
    if (track.album.isNotEmpty && !found.contains('album'))
      missing.add('album');
    if (includeCover &&
        track.coverUrl?.isNotEmpty == true &&
        !found.contains('cover'))
      missing.add('cover');
    if (includeLyrics && !found.contains('lyrics')) missing.add('lyrics');
    return missing;
  }

  static const supportedExtensions = {'.mp3', '.flac', '.m4a', '.mp4'};

  static Set<String> missingFields(Uint8List bytes, String extension) {
    const required = {'title', 'artist', 'album', 'cover', 'lyrics'};
    if (extension == '.mp3') {
      return missingMp3Fields(
        bytes,
        const Track(
          platformId: '',
          songId: '',
          title: '',
          artists: ['artist'],
          album: 'album',
          coverUrl: 'cover',
        ),
        includeLyrics: true,
      );
    }
    if (extension == '.flac') {
      final blocks = _flacBlocks(bytes);
      if (blocks == null) return {...required};
      final tags = <String>{};
      for (final block in blocks.items) {
        if (block.type == 6 && block.data.isNotEmpty) tags.add('cover');
        if (block.type != 4) continue;
        for (final comment in _vorbisComments(block.data) ?? const <String>[]) {
          final separator = comment.indexOf('=');
          if (separator > 0 &&
              comment.substring(separator + 1).trim().isNotEmpty) {
            tags.add(comment.substring(0, separator).toLowerCase());
          }
        }
      }
      return required.difference(tags);
    }
    final atoms = _mp4Atoms(bytes);
    final moov = atoms['moov'];
    final udta = moov == null ? null : _mp4Atoms(moov)['udta'];
    final meta = udta == null ? null : _mp4Atoms(udta)['meta'];
    final ilst = meta == null ? null : _mp4Atoms(meta, offset: 4)['ilst'];
    final tags = ilst == null ? const <String>{} : _mp4Atoms(ilst).keys.toSet();
    return {
      for (final field in _mp4FieldNames.entries)
        if (!tags.contains(field.value)) field.key,
    };
  }

  static Dio _directDio() {
    final client = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 8),
        receiveTimeout: const Duration(seconds: 12),
        responseType: ResponseType.bytes,
      ),
    );
    if (!kIsWeb && client.httpClientAdapter is IOHttpClientAdapter) {
      (client.httpClientAdapter as IOHttpClientAdapter).createHttpClient = () {
        final http = HttpClient();
        http.findProxy = (_) => 'DIRECT';
        return http;
      };
    }
    return client;
  }

  static Future<void> embedMetadata({
    required String filePath,
    required Track track,
    String? lyrics,
    Dio? dio,
    SyncCancelToken? cancelToken,
    bool fillMissingOnly = false,
  }) async {
    final lower = filePath.toLowerCase();
    final extension = p.extension(lower);
    if (!supportedExtensions.contains(extension)) {
      return;
    }

    final file = File(filePath);
    if (!await file.exists()) return;
    final bytes = await file.readAsBytes();
    final missing = fillMissingOnly ? missingFields(bytes, extension) : null;

    Uint8List? coverBytes;
    var coverMime = 'image/jpeg';
    if (track.coverUrl?.isNotEmpty == true &&
        (missing == null || missing.contains('cover'))) {
      final requestCancellation = cancelToken == null ? null : CancelToken();
      if (requestCancellation != null) {
        unawaited(
          cancelToken!.whenCancelled.then((_) => requestCancellation.cancel()),
        );
      }
      try {
        final client = dio ?? _directDio();
        try {
          final resp = await client.get<List<int>>(
            track.coverUrl!,
            cancelToken: requestCancellation,
          );
          final image = resp.data;
          if (image != null &&
              image.length >= 4 &&
              image.length <= 6 * 1024 * 1024) {
            if (image[0] == 0xff && image[1] == 0xd8 && image[2] == 0xff) {
              coverBytes = Uint8List.fromList(image);
            } else if (image[0] == 0x89 &&
                image[1] == 0x50 &&
                image[2] == 0x4e &&
                image[3] == 0x47) {
              coverMime = 'image/png';
              coverBytes = Uint8List.fromList(image);
            }
            if (coverBytes != null) {
              final portable = await compute(_portableCover, coverBytes);
              if (portable != null) {
                coverBytes = portable;
                coverMime = 'image/jpeg';
              }
            }
          }
        } finally {
          if (dio == null) client.close();
        }
      } catch (_) {
        // Cover download is best-effort.
      }
    }

    cancelToken?.throwIfCancelled();
    Uint8List? updated;
    if (lower.endsWith('.mp3')) {
      updated = _tagMp3(
        bytes,
        track,
        coverBytes,
        coverMime,
        lyrics,
        fillMissingOnly: fillMissingOnly,
      );
    } else if (lower.endsWith('.flac')) {
      updated = _tagFlac(
        bytes,
        track,
        coverBytes,
        coverMime,
        lyrics,
        fillMissingOnly,
      );
    } else {
      updated = _tagM4a(
        bytes,
        track,
        coverBytes,
        coverMime,
        lyrics,
        fillMissingOnly,
      );
    }

    if (updated != null) {
      final staging = await file.parent.createTemp('.music-sync-tags-');
      try {
        final tmp = File(p.join(staging.path, 'tagged'));
        await tmp.writeAsBytes(updated, flush: true);
        cancelToken?.throwIfCancelled();
        await tmp.rename(filePath);
      } finally {
        await staging.delete(recursive: true);
      }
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

  static Uint8List? _tagMp3(
    Uint8List bytes,
    Track track,
    Uint8List? cover,
    String coverMime,
    String? lyrics, {
    bool fillMissingOnly = false,
  }) {
    var audioStart = 0;
    final preservedFrames = <Uint8List>[];
    final existingIds = <String>{};
    if (bytes.length >= 10 &&
        bytes[0] == 0x49 &&
        bytes[1] == 0x44 &&
        bytes[2] == 0x33) {
      final tagSize =
          ((bytes[6] & 0x7F) << 21) |
          ((bytes[7] & 0x7F) << 14) |
          ((bytes[8] & 0x7F) << 7) |
          (bytes[9] & 0x7F);
      audioStart = (10 + tagSize).clamp(0, bytes.length);
      final major = bytes[3];
      if (major == 3 || major == 4) {
        var position = 10;
        while (position + 10 <= audioStart) {
          final id = ascii.decode(
            bytes.sublist(position, position + 4),
            allowInvalid: true,
          );
          if (id.trim().isEmpty) break;
          final frameSize = major == 4
              ? ((bytes[position + 4] & 0x7f) << 21) |
                    ((bytes[position + 5] & 0x7f) << 14) |
                    ((bytes[position + 6] & 0x7f) << 7) |
                    (bytes[position + 7] & 0x7f)
              : (bytes[position + 4] << 24) |
                    (bytes[position + 5] << 16) |
                    (bytes[position + 6] << 8) |
                    bytes[position + 7];
          final frameEnd = position + 10 + frameSize;
          if (frameSize <= 0 || frameEnd > audioStart) break;
          existingIds.add(id);
          final replaceable = const {'TIT2', 'TPE1', 'TALB', 'APIC', 'USLT'};
          if (fillMissingOnly || !replaceable.contains(id)) {
            final preserved = Uint8List.fromList(
              bytes.sublist(position, frameEnd),
            );
            if (major == 4) {
              preserved[4] = (frameSize >> 24) & 0xff;
              preserved[5] = (frameSize >> 16) & 0xff;
              preserved[6] = (frameSize >> 8) & 0xff;
              preserved[7] = frameSize & 0xff;
            }
            preservedFrames.add(preserved);
          }
          position = frameEnd;
        }
      }
    }

    if (fillMissingOnly &&
        (_year(track) == null ||
            existingIds.contains('TYER') ||
            existingIds.contains('TDRC')) &&
        (_number(track) == null || existingIds.contains('TRCK')) &&
        existingIds.contains('TIT2') &&
        (track.artists.isEmpty || existingIds.contains('TPE1')) &&
        (track.album.isEmpty || existingIds.contains('TALB')) &&
        (lyrics == null ||
            lyrics.trim().isEmpty ||
            existingIds.contains('USLT')) &&
        (cover == null || existingIds.contains('APIC'))) {
      return null;
    }

    final frames = BytesBuilder(copy: false);
    if (_year(track) case final year?
        when !existingIds.contains('TYER') && !existingIds.contains('TDRC')) {
      frames.add(_id3TextFrame('TYER', year.toString()));
    }
    if (_number(track) case final number? when !existingIds.contains('TRCK')) {
      frames.add(_id3TextFrame('TRCK', number.toString()));
    }
    if (!fillMissingOnly || !existingIds.contains('TIT2')) {
      frames.add(_id3TextFrame('TIT2', track.title));
    }
    if (track.artists.isNotEmpty &&
        (!fillMissingOnly || !existingIds.contains('TPE1'))) {
      frames.add(_id3TextFrame('TPE1', track.artists.join('/')));
    }
    if (track.album.isNotEmpty &&
        (!fillMissingOnly || !existingIds.contains('TALB'))) {
      frames.add(_id3TextFrame('TALB', track.album));
    }
    if (lyrics != null &&
        lyrics.trim().isNotEmpty &&
        (!fillMissingOnly || !existingIds.contains('USLT'))) {
      frames.add(_id3UsltFrame(lyrics));
    }
    if (cover != null &&
        cover.isNotEmpty &&
        (!fillMissingOnly || !existingIds.contains('APIC'))) {
      frames.add(_id3ApicFrame(cover, coverMime));
    }

    // New text comes first so a large existing cover cannot hide it from the
    // short device-side tag probe.
    for (final frame in preservedFrames) {
      frames.add(frame);
    }

    final frameBytes = frames.takeBytes();
    final len = frameBytes.length;
    final id3Header = Uint8List(10);
    id3Header.setRange(0, 3, ascii.encode('ID3'));
    id3Header[3] = 0x03;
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

  static List<String>? _vorbisComments(Uint8List data) {
    final view = ByteData.sublistView(data);
    if (data.length < 8) return null;
    var pos = 4 + view.getUint32(0, Endian.little);
    if (pos + 4 > data.length) return null;
    final count = view.getUint32(pos, Endian.little);
    pos += 4;
    final comments = <String>[];
    for (var i = 0; i < count; i++) {
      if (pos + 4 > data.length) return null;
      final size = view.getUint32(pos, Endian.little);
      pos += 4;
      if (pos + size > data.length) return null;
      comments.add(
        utf8.decode(data.sublist(pos, pos + size), allowMalformed: true),
      );
      pos += size;
    }
    return comments;
  }

  static Uint8List _buildVorbisCommentBlock(List<String> comments) {
    final vendor = utf8.encode('MusicSync');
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

  static ({List<({int type, Uint8List data})> items, int end})? _flacBlocks(
    Uint8List bytes,
  ) {
    if (bytes.length < 4 || latin1.decode(bytes.sublist(0, 4)) != 'fLaC')
      return null;
    final blocks = <({int type, Uint8List data})>[];
    var pos = 4;
    while (pos + 4 <= bytes.length) {
      final header = bytes[pos];
      final len =
          (bytes[pos + 1] << 16) | (bytes[pos + 2] << 8) | bytes[pos + 3];
      pos += 4;
      if (pos + len > bytes.length) return null;
      blocks.add((
        type: header & 0x7f,
        data: Uint8List.sublistView(bytes, pos, pos + len),
      ));
      pos += len;
      if (header & 0x80 != 0) return (items: blocks, end: pos);
    }
    return null;
  }

  static Uint8List? _tagFlac(
    Uint8List bytes,
    Track track,
    Uint8List? cover,
    String coverMime,
    String? lyrics,
    bool fillMissingOnly,
  ) {
    final parsed = _flacBlocks(bytes);
    if (parsed == null) return null;
    final comments = <String>[];
    final newBlocks = <({int type, Uint8List data})>[];
    for (final block in parsed.items) {
      if (block.type != 4) {
        newBlocks.add(block);
        continue;
      }
      final values = _vorbisComments(block.data);
      if (values == null) return null;
      comments.addAll(values);
    }
    final additions = <String, String>{
      if (_year(track) case final year?) 'DATE': year.toString(),
      if (_number(track) case final number?) 'TRACKNUMBER': number.toString(),
      'TITLE': track.title,
      if (track.artists.isNotEmpty) 'ARTIST': track.artists.join('/'),
      if (track.album.isNotEmpty) 'ALBUM': track.album,
      if (lyrics?.trim().isNotEmpty == true) 'LYRICS': lyrics!,
    };
    var changed = false;
    for (final value in additions.entries) {
      bool sameKey(String comment) =>
          comment.toUpperCase().startsWith('${value.key}=');
      if (fillMissingOnly &&
          comments.any(
            (comment) =>
                sameKey(comment) &&
                comment.substring(value.key.length + 1).trim().isNotEmpty,
          ))
        continue;
      comments.removeWhere(sameKey);
      comments.add('${value.key}=${value.value}');
      changed = true;
    }
    final addCover =
        cover != null &&
        (fillMissingOnly ? !newBlocks.any((block) => block.type == 6) : true);
    if (addCover) {
      if (!fillMissingOnly) newBlocks.removeWhere((block) => block.type == 6);
      newBlocks.add((type: 6, data: _buildFlacPictureBlock(cover, coverMime)));
    }
    if (!changed && !addCover) return null;
    newBlocks.add((type: 4, data: _buildVorbisCommentBlock(comments)));
    final pos = parsed.end;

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

  static List<int> _be32(int v) => [
    (v >> 24) & 0xFF,
    (v >> 16) & 0xFF,
    (v >> 8) & 0xFF,
    v & 0xFF,
  ];

  static Uint8List _mp4Box(String type, List<int> payload) {
    final total = 8 + payload.length;
    final b = BytesBuilder(copy: false)
      ..add(_be32(total))
      ..add(latin1.encode(type))
      ..add(payload);
    return b.takeBytes();
  }

  static Uint8List _ilstTextItem(String atomType, String value) {
    final dataPayload = BytesBuilder(copy: false)
      ..add([0, 0, 0, 1, 0, 0, 0, 0]) // type=1 (UTF-8)
      ..add(utf8.encode(value));
    return _mp4Box(atomType, _mp4Box('data', dataPayload.takeBytes()));
  }

  static Uint8List _ilstCoverItem(Uint8List cover, String mime) {
    final typeCode = mime == 'image/png' ? 14 : 13;
    final dataPayload = BytesBuilder(copy: false)
      ..add([0, 0, 0, typeCode, 0, 0, 0, 0])
      ..add(cover);
    return _mp4Box('covr', _mp4Box('data', dataPayload.takeBytes()));
  }

  static void _shiftChunkOffsets(Uint8List box, int start, int end, int delta) {
    var pos = start;
    while (pos + 8 <= end) {
      final size = _readBe32(box, pos);
      if (size < 8 || pos + size > end) break;
      final type = latin1.decode(box.sublist(pos + 4, pos + 8));
      if (type == 'stco' && pos + 16 <= pos + size) {
        final count = _readBe32(box, pos + 12);
        for (
          var i = 0;
          i < count && pos + 16 + (i + 1) * 4 <= pos + size;
          i++
        ) {
          final offPos = pos + 16 + i * 4;
          final oldOff = _readBe32(box, offPos);
          final newOff = oldOff + delta;
          box[offPos] = (newOff >> 24) & 0xFF;
          box[offPos + 1] = (newOff >> 16) & 0xFF;
          box[offPos + 2] = (newOff >> 8) & 0xFF;
          box[offPos + 3] = newOff & 0xFF;
        }
      } else if (type == 'co64' && pos + 16 <= pos + size) {
        final count = _readBe32(box, pos + 12);
        final bd = ByteData.sublistView(box);
        for (
          var i = 0;
          i < count && pos + 16 + (i + 1) * 8 <= pos + size;
          i++
        ) {
          final offPos = pos + 16 + i * 8;
          final oldOff = bd.getUint64(offPos, Endian.big);
          bd.setUint64(offPos, oldOff + delta, Endian.big);
        }
      } else if (const {'trak', 'mdia', 'minf', 'stbl'}.contains(type)) {
        _shiftChunkOffsets(box, pos + 8, pos + size, delta);
      }
      pos += size;
    }
  }

  static int _readBe32(Uint8List b, int offset) =>
      (b[offset] << 24) |
      (b[offset + 1] << 16) |
      (b[offset + 2] << 8) |
      b[offset + 3];

  static const _mp4FieldNames = {
    'title': '\xA9nam',
    'artist': '\xA9ART',
    'album': '\xA9alb',
    'lyrics': '\xA9lyr',
    'cover': 'covr',
  };

  static Map<String, Uint8List> _mp4Atoms(Uint8List bytes, {int offset = 0}) {
    final atoms = <String, Uint8List>{};
    for (var pos = offset; pos + 8 <= bytes.length;) {
      final size = _readBe32(bytes, pos);
      if (size < 8 || pos + size > bytes.length) break;
      final type = latin1.decode(bytes.sublist(pos + 4, pos + 8));
      atoms[type] = Uint8List.sublistView(bytes, pos + 8, pos + size);
      pos += size;
    }
    return atoms;
  }

  static Uint8List? _tagM4a(
    Uint8List bytes,
    Track track,
    Uint8List? cover,
    String coverMime,
    String? lyrics,
    bool fillMissingOnly,
  ) {
    if (bytes.length < 12) return null;
    int moovOffset = -1;
    int moovSize = 0;
    int mdatOffset = -1;
    var pos = 0;
    while (pos + 8 <= bytes.length) {
      final size = _readBe32(bytes, pos);
      if (size < 8 || pos + size > bytes.length) break;
      final type = latin1.decode(bytes.sublist(pos + 4, pos + 8));
      if (type == 'moov') {
        moovOffset = pos;
        moovSize = size;
      } else if (type == 'mdat') {
        mdatOffset = pos;
      }
      pos += size;
    }
    if (moovOffset < 0) return null;

    final originalMoov = Uint8List.sublistView(
      bytes,
      moovOffset + 8,
      moovOffset + moovSize,
    );
    final originalUdta = _mp4Atoms(originalMoov)['udta'];
    final udtaChildren = originalUdta == null
        ? <String, Uint8List>{}
        : _mp4Atoms(originalUdta);
    final originalMeta = udtaChildren['meta'];
    final metaChildren = originalMeta == null
        ? <String, Uint8List>{}
        : _mp4Atoms(originalMeta, offset: 4);
    final originalIlst = metaChildren['ilst'];
    final existing = originalIlst == null
        ? <String, Uint8List>{}
        : _mp4Atoms(originalIlst);
    final generated = <String, Uint8List>{};
    void addText(String field, String value) {
      final atom = _mp4FieldNames[field]!;
      if (value.trim().isEmpty ||
          (fillMissingOnly && existing.containsKey(atom)))
        return;
      generated[atom] = _ilstTextItem(atom, value);
    }

    if (_year(track) case final year? when !existing.containsKey('©day')) {
      generated['©day'] = _ilstTextItem('©day', year.toString());
    }
    if (_number(track) case final number? when !existing.containsKey('trkn')) {
      generated['trkn'] = _mp4Box(
        'trkn',
        _mp4Box('data', [
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          number >> 8,
          number & 255,
          0,
          0,
          0,
          0,
        ]),
      );
    }
    addText('title', track.title);
    if (track.artists.isNotEmpty) addText('artist', track.artistDisplay);
    addText('album', track.album);
    addText('lyrics', lyrics ?? '');
    if (cover != null && (!fillMissingOnly || !existing.containsKey('covr'))) {
      generated['covr'] = _ilstCoverItem(cover, coverMime);
    }
    if (generated.isEmpty) return null;
    final ilstContent = BytesBuilder(copy: false);
    for (final entry in existing.entries) {
      if (!generated.containsKey(entry.key))
        ilstContent.add(_mp4Box(entry.key, entry.value));
    }
    for (final item in generated.values) {
      ilstContent.add(item);
    }
    final ilstBox = _mp4Box('ilst', ilstContent.takeBytes());
    final hdlrPayload = Uint8List.fromList([
      0, 0, 0, 0, // version + flags
      0, 0, 0, 0, // pre_defined
      ...ascii.encode('mdir'),
      ...ascii.encode('appl'),
      0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    ]);
    final metaPayload = BytesBuilder(copy: false)
      ..add(
        originalMeta != null && originalMeta.length >= 4
            ? originalMeta.sublist(0, 4)
            : [0, 0, 0, 0],
      );
    if (!metaChildren.containsKey('hdlr'))
      metaPayload.add(_mp4Box('hdlr', hdlrPayload));
    for (final entry in metaChildren.entries) {
      if (entry.key != 'ilst') metaPayload.add(_mp4Box(entry.key, entry.value));
    }
    metaPayload.add(ilstBox);
    final udtaPayload = BytesBuilder(copy: false);
    for (final entry in udtaChildren.entries) {
      if (entry.key != 'meta') udtaPayload.add(_mp4Box(entry.key, entry.value));
    }
    udtaPayload.add(_mp4Box('meta', metaPayload.takeBytes()));
    final udtaBox = _mp4Box('udta', udtaPayload.takeBytes());

    final moovContent = BytesBuilder(copy: false);
    var mPos = moovOffset + 8;
    final mEnd = moovOffset + moovSize;
    while (mPos + 8 <= mEnd) {
      final cSize = _readBe32(bytes, mPos);
      if (cSize < 8 || mPos + cSize > mEnd) break;
      final cType = latin1.decode(bytes.sublist(mPos + 4, mPos + 8));
      if (cType != 'udta') {
        moovContent.add(Uint8List.sublistView(bytes, mPos, mPos + cSize));
      }
      mPos += cSize;
    }
    moovContent.add(udtaBox);

    final newMoov = _mp4Box('moov', moovContent.takeBytes());
    if (mdatOffset > moovOffset) {
      final delta = newMoov.length - moovSize;
      if (delta != 0) {
        _shiftChunkOffsets(newMoov, 8, newMoov.length, delta);
      }
    }

    final out = BytesBuilder(copy: false)
      ..add(Uint8List.sublistView(bytes, 0, moovOffset))
      ..add(newMoov)
      ..add(Uint8List.sublistView(bytes, moovOffset + moovSize));
    return out.takeBytes();
  }
}
