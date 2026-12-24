// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:pub_semver/pub_semver.dart';
import 'package:url_launcher/url_launcher.dart';

import 'logging/app_logger.dart';
import 'logging/update_events.dart';
import 'release_installer.dart';
import 'update_feed.dart';

enum UpdateStatus {
  idle,
  checking,
  current,
  available,
  externalAvailable,
  unavailable,
}

enum UpdateTransfer {
  idle,
  downloading,
  preparing,
  ready,
  installing,
  permission,
  confirmation,
  failed,
}

class AppRelease {
  const AppRelease(
    this.version,
    this.tag,
    this.notes, {
    this.sha256,
    this.sources = const [],
    this.page,
  });

  final Version version;
  final String tag;
  final String notes;

  /// Checksum and download addresses of this platform's package, when the feed
  /// that named them was signed.
  final String? sha256;
  final List<Uri> sources;
  final Uri? page;
}

class _DownloadMetadata {
  const _DownloadMetadata({
    required this.tag,
    required this.asset,
    required this.sha256,
    this.totalBytes,
    this.etag,
    this.lastModified,
  });

  final String tag;
  final String asset;
  final String sha256;
  final int? totalBytes;
  final String? etag;
  final String? lastModified;

  String? get ifRange {
    final e = etag?.trim();
    if (e != null &&
        e.isNotEmpty &&
        !e.startsWith('W/') &&
        !e.startsWith('w/')) {
      return e;
    }
    final lm = lastModified?.trim();
    if (lm != null && lm.isNotEmpty) return lm;
    return null;
  }

  Map<String, Object?> toJson() => {
    'tag': tag,
    'asset': asset,
    'totalBytes': totalBytes,
    'etag': etag,
    'lastModified': lastModified,
    'sha256': sha256,
  };

  static _DownloadMetadata? tryParse(String raw) {
    try {
      final data = jsonDecode(raw);
      if (data is! Map<String, dynamic>) return null;
      final tag = data['tag'];
      final asset = data['asset'];
      final digest = data['sha256'];
      final total = data['totalBytes'];
      final etag = data['etag'];
      final lastModified = data['lastModified'];
      if (tag is! String ||
          tag.isEmpty ||
          asset is! String ||
          asset.isEmpty ||
          digest is! String ||
          digest.isEmpty) {
        return null;
      }
      if (total != null && (total is! int || total <= 0)) return null;
      if (etag != null && etag is! String) return null;
      if (lastModified != null && lastModified is! String) return null;
      return _DownloadMetadata(
        tag: tag,
        asset: asset,
        sha256: digest.toLowerCase(),
        totalBytes: total as int?,
        etag: etag as String?,
        lastModified: lastModified as String?,
      );
    } catch (_) {
      return null;
    }
  }
}

class _ContentRange {
  const _ContentRange(this.start, this.end, this.total);

  final int start;
  final int end;
  final int? total;

  static final _pattern = RegExp(
    r'^bytes\s+(\d+)-(\d+)/(\d+|\*)$',
    caseSensitive: false,
  );

  static _ContentRange? parse(String? raw) {
    if (raw == null) return null;
    final match = _pattern.firstMatch(raw.trim());
    if (match == null) return null;
    final start = int.tryParse(match.group(1)!);
    final end = int.tryParse(match.group(2)!);
    final totalGroup = match.group(3)!;
    final total = totalGroup == '*' ? null : int.tryParse(totalGroup);
    if (start == null || end == null || end < start) return null;
    if (totalGroup != '*' && (total == null || end >= total)) return null;
    return _ContentRange(start, end, total);
  }
}

class _RetryableDownloadException implements Exception {
  const _RetryableDownloadException(this.message);

  final String message;

  @override
  String toString() => message;
}

class _ChecksumMismatchException implements Exception {
  const _ChecksumMismatchException();
}

class _SlowSourceException implements Exception {
  const _SlowSourceException(this.rate);

  final int rate;
}

class _DownloadCanceledException implements Exception {
  const _DownloadCanceledException();
}

/// The addresses of one package. Empty means the feed was not signed and the
/// package comes from the feed's own source.
class _DownloadSources {
  _DownloadSources(List<Uri> sources) : _left = [...sources];

  final List<Uri> _left;
  final _rates = <Uri, int>{};
  int _index = 0;
  int _failures = 0;

  bool get isEmpty => _left.isEmpty;
  Uri? get current => isEmpty ? null : _left[_index];

  /// Whether a slow source still has an untested alternative.
  bool get timing => _left.length > 1 && !_rates.containsKey(current);

  /// Gives up on [current]. False when it was the last one.
  bool drop() {
    if (_left.length < 2) return false;
    _left.removeAt(_index);
    _index %= _left.length;
    _failures = 0;
    return true;
  }

  /// Moves on after a failure. False once every source has failed in turn.
  bool failed() {
    _index = (_index + 1) % _left.length;
    return ++_failures % _left.length != 0;
  }

  /// Moves on from a slow source, back to the fastest after trying them all.
  /// False when that is the current one.
  bool slow(int rate) {
    final before = current;
    _rates[before!] = rate;
    var next = _left.indexWhere((source) => !_rates.containsKey(source));
    if (next < 0) {
      next = 0;
      for (var i = 1; i < _left.length; i++) {
        if (_rates[_left[i]]! > _rates[_left[next]]!) next = i;
      }
    }
    _index = next;
    return current != before;
  }
}

