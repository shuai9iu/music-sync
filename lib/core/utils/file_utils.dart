import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

final RegExp _invalidFilenameChars = RegExp(r'[\\/:*?"<>|\x00-\x1f]');
final RegExp _multiSpace = RegExp(r'\s+');

String safeFileName(String value, {int maxLength = 150, String fallback = '未命名'}) {
  final cleaned = value
      .replaceAll(_invalidFilenameChars, '_')
      .trim()
      .replaceAll(RegExp(r'\.+$'), '')
      .replaceAll(_multiSpace, ' ');
  if (cleaned.isEmpty) return fallback;
  if (cleaned.length <= maxLength) return cleaned;
  return cleaned.substring(0, maxLength).trimRight();
}

Future<String> computeFileSha256(File file) async {
  final digest = await sha256.bind(file.openRead()).first;
  return digest.toString();
}

String computeBytesMd5Hex(List<int> bytes) {
  return md5.convert(bytes).toString();
}

String computeStringMd5Hex(String text) {
  return md5.convert(utf8.encode(text)).toString();
}

String formatBytes(int bytes) {
  if (bytes < 0) return '0 B';
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var value = bytes.toDouble();
  var unitIndex = 0;
  while (value >= 1024 && unitIndex < units.length - 1) {
    value /= 1024;
    unitIndex++;
  }
  if (unitIndex == 0) return '$bytes B';
  return '${value.toStringAsFixed(unitIndex >= 2 ? 2 : 1)} ${units[unitIndex]}';
}

String formatDuration(int durationMs) {
  if (durationMs <= 0) return '--:--';
  final totalSeconds = durationMs ~/ 1000;
  final minutes = totalSeconds ~/ 60;
  final seconds = totalSeconds % 60;
  return '${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
}
