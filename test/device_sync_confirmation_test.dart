import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/models/audio_quality.dart';
import 'package:music_sync/core/models/sync_target.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/services/device_manifest.dart';
import 'package:music_sync/core/services/device_sync_service.dart';
import 'package:music_sync/ui/widgets/device_sync_confirmation.dart';
import 'package:music_sync/ui/widgets/device_sync_failure_dialog.dart';

const _target = SyncTarget(
  id: 'device-folder',
  name: '品味',
  targetPath: '/media/music',
  format: DeviceTranscodeFormat.mp3_192,
);
const _track = Track(
  platformId: 'netease',
  songId: '1',
  title: '歌曲',
  artists: ['歌手'],
);
const _rows = <Map<String, dynamic>>[
  {
    'platformId': 'netease',
    'playlistId': '1',
    'track_ids': ['netease:1'],
  },
];

Future<void> _show(
  WidgetTester tester,
  SyncPlan plan,
  DeviceManifest document, {
  bool playlistRecordsUpdated = false,
}) => tester.pumpWidget(
  MaterialApp(
    home: Scaffold(
      body: DeviceSyncConfirmation(
        plan: plan,
        document: document,
        playlistRecordsUpdated: playlistRecordsUpdated,
      ),
    ),
  ),
);

void main() {
  testWidgets('incomplete sync reports unread playlists and successful replacements', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(340, 620));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DeviceSyncFailureDialog(
            folderName: '品味',
            failedPlaylists: const ['收藏 · 分页未读全'],
            allowRetry: true,
            platformName: (_) => '酷我音乐',
            result: const SyncProgress(
              stage: '同步未完成',
              completed: 1,
              total: 1,
              copiedCount: 1,
              incompletePlaylistCount: 1,
              audioReplacements: [(track: _track, platformId: 'kuwo', version: '歌曲 · 翻唱歌手')],
            ),
          ),
        ),
      ),
    );

    expect(find.text('1 个在线歌单未读全'), findsOneWidget);
    expect(find.text('重新检查'), findsOneWidget);
    expect(find.text('已换音源 1 首'), findsOneWidget);
    await tester.tap(find.text('已换音源 1 首'));
    await tester.pumpAndSettle();
    expect(find.text('已换音源 · 酷我音乐'), findsOneWidget);
    expect(find.text('实际版本 · 歌曲 · 翻唱歌手'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('groups repeated failures in a compact narrow-screen dialog', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(340, 620));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const reason = '设备目录指向其他位置，请重新选择随身听';
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(
          body: DeviceSyncFailureDialog(
            result: SyncProgress(
              stage: '同步未完成',
              completed: 40,
              total: 40,
              failedCount: 40,
              failedTracks: List.filled(40, (
                track: _track,
                reason: 'Bad state: $reason',
              )),
            ),
          ),
        ),
      ),
    );

    expect(find.text('40 首处理失败'), findsOneWidget);
    expect(find.text(reason), findsOneWidget);
    expect(find.text(_track.title), findsNothing);
    expect(tester.getSize(find.byType(ExpansionTile)).height, lessThan(310));
    await tester.tap(find.text('查看 40 首歌曲'));
    await tester.pumpAndSettle();
    expect(find.text(_track.title), findsWidgets);
    expect(find.text('关闭').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'failure details are folded and one song can be selected for retry',
    (tester) async {
      Set<String>? selected;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                selected = await showDialog<Set<String>>(
                  context: context,
                  builder: (_) => const DeviceSyncFailureDialog(
                    allowRetry: true,
                    result: SyncProgress(
                      stage: '同步未完成',
                      completed: 1,
                      total: 1,
                      failedCount: 1,
                      failedTracks: [
                        (
                          track: _track,
                          reason: 'SocketException: test.invalid',
                        ),
                      ],
                    ),
                  ),
                );
              },
              child: const Text('显示'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('显示'));
      await tester.pumpAndSettle();
      expect(find.text('SocketException: test.invalid'), findsNothing);
      expect(find.text('网络连接超时，请检查网络后重试'), findsOneWidget);
      await tester.tap(find.text('查看 1 首歌曲'));
      await tester.pumpAndSettle();
      expect(find.text('SocketException: test.invalid'), findsOneWidget);
      await tester.tap(find.byTooltip('重试这首歌'));
      await tester.pumpAndSettle();
      expect(selected, {_track.uniqueKey});
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('shows sync counts, output format and start action', (
    tester,
  ) async {
    final tracks = List<Track>.filled(86, _track);
    await _show(
      tester,
      SyncPlan(
        target: _target,
        uniqueTracks: tracks,
        needTransferTracks: tracks,
        alreadySyncedCount: 0,
        orphanedTracks: const [],
      ),
      const DeviceManifest({}, null),
    );

    expect(find.text('同步到 品味'), findsOneWidget);
    expect(find.text('歌单歌曲'), findsOneWidget);
    expect(find.text('设备上已有'), findsOneWidget);
    expect(find.text('要传到设备'), findsOneWidget);
    expect(find.text('省空间直写'), findsNothing);
    expect(find.textContaining('歌曲格式：MP3'), findsOneWidget);
    expect(find.text('开始同步'), findsOneWidget);
  });

  testWidgets('partial results and clearing approval are explained', (
    tester,
  ) async {
    await _show(
      tester,
      const SyncPlan(
        target: _target,
        uniqueTracks: [_track],
        needTransferTracks: [],
        alreadySyncedCount: 1,
        orphanedTracks: [],
        failedPlaylists: ['另一个歌单 · 需要登录'],
        renamedTracks: {'netease:1': '新名字.mp3'},
        manifestWasCorrupted: true,
        manifestRecoveredCount: 2,
      ),
      const DeviceManifest({'version': 2}, 'old'),
    );
    expect(find.text('保留本地缓存'), findsNothing);
    expect(find.textContaining('已识别 1 首改名歌曲'), findsOneWidget);
    expect(find.textContaining('已找回 2 条曲目记录'), findsOneWidget);
    expect(find.textContaining('本次保留设备里的旧歌'), findsOneWidget);
    expect(find.textContaining('另一个歌单'), findsOneWidget);

    await _show(
      tester,
      const SyncPlan(
        target: _target,
        uniqueTracks: [_track],
        needTransferTracks: [],
        alreadySyncedCount: 1,
        orphanedTracks: [(key: 'netease:2', filename: '旧歌.mp3')],
        playlistRecords: _rows,
        requiresDeletionConfirmation: true,
      ),
      const DeviceManifest({
        'version': 3,
        'playlists': _rows,
        'ownership_verified': true,
      }, 'known'),
    );
    expect(find.textContaining('是否清理还需单独确认'), findsOneWidget);
  });

  testWidgets(
    'Free message requires an unchanged and complete device playlist',
    (tester) async {
      const plan = SyncPlan(
        target: _target,
        uniqueTracks: [_track],
        needTransferTracks: [],
        alreadySyncedCount: 1,
        orphanedTracks: [],
        playlistRecords: _rows,
      );
      await _show(
        tester,
        plan,
        const DeviceManifest({
          'version': 3,
          'playlists': _rows,
          'ownership_verified': true,
        }, 'known'),
      );
      expect(find.textContaining('MP3 是 Free 的'), findsOneWidget);
      expect(find.text('太棒了'), findsOneWidget);
      expect(find.text('开始同步'), findsNothing);

      await _show(
        tester,
        plan,
        const DeviceManifest({
          'version': 3,
          'playlists': [],
          'ownership_verified': true,
        }, 'different'),
      );
      expect(find.textContaining('只更新设备里的同步记录'), findsOneWidget);
      expect(find.text('开始同步'), findsOneWidget);
      await _show(
        tester,
        plan,
        const DeviceManifest({
          'version': 3,
          'playlists': [],
          'ownership_verified': false,
        }, 'previous'),
        playlistRecordsUpdated: true,
      );
      expect(find.text('🎉 恭喜！当前 MP3 是 Free 的!!'), findsOneWidget);
      expect(find.text('歌单顺序已更新。'), findsOneWidget);
      expect(find.text('开始同步'), findsNothing);
    },
  );
}