class ReleaseUpdates extends ChangeNotifier {
  ReleaseUpdates({
    http.Client? client,
    Future<PackageInfo> Function()? installedBuild,
    TargetPlatform? platform,
    ReleaseInstaller? installer,
    Future<void> Function(Duration)? retryDelay,
    Future<bool> Function(Uri)? openExternalUrl,
    this.includePreviews = const bool.fromEnvironment(
      'OPENREMOTE_UPDATE_PREVIEWS',
    ),
    String updateBaseUrl = const String.fromEnvironment(
      'OPENREMOTE_UPDATE_BASE_URL',
    ),
    this.feedKey = updateFeedKey,
    this.speedWindow = const Duration(seconds: 15),
    this.log = AppLogger.log,
  }) : _client = client ?? http.Client(),
       _installedBuild = installedBuild ?? PackageInfo.fromPlatform,
       _platform = platform ?? defaultTargetPlatform,
       _installer =
           installer ?? ReleaseInstaller(platform ?? defaultTargetPlatform),
       _retryDelay = retryDelay ?? Future<void>.delayed,
       _openExternalUrl = openExternalUrl ?? _launchExternalUrl,
       _customBaseUri = _parseCustomBaseUri(updateBaseUrl),
       _rejectedSource =
           updateBaseUrl.trim().isNotEmpty &&
           _parseCustomBaseUri(updateBaseUrl) == null;

  // Packages and their checksums come from the same source, so plain HTTP would
  // let anyone on the network replace both. Loopback is for tests.
  static Uri? _parseCustomBaseUri(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final parsed = Uri.tryParse(trimmed);
    if (parsed == null ||
        parsed.host.isEmpty ||
        (parsed.scheme != 'https' &&
            !(parsed.scheme == 'http' &&
                const {
                  '127.0.0.1',
                  '::1',
                  'localhost',
                }.contains(parsed.host)))) {
      return null;
    }
    final normalizedPath = parsed.path.endsWith('/')
        ? parsed.path
        : '${parsed.path}/';
    return parsed.replace(path: normalizedPath, query: null, fragment: null);
  }

  static final _sha256Pattern = RegExp(r'^[0-9a-f]{64}$');
  static const _repository = 'pepedd864/open-remote-releases';
  static final _tagPattern = RegExp(
    r'^v(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$',
  );
  // Builds up to 0.3.0 look for, and cache, the APK under this name.
  static const _legacyApk = 'open-remote-android-preview.apk';
  static const _checkInterval = Duration(hours: 2);
  static const _checkRetries = [
    Duration(minutes: 5),
    Duration(minutes: 15),
    Duration(minutes: 30),
    Duration(hours: 1),
    _checkInterval,
  ];
  static const _retryBackoffs = [
    Duration(seconds: 1),
    Duration(seconds: 2),
    Duration(seconds: 4),
    Duration(seconds: 8),
    Duration(seconds: 16),
  ];

  static Future<bool> _launchExternalUrl(Uri uri) =>
      launchUrl(uri, mode: LaunchMode.externalApplication);

  final http.Client _client;
  final Future<PackageInfo> Function() _installedBuild;
  final TargetPlatform _platform;
  final ReleaseInstaller _installer;
  final Future<void> Function(Duration) _retryDelay;
  final Future<bool> Function(Uri) _openExternalUrl;
  final bool includePreviews;
  final String feedKey;
  final UpdateLog log;

  /// How long a source may stay under [_slowBytesPerSecond] before another one
  /// is tried.
  final Duration speedWindow;
  static const _slowBytesPerSecond = 100 * 1024;
  int _feedSerial = -1;
  final Uri? _customBaseUri;
  final bool _rejectedSource;
  Timer? _timer;
  bool _polling = false;
  int _checkFailures = 0;
  Future<void>? _pending;
  Future<void>? _previousCleanup;
  bool _disposed = false;
  bool _handoff = false;
  bool _linuxAutoInstall = false;
  bool _linuxReady = false;
  Directory? _download;
  Directory? _stage;
  File? _archive;
  String? _downloadTag;
  String? _checksum;

  UpdateStatus status = UpdateStatus.idle;
  UpdateTransfer transfer = UpdateTransfer.idle;
  int? downloadPercent;
  String? transferError;
  AppRelease? release;
  AppRelease? installedRelease;
  PackageInfo? installedBuild;
  Version? minimumVersion;
  bool installedYanked = false;
  bool _yankDismissed = false;

  bool get updateRequired =>
      minimumVersion != null &&
      installedBuild != null &&
      Version.parse(installedBuild!.version) < minimumVersion!;
  bool get showUpdateNotice =>
      updateRequired || (installedYanked && !_yankDismissed);

  void dismissYankNotice() {
    if (updateRequired) return;
    _yankDismissed = true;
    notifyListeners();
  }

  static Version? _policyVersion(Object? raw) {
    if (raw is! String) return null;
    final tag = raw.startsWith('v') ? raw : 'v$raw';
    return _tagPattern.hasMatch(tag) ? Version.parse(tag.substring(1)) : null;
  }

