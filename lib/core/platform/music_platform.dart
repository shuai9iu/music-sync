import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../models/audio_quality.dart';
import '../models/platform_account.dart';
import '../models/playlist.dart';
import '../models/track.dart';

enum QrLoginStatus {
  waiting,
  scanned,
  verificationRequired,
  confirmed,
  expired,
  failed,
}

class QrLoginSession {
  const QrLoginSession({
    required this.key,
    required this.qrContent,
    this.qrImageBytes,
    this.warning,
  });

  final String key;
  final String qrContent;
  final Uint8List? qrImageBytes;
  final String? warning;
}

class QrPollResult {
  const QrPollResult({
    required this.status,
    this.message,
    this.scannedNickname,
    this.verification,
    this.verificationUrl,
    this.code,
  });

  final QrLoginStatus status;
  final String? message;
  final String? scannedNickname;
  final SecondVerificationChallenge? verification;
  final String? verificationUrl;
  final int? code;
}

class SecondVerificationChallenge {
  const SecondVerificationChallenge({
    required this.decision,
    required this.generalParams,
  });

  final Map<String, dynamic> decision;
  final Map<String, String> generalParams;
}

class ResolvedMediaStream {
  const ResolvedMediaStream({
    required this.url,
    required this.extension,
    required this.actualQuality,
    this.backupUrl,
    this.headers = const {},
    this.expectedSize,
    this.isTrial = false,
    this.previewDurationLimit,
    this.decryptKey,
  });

  final String url;
  final String? backupUrl;
  final String extension;
  final AudioQuality actualQuality;
  final Map<String, String> headers;
  final int? expectedSize;
  final bool isTrial;
  final Duration? previewDurationLimit;
  final String? decryptKey;

  bool permitsPreparedPreview(Duration? actual) {
    final limit = previewDurationLimit;
    return isTrial &&
        limit != null &&
        actual != null &&
        actual > Duration.zero &&
        actual <= limit;
  }
}

class PlatformCapabilities {
  const PlatformCapabilities({
    this.supportsQrLogin = true,
    this.supportsCookieLogin = true,
    this.supportsSmsLogin = false,
    this.supportsPasswordLogin = false,
    this.supportsSearch = true,
    this.supportsUserPlaylists = true,
    this.supportsPlaylistLink = true,
    this.supportedQualities = const [
      AudioQuality.lossless,
      AudioQuality.high,
      AudioQuality.standard,
    ],
  });

  final bool supportsQrLogin;
  final bool supportsCookieLogin;
  final bool supportsSmsLogin;
  final bool supportsPasswordLogin;
  final bool supportsSearch;
  final bool supportsUserPlaylists;
  final bool supportsPlaylistLink;
  final List<AudioQuality> supportedQualities;
}

class PlatformException implements Exception {
  PlatformException(this.message, {this.code});

  final String message;
  final String? code;

  @override
  String toString() => message;
}

class VerificationRequiredException extends PlatformException {
  VerificationRequiredException(super.message, {this.verifyUrl, super.code});

  final String? verifyUrl;
}

class PlaylistPage {
  const PlaylistPage({
    required this.summary,
    required this.tracks,
    required this.hasMore,
    this.nextCursor,
  });

  final PlaylistSummary summary;
  final List<Track> tracks;
  final bool hasMore;
  final String? nextCursor;
}

/// Extensible contract for any music platform (NetEase, Kugou, Soda, etc.).
/// Adding a new music platform only requires implementing this interface and
/// registering it in [PlatformRegistry].
/// Optional contract for platforms whose background refresh may keep a cached
/// account during transient network failures, while token import must always
/// verify the restored credentials against the server.
/// Platforms that can seed a platform-owned browser verification window with
/// the same device and session cookies used by API requests.
abstract class BrowserVerificationCookieSource {
  Map<String, String> browserVerificationCookies();
}

abstract class StrictSessionVerificationSource {
  Future<PlatformAccount?> verifyRestoredSession();
}

abstract class MusicPlatformAdapter {
  String get id;
  String get displayName;
  String get shortName;
  IconData get icon;
  Color get accentColor;
  String get loginHint;
  PlatformCapabilities get capabilities;

