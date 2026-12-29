import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/app/app_state.dart';
import 'package:music_sync/app/theme.dart';
import 'package:music_sync/core/models/audio_quality.dart';
import 'package:music_sync/core/models/playlist.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/platform/music_platform.dart' as music;
import 'package:music_sync/core/platform/platform_registry.dart';
import 'package:music_sync/core/services/config_store.dart';
import 'package:music_sync/core/services/update_service.dart';
import 'package:music_sync/platforms/kuwo/kuwo_platform.dart';
import 'package:music_sync/ui/home_shell.dart';
import 'package:music_sync/ui/screens/discover_screen.dart';
import 'package:music_sync/ui/screens/player_page.dart';
import 'package:music_sync/ui/screens/playlist_detail_page.dart';
import 'package:music_sync/ui/widgets/md3_polygon_refresh.dart';
import 'package:music_sync/ui/widgets/track_tile.dart';

const _track = Track(
  platformId: 'kuwo',
  songId: '1',
  title: '手势测试曲目',
  artists: ['测试歌手'],
  durationMs: 180000,
);

final _tracks = [
  _track,
  for (var i = 2; i <= 24; i++)
    Track(
      platformId: 'kuwo',
      songId: '$i',
      title: '曲目 $i',
      artists: const [],
      durationMs: 180000,
    ),
];

const _playlist = PlaylistSummary(
  platformId: 'kuwo',
  playlistId: '123',
  title: '手势测试歌单',
);

class _TestPlatform extends KuwoPlatform {
  Future<music.PlaylistPage>? waitingForRefresh;

  @override
  Future<music.PlaylistPage> getPlaylistPage(
    String playlistId, {
    int page = 1,
    int pageSize = 50,
    String? cursor,
  }) async =>
      waitingForRefresh ??
      music.PlaylistPage(summary: _playlist, tracks: _tracks, hasMore: false);

  @override
  Future<music.ResolvedMediaStream> resolveTrackStream(
    Track track,
    AudioQuality requestedQuality,
  ) async => throw music.PlatformException('测试音源不可用');
}

class _TestAppState extends AppState {
  _TestAppState(Directory directory)
    : super(
        configStore: ConfigStore(baseDirectory: directory),
        registry: PlatformRegistry([_TestPlatform()]),
      );

  @override
  Future<ReleaseInfo?> checkForUpdates() async => null;
}

class _PlaylistPlatform extends KuwoPlatform {
  _PlaylistPlatform(this.id, this.playlists);

  @override
  final String id;
  Future<List<PlaylistSummary>> playlists;

  @override
  String get shortName => id;

  @override
  bool get isLoggedIn => true;

  @override
  Future<List<PlaylistSummary>> getUserPlaylists() => playlists;
}

Future<void> _backGesture(WidgetTester tester, MethodCall call) async {
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    'flutter/backgesture',
    const StandardMethodCodec().encodeMethodCall(call),
    (_) {},
  );
  await tester.pump();
}

Future<void> _dragBack(WidgetTester tester, {int edge = 0}) async {
  final start = edge == 0 ? 5.0 : 370.0;
  await _backGesture(
    tester,
    MethodCall('startBackGesture', {
      'touchOffset': [start, 300.0],
      'progress': 0.0,
      'swipeEdge': edge,
    }),
  );
  await _moveBack(tester, .4, edge: edge);
}

Future<void> _moveBack(
  WidgetTester tester,
  double progress, {
  int edge = 0,
}) async {
  await _backGesture(
    tester,
    MethodCall('updateBackGestureProgress', {
      'touchOffset': [
        edge == 0 ? 5 + 265 * progress : 370 - 265 * progress,
        300.0,
      ],
      'progress': progress,
      'swipeEdge': edge,
    }),
  );
}

