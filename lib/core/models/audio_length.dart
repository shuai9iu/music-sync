import 'track.dart';

enum AudioLength { unknown, full, preview, shortened }

/// The catalogue duration describes the song. Player and file durations
/// describe the actual audio returned by the source.
AudioLength classifyAudio(
  Track track,
  int actualMs, {
  bool providerTrial = false,
  int? expectedDurationMs,
}) {
  if (providerTrial) return AudioLength.preview;
  final expected = expectedDurationMs ?? track.durationMs;
  if (actualMs <= 0 || expected <= 0) {
    return track.isTrialOnly ? AudioLength.preview : AudioLength.unknown;
  }
  final tolerance = durationTolerance(expected);
  if (actualMs + tolerance < expected) {
    return track.isTrialOnly ||
            (track.platformId == 'soda' && actualMs <= 65000)
        ? AudioLength.preview
        : AudioLength.shortened;
  }
  return actualMs - tolerance > expected
      ? AudioLength.shortened
      : AudioLength.full;
}

int durationTolerance(int durationMs) => durationMs < 60000 ? 1500 : 3500;
