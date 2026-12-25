import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/app/app_state.dart';
import 'package:music_sync/app/cli_server.dart';
import 'package:music_sync/core/services/config_store.dart';

void main() {
  test(
    'CLI diagnostics reads the current session over a private Linux socket',
    () async {
      final dir = await Directory.systemTemp.createTemp('ms_cli_');
      final state = AppState(configStore: ConfigStore(baseDirectory: dir));
      final server = await MusicSyncCliServer.start(
        state,
        runtimeDirectory: dir,
      );
      try {
        expect(server, isNotNull);
        await state.init();
        state.logDevice('test.event', {
          'cookie': 'private',
          'folder': 'hidden',
          'elapsedMs': 24,
        });
        final result = await Process.run(
          'python3',
          ['bin/music-sync', 'diagnostics'],
          environment: {'XDG_RUNTIME_DIR': dir.path},
        ).timeout(const Duration(seconds: 10));
        expect(result.exitCode, 0, reason: result.stderr.toString());
        final output = jsonDecode(result.stdout as String);
        expect(output['events'].last['elapsedMs'], 24);
        expect(output['player']['loaded'], false);
        expect(result.stdout, isNot(contains('private')));
        expect(result.stdout, isNot(contains('hidden')));
        expect(result.stdout, isNot(contains(dir.path)));
      } finally {
        await server?.close();
        state.dispose();
        await dir.delete(recursive: true);
      }
    },
    skip: !Platform.isLinux,
  );
}
