import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/models/app_settings.dart';
import 'package:music_sync/core/services/config_store.dart';

void main() {
  test('automatic audio replacement is off until explicitly enabled', () {
    final oldSettings = AppSettings.fromJson({});
    expect(oldSettings.autoReplaceAudioSource, isFalse);
    final enabled = oldSettings.copyWith(autoReplaceAudioSource: true);
    expect(
      AppSettings.fromJson(enabled.toJson()).autoReplaceAudioSource,
      isTrue,
    );
  });
  test('custom audio fallback order and an empty selection survive save and restore', () {
    final defaults = AppSettings.fromJson({});
    expect(defaults.audioFallbackSourceIds, isNull);
    final custom = defaults.copyWith(
      audioFallbackSourceIds: ['kuwo', 'netease'],
    );
    expect(AppSettings.fromJson(custom.toJson()).audioFallbackSourceIds, [
      'kuwo',
      'netease',
    ]);
    final disabled = custom.copyWith(audioFallbackSourceIds: []);
    expect(
      AppSettings.fromJson(disabled.toJson()).audioFallbackSourceIds,
      isEmpty,
    );
    expect(
      custom.copyWith(resetAudioFallbackSources: true).audioFallbackSourceIds,
      isNull,
    );
  });
  test(
    'concurrent download task saves serialize without missing temp files',
    () async {
      final temp = await Directory.systemTemp.createTemp('music-sync-config-');
      addTearDown(() => temp.delete(recursive: true));
      final store = ConfigStore(baseDirectory: temp);

      await Future.wait(
        List.generate(24, (_) => store.saveDownloadTasks(const [])),
      );

      final file = File('${temp.path}/download_tasks.json');
      expect(await file.exists(), isTrue);
      expect(jsonDecode(await file.readAsString()), isEmpty);
    },
  );
}