  String? get _packageName => kIsWeb
      ? null
      : switch (_platform) {
          TargetPlatform.macOS => 'open-remote-macos-arm64.zip',
          TargetPlatform.windows => 'open-remote-windows-x64.zip',
          TargetPlatform.android => 'open-remote-android.apk',
          TargetPlatform.linux =>
            _linuxAutoInstall ? 'open-remote-linux-x64.deb' : null,
          _ => null,
        };

  bool get isIOS => !kIsWeb && _platform == TargetPlatform.iOS;
  bool get isAndroid => !kIsWeb && _platform == TargetPlatform.android;
  bool get isLinux => !kIsWeb && _platform == TargetPlatform.linux;
  bool get canDownload => _packageName != null;
  bool get supported => canDownload || isIOS || isLinux;
  bool get supportsRemoteInstall => canDownload && !isAndroid && !isLinux;
  bool get previousInstallFailed =>
      (canDownload || isLinux) && _installer.previousInstallFailed;
  Future<PackageInfo> readInstalledBuild() async =>
      installedBuild ??= await _installedBuild();
  bool get busy => switch (transfer) {
    UpdateTransfer.downloading ||
    UpdateTransfer.preparing ||
    UpdateTransfer.installing => true,
    _ => false,
  };
  bool get canInstall =>
      _stage != null || ((isAndroid || _linuxReady) && _archive != null);
  String? get downloadedArchivePath => _archive?.path;
  bool get isLinuxPkexecMissing =>
      isLinux &&
      transfer == UpdateTransfer.confirmation &&
      (transferError == 'update_linux_pkexec_missing' ||
          transferError == 'update_linux_pkexec_missing_manual');

  Uri _customUri(String relativePath) =>
      _customBaseUri!.resolve(relativePath.replaceFirst(RegExp(r'^/+'), ''));

  Uri? get releasePageUri {
    final selected = release;
    if (selected == null) return null;
    if (selected.page != null) return selected.page;
    if (_customBaseUri != null) {
      return _customUri('releases/tag/${selected.tag}');
    }
    return Uri.https(
      'github.com',
      '/$_repository/releases/tag/${selected.tag}',
    );
  }

  Future<bool> openReleasePage() async {
    final uri = releasePageUri;
    if (_disposed || uri == null) return false;
    return _openExternalUrl(uri);
  }

  void start() {
    if (!supported || _polling) return;
    _polling = true;
    if (canDownload || isLinux) {
      if (_installer.previousInstallFailed) {
        log('update_install', {'result': 'failed'});
        _setTransfer(UpdateTransfer.failed, 'update_install_failed');
      }
      _previousCleanup = _installer.cleanPreviousDownload();
    }
    unawaited(_poll());
  }

  /// GitHub is often briefly unreachable, so a failed check is repeated soon.
  Future<void> _poll() async {
    await check();
    if (_disposed) return;
    final delay = _checkFailures == 0
        ? _checkInterval
        : _checkRetries[(_checkFailures - 1).clamp(
            0,
            _checkRetries.length - 1,
          )];
    _timer = Timer(delay, () => unawaited(_poll()));
  }

  Future<void> check() {
    if (_disposed || !supported || busy || _handoff) {
      return Future.value();
    }
    return _pending ??= _check().whenComplete(() => _pending = null);
  }