  PlatformAccount? get currentAccount;
  bool get isLoggedIn => currentAccount != null;

  /// Restore persisted session state from JSON.
  Future<void> restoreSession(Map<String, dynamic>? saved);

  /// Export current session state to JSON for persistence.
  Map<String, dynamic>? exportSession();

  /// Verify current session against upstream and refresh account info.
  Future<PlatformAccount?> refreshAccount();

  /// Start a QR login session if [capabilities.supportsQrLogin] is true.
  Future<QrLoginSession> startQrLogin();

  /// Poll QR login status; when [QrLoginStatus.confirmed], session is updated.
  Future<QrPollResult> pollQrLogin(QrLoginSession session);

  /// Login with raw cookie / sessionid text.
  Future<PlatformAccount> loginWithCookie(String cookieInput);

  /// Send SMS verification code if [capabilities.supportsSmsLogin] is true.
  Future<void> sendSmsCode(String phone) async {
    throw PlatformException('当前平台不支持短信验证码登录');
  }

  /// Login with phone number and SMS verification code.
  Future<PlatformAccount> loginWithSmsCode(String phone, String code) async {
    throw PlatformException('当前平台不支持短信验证码登录');
  }

  /// Login with account (phone/email/username) and password.
  Future<PlatformAccount> loginWithPassword(
    String account,
    String password,
  ) async {
    throw PlatformException('当前平台不支持账号密码登录');
  }

  /// Clear local credentials.
  Future<void> logout();

  /// Search tracks by keyword.
  Future<List<Track>> searchTracks(
    String keyword, {
    int page = 1,
    int pageSize = 30,
  });

  /// Fetch playlists created or bookmarked by the logged-in user.
  Future<List<PlaylistSummary>> getUserPlaylists();

  /// Fetch full tracks of a playlist by ID.
  Future<PlaylistDetail> getPlaylistDetail(String playlistId);

  /// Lazy-load a single page of tracks for a playlist.
  Future<PlaylistPage> getPlaylistPage(
    String playlistId, {
    int page = 1,
    int pageSize = 50,
    String? cursor,
  }) async {
    final detail = await getPlaylistDetail(playlistId);
    return PlaylistPage(
      summary: detail.summary,
      tracks: detail.tracks,
      hasMore: false,
    );
  }

  /// Optional lyrics lookup for metadata embedding & player display.
  Future<String?> fetchLyrics(Track track) async => null;

  /// Parse a user-pasted URL, share text, or raw ID into a playlist or single-track collection.
  Future<PlaylistDetail> resolveInput(String input);

  /// Resolve the downloadable stream URL for a track at [requestedQuality] (with fallback).
  Future<ResolvedMediaStream> resolveTrackStream(
    Track track,
    AudioQuality requestedQuality,
  );

  /// Optional post-download transform (e.g. Soda Music spade_a AES-CTR decryption).
  Future<String> postProcessDownloadedFile(
    String rawFilePath,
    Track track,
    ResolvedMediaStream stream,
  ) async {
    return rawFilePath;
  }
}

/// Download endpoints that use the platform's own account or public access.
abstract interface class AuthorizedDownloadSource {
  bool get canResolveDownloads;

  Future<ResolvedMediaStream> resolveDownloadStream(
    Track track,
    AudioQuality quality,
  );
}

class DownloadSourceUnavailable extends PlatformException {
  DownloadSourceUnavailable(super.message);
}

/// A fresh, first-party playback request using the currently configured session.
abstract interface class PlaybackAccessSource {
  Future<ResolvedMediaStream> refreshPlaybackSource(Track track);
}

/// A login flow that may require an official browser-side security challenge.
abstract interface class BrowserSecondVerificationSource {
  bool get hasPendingSecondVerification;

  /// Proxy one browser request using the login session's own cookies/device.
  Future<Map<String, dynamic>> proxySecondVerificationRequest(
    Map<String, dynamic> request,
  );

  /// Re-submit the login confirmation after the browser component completes.
  Future<QrPollResult> completeSecondVerification();
}
