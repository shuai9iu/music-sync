import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';

import 'app/app_state.dart';
import 'app/theme.dart';
import 'ui/home_shell.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const MusicSyncApp());
}

class MusicSyncApp extends StatefulWidget {
  const MusicSyncApp({super.key, this.appState});

  final AppState? appState;

  @override
  State<MusicSyncApp> createState() => _MusicSyncAppState();
}

class _MusicSyncAppState extends State<MusicSyncApp> {
  late final AppState _appState;

  @override
  void initState() {
    super.initState();
    _appState = widget.appState ?? AppState();
    _appState.init();
  }

  @override
  void dispose() {
    if (widget.appState == null) {
      _appState.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _appState,
      builder: (context, _) {
        final seed = _appState.activePlatform.accentColor;
        return MaterialApp(
          title: 'Music Sync',
          debugShowCheckedModeBanner: false,
          scrollBehavior: const MaterialScrollBehavior().copyWith(
            dragDevices: {
              PointerDeviceKind.touch,
              PointerDeviceKind.mouse,
              PointerDeviceKind.trackpad,
            },
          ),
          themeMode: _appState.settings.themeMode,
          theme: AppTheme.build(Brightness.light, seedColor: seed),
          darkTheme: AppTheme.build(Brightness.dark, seedColor: seed),
          home: _appState.initialized
              ? HomeShell(appState: _appState)
              : const Scaffold(
                  body: Center(child: CircularProgressIndicator()),
                ),
        );
      },
    );
  }
}