  Future<void> _check() async {
    final previousStatus = status;
    status = UpdateStatus.checking;
    notifyListeners();
    try {
      if (_rejectedSource) {
        // Never fall back to another source than the one this build names.
        throw StateError('OPENREMOTE_UPDATE_BASE_URL must be an HTTPS URL');
      }
      if (isLinux) {
        _linuxAutoInstall = await _installer.canInstallLinuxDeb();
        if (_disposed) return;
      }
      final build = installedBuild ?? await _installedBuild();
      if (_disposed) return;
      installedBuild = build;
      final version = Version.parse(build.version);
      final signed = _customBaseUri != null
          ? null
          : await SignedUpdateFeed.fetch(_client, key: feedKey, log: log);
      if (_disposed) return;
      if (signed != null) {
        if (signed.serial < _feedSerial) {
          log('update_feed_failed', {
            'serial': signed.serial,
            'reason': 'outdated',
          });
          throw StateError('Every reachable copy of the feed is out of date');
        }
        _feedSerial = signed.serial;
      }
      // Existing feeds are arrays. An envelope can also withdraw a tag
      // after the release itself has been removed from the list.
      final feed = signed?.policy ?? await _plainFeed();
      final policy = feed is Map ? feed : const {};
      final updates = (feed is List ? feed : policy['releases']) as List;
      final entries = updates.whereType<Map<String, dynamic>>();
      final withdrawn = <Version>{};
      final yanked = policy['yanked'];
      if (yanked is List) {
        withdrawn.addAll(yanked.map(_policyVersion).whereType<Version>());
      }
      for (final entry in entries) {
        final tag = entry['tag_name'];
        if (entry['yanked'] == true &&
            entry['draft'] != true &&
            tag is String &&
            _tagPattern.hasMatch(tag)) {
          withdrawn.add(Version.parse(tag.substring(1)));
        }
      }
      final globalMinimum = _policyVersion(policy['min_version']);
      Version? minimum = globalMinimum;
      AppRelease? newest;
      AppRelease? current;
      for (final entry in entries) {
        final tag = entry['tag_name'];
        if (tag is! String ||
            !_tagPattern.hasMatch(tag) ||
            entry['draft'] == true ||
            (!includePreviews && entry['prerelease'] == true)) {
          continue;
        }
        final package = _packageName;
        String? digest;
        if (package != null) {
          final assets = entry['assets'];
          final asset = assets is! List
              ? null
              : assets
                    .whereType<Map>()
                    .where((asset) => asset['name'] == package)
                    .firstOrNull;
          if (asset == null) continue;
          final raw = asset['sha256'];
          if (signed != null && raw is String && _sha256Pattern.hasMatch(raw)) {
            digest = raw;
          }
        }
        final candidate = Version.parse(tag.substring(1));
        if (withdrawn.contains(candidate)) continue;
        final body = entry['body'];
        final entryRelease = AppRelease(
          candidate,
          tag,
          body is String ? body.trim() : '',
          sha256: digest,
          sources: [
            if (digest != null)
              for (final address in signed!.sources)
                Uri.parse(
                  address
                      .replaceAll('{tag}', tag)
                      .replaceAll('{asset}', package!),
                ),
          ],
          page: signed == null || signed.pages.isEmpty
              ? null
              : Uri.parse(signed.pages.first.replaceAll('{tag}', tag)),
        );
        if (candidate == version) current = entryRelease;
        if (candidate > version &&
            (newest == null || candidate > newest.version)) {
          newest = entryRelease;
          minimum = globalMinimum ?? _policyVersion(entry['min_version']);
        }
      }
      if (_disposed) return;
      _checkFailures = 0;
      // Keep a prepared installer pinned unless the feed explicitly
      // withdraws it or raises the minimum beyond its version.
      final prepared = _policyVersion(_downloadTag);
      if (_archive != null && prepared != null) {
        if (withdrawn.contains(prepared) ||
            (minimum != null && prepared < minimum)) {
          final stage = _stage;
          final archive = _archive!;
          _stage = null;
          _archive = null;
          _linuxReady = false;
          _downloadTag = null;
          _checksum = null;
          downloadPercent = null;
          transfer = UpdateTransfer.idle;
          transferError = null;
          await _remove(stage);
          await _deleteFile(archive);
          if (_disposed) return;
        } else {
          newest = release;
        }
      }
      minimumVersion = minimum;
      installedYanked = withdrawn.contains(version);
      if (!installedYanked) _yankDismissed = false;
      if (minimum != null && newest != null && newest.version < minimum) {
        newest = null;
      }
      release = newest;
      installedRelease = current;
      status = newest == null
          ? (installedYanked || updateRequired
                ? UpdateStatus.unavailable
                : UpdateStatus.current)
          : canDownload
          ? UpdateStatus.available
          : UpdateStatus.externalAvailable;
      log('update_check', {
        'result': status.name,
        'version': ?newest?.version.toString(),
      });
      if (canDownload) {
        await _cleanStalePartial(newest?.tag, version);
      }
    } catch (error) {
      if (_disposed) return;
      log('update_check', {'result': 'failed', ...updateFailure(error)});
      _checkFailures++;
      status = _archive == null ? UpdateStatus.unavailable : previousStatus;
    }
    notifyListeners();
  }

  /// The unsigned feed of a self-hosted source, or GitHub's own when no signed
  /// copy can be read. Packages then come from that same source only.
  Future<Object?> _plainFeed() async {
    final uri = _customBaseUri != null
        ? _customUri('update-feed.json')
        : Uri.https(
            'raw.githubusercontent.com',
            '/$_repository/master/.github/update-feed.json',
          );
    final response = await _client
        .get(uri, headers: {'Accept': 'application/json'})
        .timeout(const Duration(seconds: 10));
    if (response.statusCode != 200) {
      throw StateError('Update source returned HTTP ${response.statusCode}');
    }
    log('update_feed', {
      'source': _customBaseUri != null ? 'custom' : 'github',
      'result': 'unsigned',
    });
    return jsonDecode(utf8.decode(response.bodyBytes));
  }

