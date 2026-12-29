import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_miuix/miuix.dart' as mx;
import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/app/theme.dart';
import 'package:music_sync/app/ui_style.dart';
import 'package:music_sync/core/models/app_settings.dart';
import 'package:music_sync/ui/widgets/md3_polygon_refresh.dart';

void main() {
  for (final empty in [true, false]) {
    testWidgets('Miuix pull, abort, release and settle (empty=$empty)', (
      tester,
    ) async {
      final gate = Completer<void>();
      var calls = 0;
      await tester.pumpWidget(
        WidgetsApp(
          color: const Color(0xffffffff),
          builder: (context, _) => AppUi(
            style: UiStyle.miuix,
            theme: AppTheme.build(
              Brightness.light,
              settings: const AppSettings(uiStyle: UiStyle.miuix),
            ),
            child: Md3PolygonRefreshIndicator(
              onRefresh: () async {
                calls++;
                await gate.future;
              },
              failed: () => empty,
              child: empty
                  ? refreshPlaceholder(const Center(child: Text('空')))
                  : ListView(
                      children: const [SizedBox(height: 50, child: Text('一'))],
                    ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(mx.MiuixPullToRefresh), findsOneWidget);
      expect(find.byType(StretchingOverscrollIndicator), findsNothing);
      await tester.dragFrom(const Offset(300, 120), const Offset(0, 34));
      await tester.pumpAndSettle();
      expect(calls, 0);
      final gesture = await tester.startGesture(const Offset(300, 120));
      await gesture.moveBy(const Offset(0, 40));
      await tester.pump();
      await gesture.moveBy(const Offset(0, 195));
      await tester.pump();
      expect(find.text('松开刷新'), findsOneWidget);
      expect(calls, 0);
      await gesture.up();
      for (var i = 0; i < 60 && calls == 0; i++) {
        await tester.pump(const Duration(milliseconds: 30));
      }
      await tester.pump();
      expect(calls, 1);
      expect(find.text('正在刷新…'), findsOneWidget);
      await tester.dragFrom(const Offset(300, 160), const Offset(0, 230));
      await tester.pump(const Duration(milliseconds: 100));
      expect(calls, 1);
      gate.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(find.text(empty ? '刷新失败' : '刷新完成'), findsOneWidget);
      await tester.pumpAndSettle();
      expect(find.text('正在刷新…'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }
}
