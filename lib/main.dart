import 'dart:async';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';

import 'app/app_state.dart';
import 'app/cli_server.dart';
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
  MusicSyncCliServer? _cliServer;

  @override
  void initState() {
    super.initState();
    _appState = widget.appState ?? AppState();
    unawaited(_initialize());
  }

  Future<void> _initialize() async {
    await _appState.init();
    if (!mounted || widget.appState != null) return;
    try {
      final server = await MusicSyncCliServer.start(_appState);
      if (mounted) {
        _cliServer = server;
      } else {
        await server?.close();
      }
    } catch (error) {
      debugPrint('Music Sync CLI: ${error.runtimeType}');
    }
  }

  @override
  void dispose() {
    unawaited(_cliServer?.close());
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