  Future<void> download() async {
    await _pending;
    final selected = release;
    final asset = _packageName;
    if (_disposed || selected == null || asset == null || busy || canInstall) {
      return;
    }
    await _previousCleanup;
    if (_disposed) return;
    var staging = false;
    try {
      if (_downloadTag != selected.tag || _archive == null) {
        _download ??= await _installer.downloadDirectory();
        final dir = _download!;
        final finalFile = File.fromUri(dir.uri.resolve(asset));
        final partFile = File.fromUri(dir.uri.resolve('$asset.part'));
        final metaFile = File.fromUri(dir.uri.resolve('$asset.part.json'));

        var meta = await _readMetadata(metaFile);
        if (meta != null && (meta.tag != selected.tag || meta.asset != asset)) {
          await _deletePartialFiles(partFile, metaFile, finalFile);
          meta = null;
          downloadPercent = null;
        }
        if (meta != null && await partFile.exists()) {
          final existing = await partFile.length();
          if (meta.totalBytes != null &&
              meta.totalBytes! > 0 &&
              existing <= meta.totalBytes!) {
            final pct = (existing * 100 ~/ meta.totalBytes!)
                .clamp(0, 100)
                .toInt();
            if (downloadPercent == null || pct > downloadPercent!) {
              downloadPercent = pct;
            }
          }
        } else if (meta == null) {
          downloadPercent = null;
        }
        _setTransfer(UpdateTransfer.downloading);

        final digest =
            selected.sha256 ?? await _expectedChecksum(selected.tag, asset);
        if (_disposed) return;

        if (!await partFile.exists() && await finalFile.exists()) {
          if (await _sha256File(finalFile) == digest) {
            downloadPercent = 100;
            _archive = finalFile;
            _downloadTag = selected.tag;
            _checksum = digest;
          } else {
            await _deleteFile(finalFile);
          }
        }

        if (_archive == null) {
          if (meta == null || meta.sha256 != digest) {
            await _deletePartialFiles(partFile, metaFile, finalFile);
            meta = _DownloadMetadata(
              tag: selected.tag,
              asset: asset,
              sha256: digest,
            );
            await _writeMetadata(metaFile, meta);
            downloadPercent = null;
            notifyListeners();
          } else if (!await partFile.exists()) {
            meta = _DownloadMetadata(
              tag: selected.tag,
              asset: asset,
              sha256: digest,
            );
            await _writeMetadata(metaFile, meta);
          }

          final sources = _DownloadSources(selected.sources);
          final clock = Stopwatch()..start();
          while (true) {
            await _downloadAssetResumable(
              tag: selected.tag,
              asset: asset,
              expectedDigest: digest,
              partFile: partFile,
              metaFile: metaFile,
              initialMeta: meta!,
              sources: sources,
            );
            if (_disposed) return;
            final source = _sourceName(sources.current);
            if (await _sha256File(partFile) == digest) {
              log('update_downloaded', {
                'source': source,
                'version': selected.version.toString(),
                'bytes': await partFile.length(),
                'ms': clock.elapsedMilliseconds,
              });
              break;
            }
            log('update_source_failed', {
              'source': source,
              'reason': 'checksum',
            });
            await _deletePartialFiles(partFile, metaFile, finalFile);
            downloadPercent = null;
            // Do not trust the source that finished this file again.
            if (!sources.drop()) {
              await _removeIfEmpty(dir);
              throw const _ChecksumMismatchException();
            }
            meta = _DownloadMetadata(
              tag: selected.tag,
              asset: asset,
              sha256: digest,
            );
            await _writeMetadata(metaFile, meta);
          }
          if (await finalFile.exists()) {
            await _deleteFile(finalFile);
          }
          await partFile.rename(finalFile.path);
          await _deleteFile(metaFile);
          downloadPercent = 100;
          _archive = finalFile;
          _downloadTag = selected.tag;
          _checksum = digest;
        }
      } else {
        _setTransfer(UpdateTransfer.downloading);
      }

      if (_disposed) return;
      if (isAndroid) {
        await _offerAndroid();
      } else if (isLinux) {
        staging = true;
        _setTransfer(UpdateTransfer.preparing);
        await _installer.validateLinuxPackage(
          _archive!,
          _checksum!,
          selected.version.toString(),
        );
        if (_disposed) return;
        _linuxReady = true;
        _setTransfer(UpdateTransfer.ready);
      } else {
        staging = true;
        _setTransfer(UpdateTransfer.preparing);
        final stage = await _installer.stage(
          _archive!,
          _checksum!,
          selected.version.toString(),
        );
        if (_disposed) {
          await _remove(stage);
          return;
        }
        _stage = stage;
        _setTransfer(UpdateTransfer.ready);
      }
      // Also covers a package kept from an earlier attempt.
      log('update_ready', {'version': selected.version.toString()});
    } on _DownloadCanceledException {
      return;
    } catch (error) {
      final code = error is PlatformException
          ? error.code
          : staging
          ? 'update_install_failed'
          : 'update_download_failed';
      log('update_failed', {
        'code': code,
        'version': selected.version.toString(),
        ...updateFailure(error),
        if (error is _ChecksumMismatchException) 'reason': 'checksum',
      });
      _setTransfer(UpdateTransfer.failed, code);
    }
  }

  Future<void> install(Future<void> Function() prepareToQuit) async {
    await _pending;
    if (_disposed || busy || !canInstall) return;
    if (isAndroid) {
      await _offerAndroid();
      return;
    }
    if (isLinux) {
      await _installLinux(prepareToQuit);
      return;
    }
    _setTransfer(UpdateTransfer.installing);
    _handoff = true;
    log('update_install', {'version': ?_downloadTag?.substring(1)});
    try {
      await _installer.restart(_stage!, _download!, prepareToQuit);
    } catch (error) {
      _handoff = false;
      log('update_install', {'result': 'failed', ...updateFailure(error)});
      _setTransfer(UpdateTransfer.failed, 'update_install_failed');
    }
  }

