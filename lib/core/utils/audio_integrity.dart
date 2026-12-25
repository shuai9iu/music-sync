import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

class AudioIntegrity {
  static const int minValidBytes = 4096;
  static const List<String> audioExtensions = [
    '.mp3',
    '.flac',
    '.m4a',
    '.mp4',
    '.aac',
    '.ogg',
    '.opus',
    '.wav',
  ];

  static String mimeTypeForExtension(String ext) {
    switch (ext.toLowerCase()) {
      case '.mp3':
        return 'audio/mpeg';
      case '.flac':
        return 'audio/flac';
      case '.m4a':
      case '.mp4':
        return 'audio/mp4';
      case '.aac':
        return 'audio/aac';
      case '.ogg':
      case '.opus':
        return 'audio/ogg';
      case '.wav':
        return 'audio/wav';
      default:
        return 'application/octet-stream';
    }
  }

  /// Validates that an audio file exists, is non-trivial in size, is not an
  /// HTML/JSON error page, and matches expected container magic bytes.
  static Future<bool> isValidAudioFile(
    File file, {
    int? expectedMinSize,
    String? audioExtension,
  }) async {
    try {
      if (!await file.exists()) return false;
      final len = await file.length();
      if (len < minValidBytes) return false;
      if (expectedMinSize != null &&
          expectedMinSize > minValidBytes &&
          len < (expectedMinSize * 0.95).floor()) {
        return false;
      }

      final raf = await file.open();
      final header = await raf.read(4096);
      await raf.close();
      if (header.length < 16) return false;

      // Reject HTML/JSON/XML error payloads masquerading as audio.
      final headText = utf8
          .decode(header.take(128).toList(), allowMalformed: true)
          .trimLeft()
          .toLowerCase();
      if (headText.startsWith('<!doctype') ||
          headText.startsWith('<html') ||
          headText.startsWith('<?xml') ||
          (headText.startsWith('{') && headText.contains('"'))) {
        return false;
      }

      final ext = (audioExtension ?? p.extension(file.path)).toLowerCase();
      if (_matchesAnyAudioMagic(header)) {
        return true;
      }
      switch (ext) {
        case '.flac':
        case '.ogg':
        case '.opus':
        case '.wav':
        case '.m4a':
        case '.mp4':
        case '.mp3':
        case '.aac':
          return false;
        default:
          return true;
      }
    } catch (_) {
      return false;
    }
  }

  static bool _matchesAnyAudioMagic(List<int> header) {
    if (header.length < 12) return false;
    // fLaC
    if (header[0] == 0x66 &&
        header[1] == 0x4C &&
        header[2] == 0x61 &&
        header[3] == 0x43) {
      return true;
    }
    // ID3 (MP3, or ID3-tagged FLAC/AAC)
    if (header[0] == 0x49 && header[1] == 0x44 && header[2] == 0x33) {
      return true;
    }
    // OggS
    if (header[0] == 0x4F &&
        header[1] == 0x67 &&
        header[2] == 0x67 &&
        header[3] == 0x53) {
      return true;
    }
    // RIFF....WAVE
    if (header[0] == 0x52 &&
        header[1] == 0x49 &&
        header[2] == 0x46 &&
        header[3] == 0x46 &&
        header[8] == 0x57 &&
        header[9] == 0x41 &&
        header[10] == 0x56 &&
        header[11] == 0x45) {
      return true;
    }
    // MP4 / M4A ftyp
    if (header[4] == 0x66 &&
        header[5] == 0x74 &&
        header[6] == 0x79 &&
        header[7] == 0x70) {
      return true;
    }
    // MPEG / ADTS AAC frame sync (within first 4096 bytes)
    for (var i = 0; i + 1 < header.length; i++) {
      if (header[i] == 0xFF && (header[i + 1] & 0xE0) == 0xE0) {
        return true;
      }
    }
    return false;
  }
}
