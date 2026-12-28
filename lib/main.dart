import 'dart:async';
import 'dart:ui' show PointerDeviceKind;

import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app/app_state.dart';
import 'app/cli_server.dart';
import 'app/theme.dart';
import 'app/ui_style.dart';
import 'ui/home_shell.dart';
import 'ui/widgets/adaptive_controls.dart';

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
  late final AppLifecycleListener _lifecycle;
  ColorScheme? _light;
  ColorScheme? _dark;

  Future<void> _refreshPalette() async {
    try {
      final palette = await DynamicColorPlugin.getCorePalette();
      if (!mounted) return;
      setState(() {
        _light = palette?.toColorScheme();
        _dark = palette?.toColorScheme(brightness: Brightness.dark);
      });
    } on MissingPluginException {
      // No system palette on this platform.
    } on PlatformException catch (error) {
      debugPrint('Dynamic colors: ${error.code}');
    }
  }

  @override
  void initState() {
    super.initState();
    _appState = widget.appState ?? AppState();
    _lifecycle = AppLifecycleListener(onResume: _refreshPalette);
    unawaited(_refreshPalette());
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
    _lifecycle.dispose();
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
        final settings = _appState.settings;
        final platformColor = _appState.activePlatform.accentColor;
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
          builder: (context, child) => AppUi(
            style: settings.uiStyle,
            theme: Theme.of(context),
            child: child!,
          ),
          themeMode: settings.themeMode,
          theme: AppTheme.build(
            Brightness.light,
            settings: settings,
            platformColor: platformColor,
            wallpaper: _light,
          ),
          darkTheme: AppTheme.build(
            Brightness.dark,
            settings: settings,
            platformColor: platformColor,
            wallpaper: _dark,
          ),
          home: _appState.initialized
              ? HomeShell(appState: _appState)
              : const Scaffold(body: Center(child: UiLoadingIndicator())),
        );
      },
    );
  }
}