  Future<void> _installLinux(Future<void> Function() prepareToQuit) async {
    final archive = _archive;
    final download = _download;
    if (archive == null || download == null) return;
    _setTransfer(UpdateTransfer.installing);
    _handoff = true;
    try {
      final outcome = await _installer.installLinuxDeb(
        archive,
        download,
        prepareToQuit,
      );
      if (_disposed) return;
      switch (outcome) {
        case LinuxInstallOutcome.installed:
          return;
        case LinuxInstallOutcome.pkexecMissing:
          _handoff = false;
          final opened = await _installer.openLinuxDownloadFallback(archive);
          _setTransfer(
            UpdateTransfer.confirmation,
            opened
                ? 'update_linux_pkexec_missing'
                : 'update_linux_pkexec_missing_manual',
          );
        case LinuxInstallOutcome.authCanceled:
          _handoff = false;
          final opened = await _installer.openLinuxDownloadFallback(archive);
          _setTransfer(
            UpdateTransfer.confirmation,
            opened
                ? 'update_linux_auth_canceled'
                : 'update_linux_auth_canceled_manual',
          );
        case LinuxInstallOutcome.failed:
          _handoff = false;
          _setTransfer(UpdateTransfer.failed, 'update_install_failed');
      }
    } catch (_) {
      _handoff = false;
      _setTransfer(UpdateTransfer.failed, 'update_install_failed');
    }
  }

  Future<void> _offerAndroid() async {
    _setTransfer(UpdateTransfer.installing);
    try {
      final permission = await _installer.requestAndroidInstall(
        _archive!,
        _downloadTag!.substring(1),
      );
      _setTransfer(
        permission ? UpdateTransfer.permission : UpdateTransfer.confirmation,
      );
    } catch (error) {
      _setTransfer(
        UpdateTransfer.failed,
        error is PlatformException ? error.code : 'update_install_failed',
      );
    }
  }

  Future<String> _expectedChecksum(String tag, String asset) async {
    final response = await _assetResponse(tag, 'SHA256SUMS.txt');
    final buffer = BytesBuilder(copy: false);
    await for (final bytes in response.stream.timeout(
      const Duration(seconds: 25),
    )) {
      if (_disposed) throw const _DownloadCanceledException();
      if (buffer.length + bytes.length > 256 * 1024) {
        throw const FormatException('Update checksums file is too large');
      }
      buffer.add(bytes);
    }
    final pattern = RegExp(
      '^([a-fA-F0-9]{64})\\s+\\*?${RegExp.escape(asset)}\$',
    );
    for (final line in const LineSplitter().convert(
      utf8.decode(buffer.takeBytes()),
    )) {
      final match = pattern.firstMatch(line.trim());
      if (match != null) return match.group(1)!.toLowerCase();
    }
    throw const FormatException('Missing update checksum');
  }

