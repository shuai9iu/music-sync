import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:pointycastle/export.dart';

class _Mp4Box {
  const _Mp4Box(this.type, this.offset, this.size, this.data);
  final String type;
  final int offset;
  final int size;
  final Uint8List data;

  bool get isEmpty => size == 0;
}

class SodaDecryptResult {
  const SodaDecryptResult({
    required this.bytes,
    required this.extension,
  });

  final Uint8List bytes;
  final String extension;
}

class SodaDecryptor {
  static int _bitCount(int value) {
    var current = value & 0xffffffff;
    current = current - ((current >> 1) & 0x55555555);
    current = (current & 0x33333333) + ((current >> 2) & 0x33333333);
    return (((current + (current >> 4)) & 0x0f0f0f0f) * 0x01010101) >> 24;
  }

  static int _decodeBase36(int charCode) {
    if (charCode >= 48 && charCode <= 57) return charCode - 48;
    if (charCode >= 97 && charCode <= 122) return charCode - 97 + 10;
    return 0xff;
  }

  static Uint8List _decryptSpadeInner(Uint8List spadeKey) {
    final result = Uint8List(spadeKey.length);
    final working = Uint8List(spadeKey.length + 2);
    working[0] = 0xfa;
    working[1] = 0x55;
    working.setRange(2, working.length, spadeKey);

    for (var i = 0; i < result.length; i++) {
      var value = (spadeKey[i] ^ working[i]) - _bitCount(i) - 21;
      while (value < 0) {
        value += 0xff;
      }
      result[i] = value & 0xff;
    }
    return result;
  }

  static String decryptSpadeA(String spadeA) {
    try {
      final bytes = base64Decode(spadeA.trim());
      if (bytes.length < 3) return '';
      final paddingLength = (bytes[0] ^ bytes[1] ^ bytes[2]) - 48;
      if (paddingLength < 0 || bytes.length < paddingLength + 2) return '';
      final innerInput = bytes.sublist(1, bytes.length - paddingLength);
      final temp = _decryptSpadeInner(Uint8List.fromList(innerInput));
      if (temp.isEmpty) return '';
      final skipBytes = _decodeBase36(temp[0]);
      final decodedLen = bytes.length - paddingLength - 2;
      final endIndex = 1 + decodedLen - skipBytes;
      if (endIndex <= 1 || endIndex > temp.length) return '';
      return utf8.decode(temp.sublist(1, endIndex));
    } catch (_) {
      return '';
    }
  }

