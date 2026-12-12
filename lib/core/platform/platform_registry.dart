import 'music_platform.dart';

class PlatformRegistry {
  PlatformRegistry(List<MusicPlatformAdapter> adapters)
      : _adapters = List.unmodifiable(adapters),
        _byId = {for (final a in adapters) a.id: a};

  final List<MusicPlatformAdapter> _adapters;
  final Map<String, MusicPlatformAdapter> _byId;

  List<MusicPlatformAdapter> get all => _adapters;

  MusicPlatformAdapter? byId(String id) => _byId[id];
}