  Future<void> _downloadAssetResumable({
    required String tag,
    required String asset,
    required String expectedDigest,
    required File partFile,
    required File metaFile,
    required _DownloadMetadata initialMeta,
    required _DownloadSources sources,
  }) async {
    const maxBytes = 512 * 1024 * 1024;
    var meta = initialMeta;
    var retries = 0;

    while (true) {
      if (_disposed) throw const _DownloadCanceledException();
      var existing = await partFile.exists() ? await partFile.length() : 0;
      if (existing > maxBytes ||
          (meta.totalBytes != null && existing > meta.totalBytes!)) {
        await _deleteFile(partFile);
        existing = 0;
        meta = _DownloadMetadata(
          tag: tag,
          asset: asset,
          sha256: expectedDigest,
        );
        await _writeMetadata(metaFile, meta);
      }

      final requestHeaders = <String, String>{};
      if (existing > 0) {
        requestHeaders['Range'] = 'bytes=$existing-';
        final ifRange = meta.ifRange;
        // Mirrors have their own validators. The signed checksum decides.
        if (ifRange != null && sources.isEmpty) {
          requestHeaders['If-Range'] = ifRange;
        }
      }

      final source = _sourceName(sources.current);
      log('update_source', {'source': source, 'offset': existing});
      try {
        final response = await _assetResponse(
          tag,
          asset,
          headers: requestHeaders,
          acceptedStatuses: const {200, 206, 416},
          source: sources.current,
        );

        if (response.statusCode == 416) {
          await _drain(response);
          if (existing == 0) {
            throw StateError('Update asset returned HTTP 416 with empty part');
          }
          return;
        }

        final responseLength = _headerContentLength(response);
        final responseEtag = _header(response.headers, 'etag')?.trim();
        final responseLastModified = _header(
          response.headers,
          'last-modified',
        )?.trim();

        late final FileMode fileMode;
        late final int initialReceived;
        late final int? totalLength;
        late final int? expectedAttemptEnd;

        if (response.statusCode == 206) {
          final range = _ContentRange.parse(
            _header(response.headers, 'content-range'),
          );
          final validatorMismatch =
              sources.isEmpty &&
              ((responseEtag != null &&
                      meta.etag != null &&
                      responseEtag != meta.etag) ||
                  (meta.etag == null &&
                      responseLastModified != null &&
                      meta.lastModified != null &&
                      responseLastModified != meta.lastModified));
          final startMismatch = range == null || range.start != existing;
          final totalMismatch =
              range == null ||
              range.total == null ||
              (meta.totalBytes != null && range.total != meta.totalBytes);
          final span = range == null ? null : range.end - range.start + 1;
          final spanMismatch =
              span == null ||
              (responseLength != null && responseLength != span);
          final totalTooLarge =
              range?.total != null &&
              (range!.total! <= 0 || range.total! > maxBytes);

          if (existing == 0 ||
              startMismatch ||
              totalMismatch ||
              spanMismatch ||
              validatorMismatch ||
              totalTooLarge) {
            await _drain(response);
            throw const FormatException('Invalid 206 Content-Range response');
          }

          fileMode = FileMode.writeOnlyAppend;
          initialReceived = existing;
          totalLength = range.total;
          expectedAttemptEnd = range.end + 1;
          meta = _DownloadMetadata(
            tag: tag,
            asset: asset,
            sha256: expectedDigest,
            totalBytes: totalLength,
            etag: responseEtag ?? meta.etag,
            lastModified: responseLastModified ?? meta.lastModified,
          );
          await _writeMetadata(metaFile, meta);
        } else {
          if (responseLength != null &&
              (responseLength <= 0 || responseLength > maxBytes)) {
            await _drain(response);
            throw const FormatException('Invalid update size');
          }
          fileMode = FileMode.writeOnly;
          initialReceived = 0;
          totalLength = responseLength;
          expectedAttemptEnd = responseLength;
          meta = _DownloadMetadata(
            tag: tag,
            asset: asset,
            sha256: expectedDigest,
            totalBytes: totalLength,
            etag: responseEtag,
            lastModified: responseLastModified,
          );
          await _writeMetadata(metaFile, meta);
        }

        var received = initialReceived;
        _updateDownloadPercent(received, totalLength);
        final handle = await partFile.open(mode: fileMode);
        final clock = Stopwatch()..start();
        var windowStart = received;
        try {
          await for (final chunk in response.stream.timeout(
            const Duration(seconds: 30),
          )) {
            if (_disposed) throw const _DownloadCanceledException();
            received += chunk.length;
            if (received > maxBytes) {
              throw const FormatException('Invalid update size');
            }
            await handle.writeFrom(chunk);
            _updateDownloadPercent(received, totalLength);
            if (sources.timing && clock.elapsed >= speedWindow) {
              final rate =
                  (received - windowStart) *
                  1000 ~/
                  (clock.elapsedMilliseconds + 1);
              if (rate < _slowBytesPerSecond && sources.slow(rate)) {
                throw _SlowSourceException(rate);
              }
              clock.reset();
              windowStart = received;
            }
          }
        } finally {
          await handle.close();
        }

        if (_disposed) throw const _DownloadCanceledException();
        if (received == 0) {
          throw const _RetryableDownloadException('Empty update stream');
        }
        if (expectedAttemptEnd != null && received < expectedAttemptEnd) {
          throw const _RetryableDownloadException('Incomplete update stream');
        }
        if (expectedAttemptEnd != null && received > expectedAttemptEnd) {
          throw const FormatException('Update stream exceeded expected size');
        }
        if (totalLength != null && received < totalLength) {
          continue;
        }
        return;
      } catch (error) {
        if (_disposed || error is _DownloadCanceledException) {
          throw const _DownloadCanceledException();
        }
        log('update_source_failed', {
          'source': source,
          ...updateFailure(error),
          if (error is _SlowSourceException) ...{
            'reason': 'slow',
            'kbps': error.rate * 8 ~/ 1000,
          },
          if (error is _RetryableDownloadException &&
              !error.message.contains('HTTP'))
            'reason': 'incomplete',
        });
        if (error is _SlowSourceException) continue;
        if (!sources.isEmpty) {
          // Another source first. Wait only after all of them failed.
          if (!_isRetryable(error)) {
            if (sources.drop()) continue;
            rethrow;
          }
          if (sources.failed()) continue;
        }
        if (!_isRetryable(error) || retries >= _retryBackoffs.length) {
          rethrow;
        }
        final delay = _retryBackoffs[retries++];
        await _retryDelay(delay);
        if (_disposed) throw const _DownloadCanceledException();
      }
    }
  }

  String _sourceName(Uri? source) => source != null
      ? updateSource(source)
      : _customBaseUri != null
      ? 'custom'
      : 'github';

  Future<http.StreamedResponse> _assetResponse(
    String tag,
    String filename, {
    Map<String, String> headers = const {},
    Set<int> acceptedStatuses = const {200},
    Uri? source,
  }) async {
    var uri =
        source ??
        (_customBaseUri != null
            ? _customUri('releases/download/$tag/$filename')
            : Uri.https(
                'github.com',
                '/$_repository/releases/download/$tag/$filename',
              ));
    for (var hop = 0; hop < 5; hop++) {
      final request = http.Request('GET', uri)
        ..followRedirects = false
        ..headers.addAll(headers);
      final response = await _client
          .send(request)
          .timeout(const Duration(seconds: 20));
      if (acceptedStatuses.contains(response.statusCode)) return response;
      final location = _header(response.headers, 'location');
      await _drain(response);
      if (response.statusCode == 429 ||
          (response.statusCode >= 500 && response.statusCode < 600)) {
        throw _RetryableDownloadException(
          'Update asset returned HTTP ${response.statusCode}',
        );
      }
      if (response.statusCode < 300 ||
          response.statusCode >= 400 ||
          location == null) {
        throw StateError('Update asset returned HTTP ${response.statusCode}');
      }
      final next = uri.resolve(location);
      // A signed checksum protects the package wherever a mirror stores it.
      final allowedRedirect = source != null
          ? next.scheme == 'https' && next.userInfo.isEmpty
          : _customBaseUri != null
          ? next.scheme == _customBaseUri.scheme &&
                next.host == _customBaseUri.host &&
                next.port == _customBaseUri.port &&
                next.userInfo.isEmpty
          : next.scheme == 'https' &&
                next.userInfo.isEmpty &&
                (!next.hasPort || next.port == 443) &&
                const {
                  'release-assets.githubusercontent.com',
                  'objects.githubusercontent.com',
                }.contains(next.host);
      if (!allowedRedirect) {
        throw const FormatException(
          'Unrecognized GitHub release asset redirect',
        );
      }
      uri = next;
    }
    throw const FormatException('Too many GitHub asset redirects');
  }