void main() {
  testWidgets('switching platform keeps the outgoing playlist list valid', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(375, 520);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final first = _PlaylistPlatform(
      '平台甲',
      Future.value([
        for (var i = 0; i < 70; i++)
          PlaylistSummary(platformId: '平台甲', playlistId: '$i', title: '甲歌单 $i'),
      ]),
    );
    final secondResponse = Completer<List<PlaylistSummary>>();
    final second = _PlaylistPlatform('平台乙', secondResponse.future);
    final state = AppState(registry: PlatformRegistry([first, second]));
    addTearDown(state.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DiscoverScreen(appState: state, canPreviewBack: () => true),
        ),
      ),
    );
    await tester.tap(find.text('我的歌单'));
    await tester.pumpAndSettle();
    final list = tester.widget<ListView>(
      find.descendant(
        of: find.byType(Md3PolygonRefreshIndicator),
        matching: find.byType(ListView),
      ),
    );
    final outgoing = list.childrenDelegate as SliverChildBuilderDelegate;

    await tester.tap(find.text('平台乙'));
    final context = tester.element(find.byType(DiscoverScreen));
    expect(() => outgoing.builder(context, 25), returnsNormally);

    final thirdResponse = Completer<List<PlaylistSummary>>();
    first.playlists = thirdResponse.future;
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(find.text('平台甲'));
    thirdResponse.complete(const [
      PlaylistSummary(platformId: '平台甲', playlistId: 'latest', title: '甲新歌单'),
    ]);
    secondResponse.complete(const [
      PlaylistSummary(platformId: '平台乙', playlistId: 'old', title: '乙迟到歌单'),
    ]);
    await tester.pumpAndSettle();
    expect(find.text('甲新歌单'), findsOneWidget);
    expect(find.text('乙迟到歌单'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Android back previews and dismisses only the visible route', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(375, 812);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('xyz.luan/audioplayers.global'),
      (_) async => null,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('xyz.luan/audioplayers.global/events'),
      (_) async => null,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('xyz.luan/audioplayers'),
      (call) async {
        if (call.method == 'create') {
          final id = (call.arguments as Map)['playerId'];
          messenger.setMockMethodCallHandler(
            MethodChannel('xyz.luan/audioplayers/events/$id'),
            (_) async => null,
          );
        }
        return null;
      },
    );

    final temp = Directory.systemTemp.createTempSync('android_back_');
    addTearDown(() => temp.deleteSync(recursive: true));
    final state = _TestAppState(temp);
    addTearDown(state.dispose);
    await tester.runAsync(() async {
      await state.init();
      await state.addBookmarkPlaylist(_playlist);
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.build(Brightness.light),
        home: HomeShell(appState: state),
      ),
    );

    await tester.tap(find.text('链接解析'));
    await tester.pumpAndSettle();
    final headerHero = find.byWidgetPredicate(
      (widget) =>
          widget is Hero &&
          widget.tag == ('playlist-art', 'saved', _playlist.uniqueKey),
    );
    final shell = ModalRoute.of(tester.element(find.byType(HomeShell)))!;
    expect(shell.popDisposition, RoutePopDisposition.bubble);
    final savedCover = tester.getRect(headerHero);
    await tester.tap(find.text(_playlist.title));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(
      find.descendant(of: headerHero, matching: find.byType(ClipRRect)),
      findsNothing,
    );
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: headerHero, matching: find.byType(ClipRRect)),
      findsOneWidget,
    );

    expect(shell.popDisposition, RoutePopDisposition.doNotPop);
    final playlist = find.byType(PlaylistDetailPage);
    final playlistTrack = find.descendant(
      of: playlist,
      matching: find.text(_track.title),
    );
    final playlistRoute = ModalRoute.of(tester.element(playlist))!;

    final rowPosition = tester.getTopLeft(playlistTrack);
    final source = state.activePlatform as _TestPlatform;
    final refreshResponse = Completer<music.PlaylistPage>();
    source.waitingForRefresh = refreshResponse.future;
    final refresh = tester
        .widget<Md3PolygonRefreshIndicator>(
          find.descendant(
            of: playlist,
            matching: find.byType(Md3PolygonRefreshIndicator),
          ),
        )
        .onRefresh();
    await tester.pump();
    expect(tester.getTopLeft(playlistTrack), rowPosition);
    refreshResponse.complete(
      music.PlaylistPage(summary: _playlist, tracks: _tracks, hasMore: false),
    );
    await refresh;
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(playlistTrack), rowPosition);

    final rowCover = tester.getRect(
      find.descendant(
        of: find.widgetWithText(TrackTile, _track.title),
        matching: find.byType(Hero),
      ),
    );
    await tester.tap(playlistTrack);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    final player = find.byType(PlayerPage);
    final playerHero = find.descendant(of: player, matching: find.byType(Hero));
    expect(playerHero, findsOneWidget);
    expect(
      find.descendant(of: playerHero, matching: find.byType(ClipRRect)),
      findsNothing,
    );
    await tester.pumpAndSettle();

    final playerRoute = ModalRoute.of(tester.element(player))!;
    final fullCover = tester.getRect(playerHero);
    Finder shuttle(Finder hero) =>
        find.byKey(ValueKey(('cover-flight', tester.widget<Hero>(hero).tag)));
    final flight = shuttle(playerHero);
    void expectCover(Finder finder, Rect expected) {
      final rect = tester.getRect(finder);
      expect(rect.width, closeTo(rect.height, .1));
      expect(rect.width, closeTo(expected.width, .5));
      expect((rect.center - expected.center).distance, lessThan(1));
    }

    // The first usable progress sample may arrive after a zero/unknown origin.
    await _backGesture(
      tester,
      const MethodCall('startBackGesture', {
        'touchOffset': null,
        'progress': .16,
        'swipeEdge': 0,
      }),
    );
    expect(playerRoute.animation!.value, closeTo(.84, .01));
    await _moveBack(tester, .31);
    expectCover(flight, Rect.lerp(fullCover, rowCover, .31)!);
    await _backGesture(tester, const MethodCall('cancelBackGesture'));
    await tester.pumpAndSettle();
    expect(playerRoute.animation!.value, 1);

    await _dragBack(tester);
    expect(playerRoute.animation!.value, closeTo(0.6, 0.01));
    expect(playlistRoute.animation!.value, 1);
    expectCover(flight, Rect.lerp(fullCover, rowCover, .4)!);
    await _moveBack(tester, .76);
    expectCover(flight, Rect.lerp(fullCover, rowCover, .76)!);
    await _moveBack(tester, .32);
    final reversed = Rect.lerp(fullCover, rowCover, .32)!;
    expectCover(flight, reversed);
    await _backGesture(tester, const MethodCall('cancelBackGesture'));
    expectCover(flight, reversed);
    await tester.pump(const Duration(milliseconds: 60));
    expect(
      tester.getSize(flight).width,
      inExclusiveRange(reversed.width, fullCover.width),
    );
    await tester.pumpAndSettle();
    expect(player, findsOneWidget);
    expect(playerRoute.animation!.value, 1);

    await _dragBack(tester, edge: 1);
    await _backGesture(tester, const MethodCall('commitBackGesture'));
    expectCover(flight, Rect.lerp(fullCover, rowCover, .4)!);
    await tester.pump(const Duration(milliseconds: 60));
    expect(
      tester.getSize(flight).width,
      inExclusiveRange(
        rowCover.width,
        Rect.lerp(fullCover, rowCover, .4)!.width,
      ),
    );
    await tester.pumpAndSettle();
    expect(player, findsNothing);
    expect(playlist, findsOneWidget);

    final miniCover = tester.getRect(
      find.byWidgetPredicate(
        (widget) =>
            widget is Hero && widget.tag == 'player-art-${_track.uniqueKey}',
      ),
    );
    await tester.tap(find.text(_track.title).last);
    await tester.pumpAndSettle();
    final miniPlayerRoute = ModalRoute.of(tester.element(player))!;
    final miniFlight = shuttle(playerHero);
    await _dragBack(tester);
    expectCover(miniFlight, Rect.lerp(fullCover, miniCover, .4)!);
    expect(miniPlayerRoute.animation!.value, closeTo(0.6, 0.01));
    expect(playlistRoute.animation!.value, 1);
    await _moveBack(tester, 1);
    expectCover(miniFlight, miniCover);
    expect(miniPlayerRoute.isCurrent, isTrue);
    await _backGesture(tester, const MethodCall('commitBackGesture'));
    await tester.pumpAndSettle();
    expect(player, findsNothing);
    expect(playlist, findsOneWidget);

    final nextTrack = _tracks[1];
    final nextRowHero = find.descendant(
      of: find.widgetWithText(TrackTile, nextTrack.title),
      matching: find.byType(Hero),
    );
    final nextTag = tester.widget<Hero>(nextRowHero).tag;
    await tester.tap(playlistTrack);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('下一首'));
    await tester.pumpAndSettle();
    expect(tester.widget<Hero>(playerHero).tag, nextTag);
    await tester.tap(find.byTooltip('收起播放器'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(
      find.descendant(of: nextRowHero, matching: find.byType(ClipRRect)),
      findsNothing,
    );
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: nextRowHero, matching: find.byType(ClipRRect)),
      findsOneWidget,
    );

    await tester.tap(playlistTrack);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('播放列表').first);
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(of: player, matching: find.text(nextTrack.title)),
    );
    await tester.pumpAndSettle();
    expect(tester.widget<Hero>(playerHero).tag, nextTag);
    await tester.tap(find.byTooltip('收起播放器'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(
      find.descendant(of: nextRowHero, matching: find.byType(ClipRRect)),
      findsNothing,
    );
    await tester.pumpAndSettle();
    expect(playlist, findsOneWidget);

    await tester.tap(playlistTrack);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('上一首'));
    await tester.pumpAndSettle();
    final miniTag = 'player-art-${_tracks.last.uniqueKey}';
    expect(tester.widget<Hero>(playerHero).tag, miniTag);
    await tester.tap(find.byTooltip('收起播放器'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    final miniHero = find.byWidgetPredicate(
      (widget) => widget is Hero && widget.tag == miniTag,
    );
    expect(
      find.descendant(of: miniHero, matching: find.byType(ClipRRect)),
      findsNothing,
    );
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: miniHero, matching: find.byType(ClipRRect)),
      findsOneWidget,
    );
    expect(tester.getTopLeft(playlistTrack), rowPosition);

    await tester.longPress(playlistTrack);
    await tester.pumpAndSettle();
    expect(find.byTooltip('取消多选'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byTooltip('取消多选'), findsNothing);
    expect(playlist, findsOneWidget);

    final headerCover = tester.getRect(headerHero);
    final headerFlight = shuttle(headerHero);
    await _dragBack(tester);
    expect(playlistRoute.animation!.value, closeTo(0.6, 0.01));
    expectCover(headerFlight, Rect.lerp(headerCover, savedCover, .4)!);
    await _backGesture(tester, const MethodCall('commitBackGesture'));
    await tester.pumpAndSettle();
    expect(playlist, findsNothing);
    expect(shell.popDisposition, RoutePopDisposition.bubble);
    expect(find.text('解析歌单'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
