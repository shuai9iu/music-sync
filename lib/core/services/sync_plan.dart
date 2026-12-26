import 'package:flutter/foundation.dart' show listEquals;

import '../models/audio_quality.dart';
import '../models/playlist.dart';
import '../models/sync_target.dart';
import '../models/track.dart';
import 'device_manifest.dart';

class FolderManifestPreview {
  const FolderManifestPreview({
    this.targetId,
    this.name,
    required this.format,
    required this.playlists,
    required this.trackCount,
  });

  final String? targetId;
  final String? name;
  final DeviceTranscodeFormat format;
  final List<PlaylistSummary> playlists;
  final int trackCount;

  List<String> get playlistIds => playlists.map((p) => p.uniqueKey).toList();
  List<String> get playlistTitles => playlists.map((p) => p.title).toList();
}

class SyncPlan {
  const SyncPlan({
    required this.target,
    required this.uniqueTracks,
    required this.needTransferTracks,
    required this.alreadySyncedCount,
    required this.orphanedTracks,
    this.renamedTracks = const {},
    this.manifestWasCorrupted = false,
    this.manifestRecoveredCount = 0,
    this.failedPlaylists = const [],
    this.playlistRecords = const [],
    this.recoveredTracks = const {},
    this.missingMetadataTracks = const [],
    this.metadataFilenames = const {},
    this.metadataRecords = const {},
    this.lyricTracks = const [],
    this.orphanedLyrics = const [],
    this.revision,
    this.requiresDeletionConfirmation = false,
    this.isPartialSelection = false,
  });

  final SyncTarget target;
  final List<Track> uniqueTracks;
  final List<Track> needTransferTracks;
  final int alreadySyncedCount;
  final List<({String key, String filename})> orphanedTracks;
  final Map<String, String> renamedTracks;
  final bool manifestWasCorrupted;
  final int manifestRecoveredCount;

  final List<String> failedPlaylists;
  final List<Map<String, dynamic>> playlistRecords;
  final Map<String, Map<String, dynamic>> recoveredTracks;
  final List<Track> missingMetadataTracks;
  final Map<String, String> metadataFilenames;
  final Map<String, Map<String, dynamic>> metadataRecords;
  final List<Track> lyricTracks;
  final List<String> orphanedLyrics;
  final String? revision;
  final bool requiresDeletionConfirmation;
  final bool isPartialSelection;

  /// Retry only the selected songs while retaining complete playlist snapshots.
  /// Unselected records and files remain untouched and deletion is disabled.
  SyncPlan forTracks(Set<String> keys) {
    bool selected(Track track) => keys.contains(track.uniqueKey);
    Map<String, T> selectedRecords<T>(Map<String, T> records) => {
      for (final entry in records.entries)
        if (keys.contains(entry.key)) entry.key: entry.value,
    };
    final tracks = uniqueTracks.where(selected).toList();
    final transfer = needTransferTracks.where(selected).toList();
    return SyncPlan(
      target: target,
      uniqueTracks: tracks,
      needTransferTracks: transfer,
      alreadySyncedCount: tracks.length - transfer.length,
      orphanedTracks: const [],
      renamedTracks: selectedRecords(renamedTracks),
      manifestWasCorrupted: manifestWasCorrupted,
      manifestRecoveredCount: manifestRecoveredCount,
      failedPlaylists: failedPlaylists,
      playlistRecords: playlistRecords,
      recoveredTracks: selectedRecords(recoveredTracks),
      missingMetadataTracks: missingMetadataTracks.where(selected).toList(),
      metadataFilenames: selectedRecords(metadataFilenames),
      metadataRecords: selectedRecords(metadataRecords),
      lyricTracks: lyricTracks.where(selected).toList(),
      revision: revision,
      isPartialSelection: true,
    );
  }

  bool get hasAllAudio =>
      !isPartialSelection &&
      uniqueTracks.isNotEmpty &&
      alreadySyncedCount == uniqueTracks.length &&
      needTransferTracks.isEmpty &&
      renamedTracks.isEmpty &&
      recoveredTracks.isEmpty &&
      failedPlaylists.isEmpty &&
      !manifestWasCorrupted;

  bool canFinishAtCheck(DeviceManifest document) =>
      hasAllAudio &&
      orphanedTracks.isEmpty &&
      missingMetadataTracks.isEmpty &&
      lyricTracks.isEmpty &&
      orphanedLyrics.isEmpty &&
      !document.recovered &&
      !document.readOnly &&
      document.schema == DeviceManifest.version;

  bool hasCurrentPlaylistOrder(DeviceManifest document) {
    final stored = document.data['playlists'];
    if (stored is! List || stored.length != playlistRecords.length)
      return false;
    for (var i = 0; i < stored.length; i++) {
      final before = stored[i];
      final after = playlistRecords[i];
      if (before is! Map ||
          before['platformId'] != after['platformId'] ||
          before['playlistId']?.toString() != after['playlistId']?.toString() ||
          before['track_ids'] is! List ||
          after['track_ids'] is! List ||
          !listEquals(
            before['track_ids'] as List,
            after['track_ids'] as List,
          )) {
        return false;
      }
    }
    return true;
  }

  int get needTransferCount => needTransferTracks.length;
}
