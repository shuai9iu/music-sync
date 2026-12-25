import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/services/config_store.dart';

void main() {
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