  static Uint8List _hexToBytes(String hex) {
    final clean = hex.trim();
    final out = Uint8List(clean.length ~/ 2);
    for (var i = 0; i < out.length; i++) {
      out[i] = int.parse(clean.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return out;
  }

  static Uint8List _aes128CtrDecrypt(
    Uint8List key,
    Uint8List iv,
    Uint8List encrypted,
  ) {
    final cipher = SICStreamCipher(AESEngine())
      ..init(false, ParametersWithIV(KeyParameter(key), iv));
    return cipher.process(encrypted);
  }

  static int _readUInt32BE(Uint8List buf, int offset) {
    return (buf[offset] << 24) |
        (buf[offset + 1] << 16) |
        (buf[offset + 2] << 8) |
        buf[offset + 3];
  }

  static _Mp4Box _findBox(
    Uint8List buf,
    String targetType, [
    int start = 0,
    int? end,
  ]) {
    final limit = end ?? buf.length;
    var pos = start;
    while (pos + 8 <= limit) {
      var size = _readUInt32BE(buf, pos);
      final type = ascii.decode(buf.sublist(pos + 4, pos + 8), allowInvalid: true);
      if (size == 0) {
        size = limit - pos;
      } else if (size == 1 && pos + 16 <= limit) {
        // 64-bit extended size (use lower 32 bits for in-memory audio files)
        size = _readUInt32BE(buf, pos + 12);
      }
      if (size < 8 || pos + size > limit) break;
      if (type == targetType) {
        return _Mp4Box(
          type,
          pos,
          size,
          Uint8List.sublistView(buf, pos + 8, pos + size),
        );
      }
      pos += size;
    }
    return _Mp4Box(targetType, 0, 0, Uint8List(0));
  }

  static List<int> _parseStco(Uint8List data) {
    if (data.length < 8) return const [];
    final count = _readUInt32BE(data, 4);
    final out = <int>[];
    for (var i = 0; i < count && 8 + i * 4 + 4 <= data.length; i++) {
      out.add(_readUInt32BE(data, 8 + i * 4));
    }
    return out;
  }

  static List<int> _parseCo64(Uint8List data) {
    if (data.length < 8) return const [];
    final count = _readUInt32BE(data, 4);
    final out = <int>[];
    for (var i = 0; i < count && 8 + i * 8 + 8 <= data.length; i++) {
      final hi = _readUInt32BE(data, 8 + i * 8);
      final lo = _readUInt32BE(data, 8 + i * 8 + 4);
      out.add((hi << 32) | lo);
    }
    return out;
  }

  static List<({int firstChunk, int samplesPerChunk})> _parseStsc(
    Uint8List data,
  ) {
    if (data.length < 8) return const [];
    final count = _readUInt32BE(data, 4);
    final out = <({int firstChunk, int samplesPerChunk})>[];
    for (var i = 0; i < count && 8 + i * 12 + 8 <= data.length; i++) {
      final firstChunk = _readUInt32BE(data, 8 + i * 12);
      final samplesPerChunk = _readUInt32BE(data, 8 + i * 12 + 4);
      out.add((firstChunk: firstChunk, samplesPerChunk: samplesPerChunk));
    }
    return out;
  }

  static List<int> _computeSampleOffsets(
    _Mp4Box stbl,
    List<int> sampleSizes,
    int fallbackStart,
  ) {
    final stcoBox = _findBox(stbl.data, 'stco');
    final co64Box = _findBox(stbl.data, 'co64');
    final stscBox = _findBox(stbl.data, 'stsc');

    final chunkOffsets = !stcoBox.isEmpty
        ? _parseStco(stcoBox.data)
        : (!co64Box.isEmpty ? _parseCo64(co64Box.data) : const <int>[]);
    final stscEntries = !stscBox.isEmpty
        ? _parseStsc(stscBox.data)
        : const <({int firstChunk, int samplesPerChunk})>[];

    if (chunkOffsets.isEmpty || stscEntries.isEmpty) {
      final offsets = <int>[];
      var pos = fallbackStart;
      for (final size in sampleSizes) {
        offsets.add(pos);
        pos += size;
      }
      return offsets;
    }

    final offsets = <int>[];
    var sampleIdx = 0;
    var stscIdx = 0;
    for (var chunkNum = 1;
        chunkNum <= chunkOffsets.length && sampleIdx < sampleSizes.length;
        chunkNum++) {
      while (stscIdx + 1 < stscEntries.length &&
          stscEntries[stscIdx + 1].firstChunk <= chunkNum) {
        stscIdx++;
      }
      final samplesInChunk = stscEntries[stscIdx].samplesPerChunk;
      var pos = chunkOffsets[chunkNum - 1];
      for (var s = 0;
          s < samplesInChunk && sampleIdx < sampleSizes.length;
          s++) {
        offsets.add(pos);
        pos += sampleSizes[sampleIdx];
        sampleIdx++;
      }
    }

    while (sampleIdx < sampleSizes.length) {
      final prev = offsets.isEmpty
          ? fallbackStart
          : offsets.last + sampleSizes[sampleIdx - 1];
      offsets.add(prev);
      sampleIdx++;
    }
    return offsets;
  }

  static List<int> _parseStsz(Uint8List data) {
    final sampleSize = _readUInt32BE(data, 4);
    final count = _readUInt32BE(data, 8);
    if (sampleSize != 0) {
      return List<int>.filled(count, sampleSize);
    }
    return List<int>.generate(
      count,
      (i) => _readUInt32BE(data, 12 + i * 4),
    );
  }

  static List<Uint8List> _parseSenc(Uint8List data) {
    final count = _readUInt32BE(data, 4);
    final ivs = <Uint8List>[];
    var pos = 8;
    for (var i = 0; i < count; i++) {
      final iv = Uint8List(16);
      iv.setRange(0, 8, data, pos);
      ivs.add(iv);
      pos += 8;
    }
    return ivs;
  }

  static Uint8List _scanForFlacMetadata(Uint8List stsdData) {
    // Look for 'dfLa'
    for (var i = 4; i + 4 <= stsdData.length; i++) {
      if (stsdData[i] == 0x64 &&
          stsdData[i + 1] == 0x66 &&
          stsdData[i + 2] == 0x4c &&
          stsdData[i + 3] == 0x61) {
        final boxSize = _readUInt32BE(stsdData, i - 4);
        final start = i + 4;
        final end = (i - 4 + boxSize).clamp(start, stsdData.length);
        return Uint8List.sublistView(stsdData, start, end);
      }
    }
    return Uint8List(0);
  }

  static String detectPlaintextContainer(Uint8List buf) {
    if (buf.length < 12) return '';
    final head4 = ascii.decode(buf.sublist(0, 4), allowInvalid: true);
    if (head4 == 'fLaC') return '.flac';
    if (ascii.decode(buf.sublist(4, 8), allowInvalid: true) == 'ftyp') {
      return '.m4a';
    }
    if (head4 == 'OggS') return '.ogg';
    if (head4 == 'RIFF' &&
        ascii.decode(buf.sublist(8, 12), allowInvalid: true) == 'WAVE') {
      return '.wav';
    }
    if (ascii.decode(buf.sublist(0, 3), allowInvalid: true) == 'ID3' ||
        (buf[0] == 0xff && (buf[1] & 0xe0) == 0xe0)) {
      return '.mp3';
    }
    return '';
  }

  static SodaDecryptResult decryptBytes(Uint8List encryptedBuffer, String? spadeA) {
    if (spadeA == null || spadeA.isEmpty) {
      final ext = detectPlaintextContainer(encryptedBuffer);
      if (ext.isEmpty) {
        throw StateError('汽水音乐音频流缺少解密密钥且不是明文音频容器');
      }
      return SodaDecryptResult(bytes: encryptedBuffer, extension: ext);
    }

    final isHex = RegExp(r'^[0-9a-fA-F]+$').hasMatch(spadeA.trim());
    final keyHex = isHex ? spadeA.trim() : decryptSpadeA(spadeA);
    if (keyHex.isEmpty) {
      throw StateError('无法从 spade_a 解析汽水音乐解密密钥');
    }
    final key = _hexToBytes(keyHex);

    final moov = _findBox(encryptedBuffer, 'moov');
    if (moov.isEmpty) throw StateError("MP4 解密失败: 找不到 'moov'");
    final mdat = _findBox(encryptedBuffer, 'mdat');
    if (mdat.isEmpty) throw StateError("MP4 解密失败: 找不到 'mdat'");

    // Find the audio trak that contains 'senc' (or fall back to the first trak).
    _Mp4Box trak = _Mp4Box('trak', 0, 0, Uint8List(0));
    _Mp4Box stbl = _Mp4Box('stbl', 0, 0, Uint8List(0));
    _Mp4Box stsd = _Mp4Box('stsd', 0, 0, Uint8List(0));
    _Mp4Box stsz = _Mp4Box('stsz', 0, 0, Uint8List(0));
    _Mp4Box senc = _findBox(encryptedBuffer, 'senc', moov.offset + 8, moov.offset + moov.size);

    var trakPos = moov.offset + 8;
    final moovEnd = moov.offset + moov.size;
    while (trakPos + 8 <= moovEnd) {
      final candidate = _findBox(encryptedBuffer, 'trak', trakPos, moovEnd);
      if (candidate.isEmpty) break;
      final mdia = _findBox(encryptedBuffer, 'mdia', candidate.offset + 8, candidate.offset + candidate.size);
      final minf = _findBox(encryptedBuffer, 'minf', mdia.offset + 8, mdia.offset + mdia.size);
      final candStbl = _findBox(encryptedBuffer, 'stbl', minf.offset + 8, minf.offset + minf.size);
      final candSenc = _findBox(encryptedBuffer, 'senc', candStbl.offset + 8, candStbl.offset + candStbl.size);
      if (trak.isEmpty || !candSenc.isEmpty) {
        trak = candidate;
        stbl = candStbl;
        stsd = _findBox(encryptedBuffer, 'stsd', stbl.offset + 8, stbl.offset + stbl.size);
        stsz = _findBox(encryptedBuffer, 'stsz', stbl.offset + 8, stbl.offset + stbl.size);
        if (!candSenc.isEmpty) {
          senc = candSenc;
          break;
        }
      }
      trakPos = candidate.offset + candidate.size;
    }

    if (senc.isEmpty) throw StateError("MP4 解密失败: 找不到 'senc'");

    final flacMeta = _scanForFlacMetadata(stsd.data);
    final isFlac = flacMeta.isNotEmpty;
    final sampleSizes = _parseStsz(stsz.data);
    final ivs = _parseSenc(senc.data);
    if (sampleSizes.length != ivs.length) {
      throw StateError('MP4 解密失败: sample 数量与 IV 数量不匹配');
    }

    final sampleOffsets = _computeSampleOffsets(stbl, sampleSizes, mdat.offset + 8);
    final decryptedSamples = <Uint8List>[];
    for (var i = 0; i < sampleSizes.length; i++) {
      final size = sampleSizes[i];
      final off = sampleOffsets[i];
      final encryptedSample =
          Uint8List.sublistView(encryptedBuffer, off, off + size);
      decryptedSamples.add(_aes128CtrDecrypt(key, ivs[i], encryptedSample));
    }

    if (isFlac) {
      final builder = BytesBuilder(copy: false);
      builder.add(ascii.encode('fLaC'));
      if (flacMeta.length > 4) {
        builder.add(Uint8List.sublistView(flacMeta, 4));
      } else {
        builder.add(flacMeta);
      }
      for (final s in decryptedSamples) {
        builder.add(s);
      }
      return SodaDecryptResult(bytes: builder.takeBytes(), extension: '.flac');
    } else {
      final out = Uint8List.fromList(encryptedBuffer);
      for (var i = 0; i < decryptedSamples.length; i++) {
        final s = decryptedSamples[i];
        final off = sampleOffsets[i];
        out.setRange(off, off + s.length, s);
      }
      // Replace 'enca' with 'mp4a' inside stsd
      for (var i = stsd.offset; i + 4 <= stsd.offset + stsd.size; i++) {
        if (out[i] == 0x65 &&
            out[i + 1] == 0x6e &&
            out[i + 2] == 0x63 &&
            out[i + 3] == 0x61) {
          out[i] = 0x6d;
          out[i + 1] = 0x70;
          out[i + 2] = 0x34;
          out[i + 3] = 0x61;
          break;
        }
      }
      return SodaDecryptResult(bytes: out, extension: '.m4a');
    }
  }

  static Future<String> decryptFileInPlace(
    String rawPath,
    String? spadeA,
  ) async {
    final file = File(rawPath);
    final rawBytes = await file.readAsBytes();
    final result = decryptBytes(rawBytes, spadeA);

    final dotIdx = rawPath.lastIndexOf('.');
    final stem = dotIdx > 0 ? rawPath.substring(0, dotIdx) : rawPath;
    final finalPath = '$stem${result.extension}';

    final tempOut = File('$finalPath.dec.tmp');
    await tempOut.writeAsBytes(result.bytes, flush: true);
    if (finalPath != rawPath && await file.exists()) {
      await file.delete();
    }
    await tempOut.rename(finalPath);
    return finalPath;
  }
}