  Future<void> _cleanStalePartial(
    String? activeTag,
    Version installedVersion,
  ) async {
    await _previousCleanup;
    if (_disposed) return;
    final asset = _packageName;
    if (asset == null) return;
    final dir = _download ?? await _installer.existingDownloadDirectory();
    if (dir == null || !await dir.exists()) return;
    if (isAndroid) {
      for (final name in const [
        _legacyApk,
        '$_legacyApk.part',
        '$_legacyApk.part.json',
      ]) {
        await _deleteFile(File.fromUri(dir.uri.resolve(name)));
      }
      await _removeIfEmpty(dir);
      if (!await dir.exists()) return;
    }
    final finalFile = File.fromUri(dir.uri.resolve(asset));
    final partFile = File.fromUri(dir.uri.resolve('$asset.part'));
    final metaFile = File.fromUri(dir.uri.resolve('$asset.part.json'));
    final meta = await _readMetadata(metaFile);

    var stale = false;
    if (meta == null) {
      if (await partFile.exists() || await metaFile.exists()) {
        stale = true;
      }
    } else if (meta.asset != asset) {
      stale = true;
    } else if (activeTag != null && meta.tag != activeTag) {
      stale = true;
    } else if (activeTag == null && _tagPattern.hasMatch(meta.tag)) {
      final metaVersion = Version.parse(meta.tag.substring(1));
      if (metaVersion <= installedVersion) {
        stale = true;
      }
    }

    if (stale) {
      await _deletePartialFiles(partFile, metaFile, finalFile);
      await _removeIfEmpty(dir);
      if (_downloadTag != null && _downloadTag != activeTag) {
        _downloadTag = null;
        _checksum = null;
        _archive = null;
      }
      downloadPercent = null;
      if (transfer == UpdateTransfer.failed) {
        transfer = UpdateTransfer.idle;
        transferError = null;
      }
    }
  }

  bool _isRetryable(Object error) =>
      error is _RetryableDownloadException ||
      error is http.ClientException ||
      error is SocketException ||
      error is HttpException ||
      error is TimeoutException ||
      error is HandshakeException ||
      error is TlsException;

  void _updateDownloadPercent(int received, int? total) {
    if (_disposed || total == null || total <= 0) return;
    final value = (received * 100 ~/ total).clamp(0, 100).toInt();
    if (downloadPercent == null || value > downloadPercent!) {
      downloadPercent = value;
      notifyListeners();
    }
  }

  static String? _header(Map<String, String> headers, String name) {
    final direct = headers[name];
    if (direct != null) return direct;
    final lower = name.toLowerCase();
    for (final entry in headers.entries) {
      if (entry.key.toLowerCase() == lower) return entry.value;
    }
    return null;
  }

  static int? _headerContentLength(http.StreamedResponse response) {
    if (response.contentLength != null) return response.contentLength;
    final raw = _header(response.headers, 'content-length');
    return raw == null ? null : int.tryParse(raw.trim());
  }

  static Future<void> _drain(http.StreamedResponse response) async {
    final subscription = response.stream.listen((_) {});
    await subscription.cancel();
  }

  static Future<String> _sha256File(File file) async =>
      (await sha256.bind(file.openRead()).first).toString();

  static Future<_DownloadMetadata?> _readMetadata(File file) async {
    try {
      if (!await file.exists()) return null;
      return _DownloadMetadata.tryParse(await file.readAsString());
    } on FileSystemException {
      return null;
    }
  }

  static Future<void> _writeMetadata(File file, _DownloadMetadata meta) async {
    final temp = File('${file.path}.tmp');
    await temp.writeAsString(jsonEncode(meta.toJson()), flush: true);
    await temp.rename(file.path);
  }

  static Future<void> _deleteFile(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } on FileSystemException {
      // File may already be absent.
    }
  }

  static Future<void> _deletePartialFiles(
    File partFile,
    File metaFile,
    File finalFile,
  ) async {
    await _deleteFile(partFile);
    await _deleteFile(metaFile);
    await _deleteFile(File('${metaFile.path}.tmp'));
    await _deleteFile(finalFile);
  }

  Future<void> _removeIfEmpty(Directory dir) async {
    try {
      if (!await dir.exists()) return;
      if (await dir.list().isEmpty) {
        await dir.delete();
        if (_download?.path == dir.path) _download = null;
      }
    } on FileSystemException {
      // Directory may have been removed or populated concurrently.
    }
  }

  void _setTransfer(UpdateTransfer value, [String? error]) {
    if (_disposed) return;
    transfer = value;
    transferError = error;
    notifyListeners();
  }

  Future<void> _remove(Directory? directory) async {
    if (directory == null) return;
    try {
      await directory.delete(recursive: true);
    } on FileSystemException {
      // A canceled request or the operating system may already have removed it.
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _client.close();
    if (!_handoff && transfer != UpdateTransfer.confirmation) {
      unawaited(_remove(_stage));
    }
    super.dispose();
  }
}
