// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:openremote_app/release_installer.dart';
import 'package:openremote_app/release_updates.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'unsigned_feed.dart';

Map<String, Object> release(
  String tag, {
  bool preview = false,
  bool draft = false,
  String? asset = 'open-remote-macos-arm64.zip',
  String body = '更新记录',
}) => {
  'tag_name': tag,
  'prerelease': preview,
  'draft': draft,
  'body': body,
  'assets': [
    if (asset != null) {'name': asset},
  ],
};

ReleaseUpdates updater(
  http.Client client, {
  bool previews = false,
  TargetPlatform platform = TargetPlatform.macOS,
  ReleaseInstaller? installer,
  String installedVersion = '0.1.1',
  Future<void> Function(Duration)? retryDelay,
  Future<bool> Function(Uri)? openExternalUrl,
}) => ReleaseUpdates(
  client: UnsignedFeed(client),
  installedBuild: () async => PackageInfo(
    appName: 'OpenRemote',
    packageName: 'org.openremote.app',
    version: installedVersion,
    buildNumber: '2',
  ),
  platform: platform,
  installer: installer,
  retryDelay: retryDelay ?? (_) async {},
  openExternalUrl: openExternalUrl,
  includePreviews: previews,
);

class _TestInstaller extends ReleaseInstaller {
  _TestInstaller(
    super.platform,
    this.root, {
    this.expectedPayload = 'new package',
    this.expectedVersion = '0.1.2',
  });

  final Directory root;
  final String expectedPayload;
  final String expectedVersion;
  int preparations = 0;
  int restarts = 0;
  int androidPrompts = 0;

  Directory get cacheDir => Directory('${root.path}/openremote-update-cache');

  @override
  Future<Directory> downloadDirectory() async {
    await cacheDir.create(recursive: true);
    return cacheDir;
  }

  @override
  Future<Directory?> existingDownloadDirectory() async =>
      await cacheDir.exists() ? cacheDir : null;

  @override
  Future<Directory> stage(File archive, String checksum, String version) async {
    preparations++;
    expect(await archive.readAsString(), expectedPayload);
    expect(version, expectedVersion);
    return root.createTemp('stage-');
  }

  @override
  Future<void> restart(
    Directory stage,
    Directory download,
    Future<void> Function() prepareToQuit,
  ) async {
    restarts++;
    await prepareToQuit();
  }

  @override
  Future<bool> requestAndroidInstall(File archive, String version) async {
    expect(await archive.readAsString(), expectedPayload);
    expect(version, expectedVersion);
    return ++androidPrompts == 1;
  }
}

http.StreamedResponse _streamedBytes(
  List<int> bytes,
  int statusCode, {
  Map<String, String> headers = const {},
  int? contentLength,
}) => http.StreamedResponse(
  Stream.value(bytes),
  statusCode,
  contentLength: contentLength ?? bytes.length,
  headers: headers,
);

http.StreamedResponse _failingStream(
  List<int> firstChunk,
  int statusCode, {
  required int contentLength,
  Map<String, String> headers = const {},
  Object? error,
}) {
  final controller = StreamController<List<int>>();
  scheduleMicrotask(() {
    if (firstChunk.isNotEmpty) controller.add(firstChunk);
    if (error != null) {
      controller.addError(error);
    }
    unawaited(controller.close());
  });
  return http.StreamedResponse(
    controller.stream,
    statusCode,
    contentLength: contentLength,
    headers: headers,
  );
}

void main() {
  testWidgets('checks every two hours and sooner after failures', (tester) async {
    var requests = 0;
    var online = true;
    final updates = updater(
      MockClient((_) async {
        requests++;
        return online
            ? http.Response.bytes(utf8.encode(jsonEncode([release('v0.1.2')])), 200)
            : http.Response('', 503);
      }),
      platform: TargetPlatform.iOS,
    );
    Future<void> expectNextCheckAfter(Duration delay) async {
      final before = requests;
      await tester.pump(delay - const Duration(seconds: 1));
      expect(requests, before);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(requests, before + 1);
    }

    updates
      ..start()
      ..start();
    await tester.pump();
    expect(requests, 1);
    online = false;
    await expectNextCheckAfter(const Duration(hours: 2));
    for (final minutes in const [5, 15, 30, 60, 120]) {
      await expectNextCheckAfter(Duration(minutes: minutes));
    }
    online = true;
    await expectNextCheckAfter(const Duration(hours: 2));
    await expectNextCheckAfter(const Duration(hours: 2));
    updates.dispose();
  });

  ReleaseUpdates fromFeed(Object feed, {String installed = '0.1.1'}) {
    final updates = updater(
      MockClient(
        (_) async => http.Response.bytes(utf8.encode(jsonEncode(feed)), 200),
      ),
      installedVersion: installed,
    );
    addTearDown(updates.dispose);
    return updates;
  }

  test(
    'only the newest compatible non-yanked release sets the minimum',
    () async {
      final feed = [
        {...release('v0.1.10'), 'min_version': 'v0.1.2'},
        {...release('v0.1.3'), 'min_version': '0.1.3'},
        {...release('v0.2.0'), 'yanked': true, 'min_version': '0.2.0'},
        {...release('v0.3.0', preview: true), 'min_version': '0.3.0'},
        {...release('v0.4.0', asset: null), 'min_version': '0.4.0'},
      ];
      final old = fromFeed(feed);
      await old.check();
      expect(old.release?.tag, 'v0.1.10');
      expect(old.updateRequired, isTrue);
      old.dismissYankNotice();
      expect(old.showUpdateNotice, isTrue);
      final supported = fromFeed(feed, installed: '0.1.2');
      await supported.check();
      expect(supported.showUpdateNotice, isFalse);
    },
  );

  test('a custom source must use HTTPS or loopback', () async {
    for (final (source, host) in [
      ('https://updates.example.com/app', 'updates.example.com'),
      ('http://127.0.0.1:18080', '127.0.0.1'),
      ('http://updates.example.com', null),
      ('http://192.168.1.5:8080', null),
      ('http://localhost.example.com', null),
      ('updates.example.com', null),
    ]) {
      final hosts = <String>[];
      final updates = ReleaseUpdates(
        platform: TargetPlatform.windows,
        updateBaseUrl: source,
        installedBuild: () async => PackageInfo(
          appName: 'OpenRemote',
          packageName: 'openremote_app',
          version: '0.1.9',
          buildNumber: '106',
        ),
        client: MockClient((request) async {
          hosts.add(request.url.host);
          return http.Response('[]', 200);
        }),
      );
      await updates.check();
      // A rejected source must not fall back to the official one either.
      expect(hosts, [?host], reason: source);
      expect(
        updates.status == UpdateStatus.unavailable,
        host == null,
        reason: source,
      );
      updates.dispose();
    }
  });

  test('withdrawn installed tag prompts even without its assets', () async {
    final updates = fromFeed([
      {...release('v0.1.1', asset: null), 'yanked': true},
      release('v0.1.2'),
      {...release('v0.1.3'), 'yanked': true},
      release('v0.1.3'),
    ]);
    await updates.check();
    expect(updates.release?.tag, 'v0.1.2');
    expect(updates.installedYanked, isTrue);
    expect(updates.showUpdateNotice, isTrue);
    updates.dismissYankNotice();
    expect(updates.showUpdateNotice, isFalse);
  });

  test(
    'no downgrade or false current status when replacement is withdrawn',
    () async {
      final updates = fromFeed({
        'min_version': '0.1.3',
        'yanked': ['0.1.1', 'v0.1.3'],
        'releases': [release('v0.1.0'), release('v0.1.2'), release('v0.1.3')],
      });
      await updates.check();
      expect(updates.status, UpdateStatus.unavailable);
      expect(updates.updateRequired, isTrue);
      expect(updates.installedYanked, isTrue);
      expect(updates.release, isNull);
    },
  );

  test(
    'missing or malformed optional fields retain normal update behavior',
    () async {
      for (final entry in [
        release('v0.1.2'),
        {...release('v0.1.2'), 'min_version': 'invalid', 'yanked': 'false'},
      ]) {
        final updates = fromFeed([entry]);
        await updates.check();
        expect(updates.status, UpdateStatus.available);
        expect(updates.showUpdateNotice, isFalse);
      }
    },
  );

  test('a new check invalidates a prepared withdrawn installer', () async {
    final root = await Directory.systemTemp.createTemp('release-update-test-');
    addTearDown(() => root.delete(recursive: true));
    final installer = _TestInstaller(TargetPlatform.macOS, root);
    final entry = release('v0.1.2');
    final updates = updater(
      MockClient((request) async {
        if (request.url.path.endsWith('update-feed.json')) {
          return http.Response.bytes(utf8.encode(jsonEncode([entry])), 200);
        }
        if (request.url.path.endsWith('SHA256SUMS.txt')) {
          final digest = sha256.convert(utf8.encode('new package'));
          return http.Response('$digest  open-remote-macos-arm64.zip\n', 200);
        }
        return http.Response('new package', 200);
      }),
      installer: installer,
    );
    addTearDown(updates.dispose);
    await updates.check();
    await updates.download();
    expect(updates.canInstall, isTrue);
    entry['yanked'] = true;
    await updates.check();
    await updates.install(() async {});
    expect(updates.canInstall, isFalse);
    expect(updates.release, isNull);
    expect(installer.restarts, 0);
  });

  test('chooses the newest compatible stable release by version', () async {
    final updates = updater(
      MockClient((request) async {
        expect(request.url.host, 'raw.githubusercontent.com');
        expect(
          request.url.path,
          '/pepedd864/open-remote-releases/master/.github/update-feed.json',
        );
        final entries = [
          release('v0.1.2'),
          release('v0.1.10'),
          release('v0.2.0', preview: true),
          release('v0.3.0', draft: true),
          release('v0.4.0', asset: 'open-remote-windows-x64.zip'),
        ];
        return http.Response.bytes(utf8.encode(jsonEncode(entries)), 200);
      }),
    );
    addTearDown(updates.dispose);
    await updates.check();
    expect(updates.status, UpdateStatus.available);
    expect(updates.release?.tag, 'v0.1.10');
    expect(updates.release?.notes, '更新记录');
  });

  test('preview builds see the prerelease channel', () async {
    final updates = updater(
      MockClient(
        (_) async => http.Response.bytes(
          utf8.encode(
            jsonEncode([release('v0.1.1'), release('v0.2.0', preview: true)]),
          ),
          200,
        ),
      ),
      previews: true,
    );
    addTearDown(updates.dispose);
    await updates.check();
    expect(updates.release?.tag, 'v0.2.0');
  });

  test('coalesces simultaneous checks and reports lookup failures', () async {
    var requests = 0;
    final updates = updater(
      MockClient((_) async {
        requests++;
        return http.Response('', 503);
      }),
    );
    addTearDown(updates.dispose);
    await Future.wait([updates.check(), updates.check()]);
    expect(requests, 1);
    expect(updates.status, UpdateStatus.unavailable);
    expect(updates.release, isNull);
  });

  test(
    'iOS checks feed without iOS asset and opens GitHub instead of downloading',
    () async {
      var assetRequests = 0;
      Uri? openedUri;
      final updates = updater(
        MockClient((request) async {
          if (request.url.path.endsWith('update-feed.json')) {
            return http.Response.bytes(
              utf8.encode(
                jsonEncode([
                  release(
                    'v0.1.2',
                    asset: 'open-remote-android.apk',
                    body: 'iOS release notes',
                  ),
                  release(
                    'v0.2.0',
                    asset: null,
                    body: 'Latest tag without assets',
                  ),
                ]),
              ),
              200,
            );
          }
          assetRequests++;
          throw StateError('iOS must never download release assets');
        }),
        platform: TargetPlatform.iOS,
        openExternalUrl: (uri) async {
          openedUri = uri;
          return true;
        },
      );
      addTearDown(updates.dispose);

      expect(updates.supported, isTrue);
      expect(updates.isIOS, isTrue);
      expect(updates.canDownload, isFalse);
      expect(updates.supportsRemoteInstall, isFalse);

      await updates.check();
      expect(updates.status, UpdateStatus.externalAvailable);
      expect(updates.release?.tag, 'v0.2.0');
      expect(updates.release?.notes, 'Latest tag without assets');
      expect(
        updates.releasePageUri,
        Uri.https(
          'github.com',
          '/pepedd864/open-remote-releases/releases/tag/v0.2.0',
        ),
      );

      await updates.download();
      expect(updates.transfer, UpdateTransfer.idle);
      expect(updates.downloadPercent, isNull);
      expect(assetRequests, 0);

      expect(await updates.openReleasePage(), isTrue);
      expect(
        openedUri,
        Uri.https(
          'github.com',
          '/pepedd864/open-remote-releases/releases/tag/v0.2.0',
        ),
      );
    },
  );

  test('iOS reports current when no newer tag exists', () async {
    final updates = updater(
      MockClient((request) async {
        expect(request.url.path.endsWith('update-feed.json'), isTrue);
        return http.Response.bytes(
          utf8.encode(jsonEncode([release('v0.1.1', asset: null)])),
          200,
        );
      }),
      platform: TargetPlatform.iOS,
      installedVersion: '0.1.1',
    );
    addTearDown(updates.dispose);

    await updates.check();
    expect(updates.status, UpdateStatus.current);
    expect(updates.release, isNull);
    expect(updates.releasePageUri, isNull);
  });

  test('downloads from 0 through redirect, verifies checksum, and hands off on restart', () async {
    final root = await Directory.systemTemp.createTemp('release-update-test-');
    addTearDown(() => root.delete(recursive: true));
    final installer = _TestInstaller(TargetPlatform.macOS, root);
    const asset = 'open-remote-macos-arm64.zip';
    final checksum = sha256.convert(utf8.encode('new package'));
    final updates = updater(
      MockClient((request) async {
        if (request.url.path.endsWith('update-feed.json')) {
          return http.Response.bytes(
            utf8.encode(jsonEncode([release('v0.1.2')])),
            200,
          );
        }
        if (request.url.path.endsWith('SHA256SUMS.txt')) {
          return http.Response('$checksum  $asset\n', 200);
        }
        if (request.url.host == 'github.com') {
          expect(request.followRedirects, isFalse);
          expect(request.headers['Range'], isNull);
          return http.Response(
            '',
            302,
            headers: {
              'location': 'https://release-assets.githubusercontent.com/$asset',
            },
          );
        }
        expect(request.url.host, 'release-assets.githubusercontent.com');
        expect(request.headers['Range'], isNull);
        return http.Response('new package', 200, headers: {'etag': '"etag-0"'});
      }),
      installer: installer,
    );
    addTearDown(updates.dispose);
    await updates.check();
    await updates.download();
    expect(updates.transfer, UpdateTransfer.ready);
    expect(updates.downloadPercent, 100);
    expect(installer.preparations, 1);
    expect(
      await File('${installer.cacheDir.path}/$asset.part').exists(),
      isFalse,
    );
    expect(
      await File('${installer.cacheDir.path}/$asset.part.json').exists(),
      isFalse,
    );
    expect(await File('${installer.cacheDir.path}/$asset').exists(), isTrue);
    var quitting = false;
    await updates.install(() async => quitting = true);
    expect(installer.restarts, 1);
    expect(quitting, isTrue);
  });

  test('resumes with 206 after mid-stream disconnect, preserves Range across 302, never regresses progress', () async {
    final root = await Directory.systemTemp.createTemp('release-resume-206-');
    addTearDown(() => root.delete(recursive: true));
    const payload = '0123456789abcdefghij'; // 20 bytes
    const asset = 'open-remote-macos-arm64.zip';
    final bytes = utf8.encode(payload);
    final checksum = sha256.convert(bytes).toString();
    final installer = _TestInstaller(
      TargetPlatform.macOS,
      root,
      expectedPayload: payload,
    );
    final delays = <Duration>[];
    final seenRangesOnGithub = <String?>[];
    final seenRangesOnCdn = <String?>[];
    final seenIfRangeOnCdn = <String?>[];
    var cdnAttempt = 0;

    final updates = updater(
      MockClient.streaming((request, _) async {
        if (request.url.path.endsWith('update-feed.json')) {
          return _streamedBytes(
            utf8.encode(jsonEncode([release('v0.1.2')])),
            200,
          );
        }
        if (request.url.path.endsWith('SHA256SUMS.txt')) {
          return _streamedBytes(utf8.encode('$checksum  $asset\n'), 200);
        }
        if (request.url.host == 'github.com') {
          seenRangesOnGithub.add(request.headers['Range']);
          return http.StreamedResponse(
            const Stream.empty(),
            302,
            headers: {
              'location': 'https://objects.githubusercontent.com/$asset',
            },
          );
        }
        expect(request.url.host, 'objects.githubusercontent.com');
        seenRangesOnCdn.add(request.headers['Range']);
        seenIfRangeOnCdn.add(request.headers['If-Range']);
        cdnAttempt++;
        if (cdnAttempt == 1) {
          return _failingStream(
            bytes.sublist(0, 8),
            200,
            contentLength: bytes.length,
            headers: {
              'etag': '"v1-etag"',
              'last-modified': 'Sun, 13 Dec 2026 10:00:00 GMT',
            },
            error: const SocketException('connection dropped'),
          );
        }
        if (cdnAttempt == 2) {
          expect(request.headers['Range'], 'bytes=8-');
          expect(request.headers['If-Range'], '"v1-etag"');
          return _failingStream(
            bytes.sublist(8, 14),
            206,
            contentLength: bytes.length - 8,
            headers: {
              'content-range': 'bytes 8-${bytes.length - 1}/${bytes.length}',
              'etag': '"v1-etag"',
            },
            // Drop cleanly before completing expected length (premature EOF).
          );
        }
        expect(request.headers['Range'], 'bytes=14-');
        expect(request.headers['If-Range'], '"v1-etag"');
        return _streamedBytes(
          bytes.sublist(14),
          206,
          headers: {
            'content-range': 'bytes 14-${bytes.length - 1}/${bytes.length}',
            'etag': '"v1-etag"',
          },
        );
      }),
      installer: installer,
      retryDelay: (d) async => delays.add(d),
    );
    addTearDown(updates.dispose);

    final percents = <int>[];
    updates.addListener(() {
      final p = updates.downloadPercent;
      if (p != null && (percents.isEmpty || percents.last != p)) {
        percents.add(p);
      }
    });

    await updates.check();
    await updates.download();

    expect(updates.transfer, UpdateTransfer.ready);
    expect(updates.downloadPercent, 100);
    expect(installer.preparations, 1);
    expect(delays, [const Duration(seconds: 1), const Duration(seconds: 2)]);
    expect(seenRangesOnGithub, [null, 'bytes=8-', 'bytes=14-']);
    expect(seenRangesOnCdn, [null, 'bytes=8-', 'bytes=14-']);
    expect(seenIfRangeOnCdn, [null, '"v1-etag"', '"v1-etag"']);
    // Progress must start from received bytes and never decrease.
    expect(percents, isNotEmpty);
    for (var i = 1; i < percents.length; i++) {
      expect(percents[i], greaterThanOrEqualTo(percents[i - 1]));
    }
    expect(percents.last, 100);
  });

  test('retries up to 5 times with 1/2/4/8/16s backoff and preserves .part + metadata on failure', () async {
    final root = await Directory.systemTemp.createTemp('release-backoff-');
    addTearDown(() => root.delete(recursive: true));
    const payload = '0123456789abcdefghij';
    const asset = 'open-remote-macos-arm64.zip';
    final bytes = utf8.encode(payload);
    final checksum = sha256.convert(bytes).toString();
    final installer = _TestInstaller(
      TargetPlatform.macOS,
      root,
      expectedPayload: payload,
    );
    final delays = <Duration>[];
    var attempts = 0;

    final updates = updater(
      MockClient.streaming((request, _) async {
        if (request.url.path.endsWith('update-feed.json')) {
          return _streamedBytes(
            utf8.encode(jsonEncode([release('v0.1.2')])),
            200,
          );
        }
        if (request.url.path.endsWith('SHA256SUMS.txt')) {
          return _streamedBytes(utf8.encode('$checksum  $asset\n'), 200);
        }
        attempts++;
        if (attempts == 1) {
          return _failingStream(
            bytes.sublist(0, 6),
            200,
            contentLength: bytes.length,
            headers: {'last-modified': 'Sun, 13 Dec 2026 11:00:00 GMT'},
            error: const SocketException('network lost'),
          );
        }
        expect(request.headers['Range'], 'bytes=6-');
        expect(request.headers['If-Range'], 'Sun, 13 Dec 2026 11:00:00 GMT');
        throw const SocketException('still offline');
      }),
      installer: installer,
      retryDelay: (d) async => delays.add(d),
    );
    addTearDown(updates.dispose);

    await updates.check();
    await updates.download();

    expect(updates.transfer, UpdateTransfer.failed);
    expect(updates.transferError, 'update_download_failed');
    expect(attempts, 6); // 1 initial + 5 retries
    expect(delays, const [
      Duration(seconds: 1),
      Duration(seconds: 2),
      Duration(seconds: 4),
      Duration(seconds: 8),
      Duration(seconds: 16),
    ]);
    // .part and metadata JSON MUST be preserved on failure.
    final part = File('${installer.cacheDir.path}/$asset.part');
    final meta = File('${installer.cacheDir.path}/$asset.part.json');
    expect(await part.exists(), isTrue);
    expect(await part.readAsBytes(), bytes.sublist(0, 6));
    expect(await meta.exists(), isTrue);
    final decoded =
        jsonDecode(await meta.readAsString()) as Map<String, dynamic>;
    expect(decoded['tag'], 'v0.1.2');
    expect(decoded['asset'], asset);
    expect(decoded['totalBytes'], bytes.length);
    expect(decoded['lastModified'], 'Sun, 13 Dec 2026 11:00:00 GMT');
    expect(decoded['sha256'], checksum);
  });

  test(
    'truncates and rewrites from 0 when server ignores Range and returns 200',
    () async {
      final root = await Directory.systemTemp.createTemp('release-200-ignore-');
      addTearDown(() => root.delete(recursive: true));
      const payload = '0123456789abcdefghij';
      const asset = 'open-remote-macos-arm64.zip';
      final bytes = utf8.encode(payload);
      final checksum = sha256.convert(bytes).toString();
      final installer = _TestInstaller(
        TargetPlatform.macOS,
        root,
        expectedPayload: payload,
      );
      var attempt = 0;

      final updates = updater(
        MockClient.streaming((request, _) async {
          if (request.url.path.endsWith('update-feed.json')) {
            return _streamedBytes(
              utf8.encode(jsonEncode([release('v0.1.2')])),
              200,
            );
          }
          if (request.url.path.endsWith('SHA256SUMS.txt')) {
            return _streamedBytes(utf8.encode('$checksum  $asset\n'), 200);
          }
          attempt++;
          if (attempt == 1) {
            return _failingStream(
              bytes.sublist(0, 10),
              200,
              contentLength: bytes.length,
              headers: {'etag': '"same-etag"'},
              error: const SocketException('drop'),
            );
          }
          expect(request.headers['Range'], 'bytes=10-');
          // Server ignores Range and replies 200 with full body.
          return _streamedBytes(bytes, 200, headers: {'etag': '"same-etag"'});
        }),
        installer: installer,
      );
      addTearDown(updates.dispose);

      final percents = <int>[];
      updates.addListener(() {
        final p = updates.downloadPercent;
        if (p != null && (percents.isEmpty || percents.last != p)) {
          percents.add(p);
        }
      });

      await updates.check();
      await updates.download();

      expect(updates.transfer, UpdateTransfer.ready);
      expect(installer.preparations, 1);
      expect(percents, isNotEmpty);
      for (var i = 1; i < percents.length; i++) {
        expect(percents[i], greaterThanOrEqualTo(percents[i - 1]));
      }
      expect(percents.last, 100);
    },
  );

  test('treats HTTP 416 on complete .part as finished and proceeds directly to SHA256 verification', () async {
    final root = await Directory.systemTemp.createTemp('release-416-');
    addTearDown(() => root.delete(recursive: true));
    const payload = 'complete cached payload';
    const asset = 'open-remote-macos-arm64.zip';
    final bytes = utf8.encode(payload);
    final checksum = sha256.convert(bytes).toString();
    final installer = _TestInstaller(
      TargetPlatform.macOS,
      root,
      expectedPayload: payload,
    );
    await installer.cacheDir.create(recursive: true);
    await File('${installer.cacheDir.path}/$asset.part').writeAsBytes(bytes);
    await File('${installer.cacheDir.path}/$asset.part.json').writeAsString(
      jsonEncode({
        'tag': 'v0.1.2',
        'asset': asset,
        'totalBytes': bytes.length,
        'etag': '"full-etag"',
        'lastModified': null,
        'sha256': checksum,
      }),
    );

    var saw416Range = false;
    final updates = updater(
      MockClient.streaming((request, _) async {
        if (request.url.path.endsWith('update-feed.json')) {
          return _streamedBytes(
            utf8.encode(jsonEncode([release('v0.1.2')])),
            200,
          );
        }
        if (request.url.path.endsWith('SHA256SUMS.txt')) {
          return _streamedBytes(utf8.encode('$checksum  $asset\n'), 200);
        }
        expect(request.headers['Range'], 'bytes=${bytes.length}-');
        expect(request.headers['If-Range'], '"full-etag"');
        saw416Range = true;
        return http.StreamedResponse(
          const Stream.empty(),
          416,
          headers: {'content-range': 'bytes */${bytes.length}'},
        );
      }),
      installer: installer,
    );
    addTearDown(updates.dispose);

    await updates.check();
    await updates.download();

    expect(saw416Range, isTrue);
    expect(updates.transfer, UpdateTransfer.ready);
    expect(updates.downloadPercent, 100);
    expect(installer.preparations, 1);
    expect(
      await File('${installer.cacheDir.path}/$asset.part').exists(),
      isFalse,
    );
    expect(
      await File('${installer.cacheDir.path}/$asset.part.json').exists(),
      isFalse,
    );
  });

  test('handles ETag change (If-Range mismatch) by replacing .part from 200 response', () async {
    final root = await Directory.systemTemp.createTemp('release-etag-change-');
    addTearDown(() => root.delete(recursive: true));
    const oldPrefix = 'OLD_STALE_PREFIX';
    const newPayload = 'FRESH_NEW_PAYLOAD_V2';
    const asset = 'open-remote-macos-arm64.zip';
    final newBytes = utf8.encode(newPayload);
    final checksum = sha256.convert(newBytes).toString();
    final installer = _TestInstaller(
      TargetPlatform.macOS,
      root,
      expectedPayload: newPayload,
    );
    var attempt = 0;

    final updates = updater(
      MockClient.streaming((request, _) async {
        if (request.url.path.endsWith('update-feed.json')) {
          return _streamedBytes(
            utf8.encode(jsonEncode([release('v0.1.2')])),
            200,
          );
        }
        if (request.url.path.endsWith('SHA256SUMS.txt')) {
          return _streamedBytes(utf8.encode('$checksum  $asset\n'), 200);
        }
        attempt++;
        if (attempt == 1) {
          return _failingStream(
            utf8.encode(oldPrefix).sublist(0, 6),
            200,
            contentLength: oldPrefix.length,
            headers: {'etag': '"etag-v1"'},
            error: const SocketException('drop'),
          );
        }
        expect(request.headers['Range'], 'bytes=6-');
        expect(request.headers['If-Range'], '"etag-v1"');
        // Server ETag is now "etag-v2" -> If-Range does not match -> 200 full body.
        return _streamedBytes(newBytes, 200, headers: {'etag': '"etag-v2"'});
      }),
      installer: installer,
    );
    addTearDown(updates.dispose);

    await updates.check();
    await updates.download();

    expect(attempt, 2);
    expect(updates.transfer, UpdateTransfer.ready);
    expect(installer.preparations, 1);
  });

  test('rejects a package whose checksum does not match and deletes .part + metadata so next retry restarts from 0', () async {
    final root = await Directory.systemTemp.createTemp(
      'release-checksum-test-',
    );
    addTearDown(() => root.delete(recursive: true));
    final installer = _TestInstaller(TargetPlatform.macOS, root);
    const asset = 'open-remote-macos-arm64.zip';
    final goodBytes = utf8.encode('new package');
    final checksum = sha256.convert(goodBytes).toString();
    var assetDownloads = 0;

    final updates = updater(
      MockClient((request) async {
        if (request.url.path.endsWith('update-feed.json')) {
          return http.Response.bytes(
            utf8.encode(jsonEncode([release('v0.1.2')])),
            200,
          );
        }
        if (request.url.path.endsWith('SHA256SUMS.txt')) {
          return http.Response('$checksum  $asset\n', 200);
        }
        assetDownloads++;
        if (assetDownloads == 1) {
          return http.Response('bad package', 200, headers: {'etag': '"bad"'});
        }
        expect(request.headers['Range'], isNull);
        return http.Response('new package', 200, headers: {'etag': '"good"'});
      }),
      installer: installer,
    );
    addTearDown(updates.dispose);

    await updates.check();
    await updates.download();
    expect(updates.transfer, UpdateTransfer.failed);
    expect(updates.transferError, 'update_download_failed');
    expect(updates.canInstall, isFalse);
    expect(installer.preparations, 0);
    expect(await root.list().toList(), isEmpty);

    // Next retry must start from byte 0 (no Range header) and succeed.
    await updates.download();
    expect(updates.transfer, UpdateTransfer.ready);
    expect(installer.preparations, 1);
  });

  test('deletes stale .part and metadata when release tag changes', () async {
    final root = await Directory.systemTemp.createTemp('release-tag-change-');
    addTearDown(() => root.delete(recursive: true));
    const asset = 'open-remote-macos-arm64.zip';
    const v3Payload = 'payload for v0.1.3';
    final v3Bytes = utf8.encode(v3Payload);
    final v3Checksum = sha256.convert(v3Bytes).toString();
    final installer = _TestInstaller(
      TargetPlatform.macOS,
      root,
      expectedPayload: v3Payload,
      expectedVersion: '0.1.3',
    );
    await installer.cacheDir.create(recursive: true);
    final partFile = File('${installer.cacheDir.path}/$asset.part');
    final metaFile = File('${installer.cacheDir.path}/$asset.part.json');
    await partFile.writeAsString('partial v0.1.2');
    await metaFile.writeAsString(
      jsonEncode({
        'tag': 'v0.1.2',
        'asset': asset,
        'totalBytes': 100,
        'etag': '"v012"',
        'lastModified': null,
        'sha256': sha256.convert(utf8.encode('old')).toString(),
      }),
    );

    final updates = updater(
      MockClient((request) async {
        if (request.url.path.endsWith('update-feed.json')) {
          return http.Response.bytes(
            utf8.encode(jsonEncode([release('v0.1.3')])),
            200,
          );
        }
        if (request.url.path.endsWith('SHA256SUMS.txt')) {
          return http.Response('$v3Checksum  $asset\n', 200);
        }
        expect(request.headers['Range'], isNull);
        expect(request.headers['If-Range'], isNull);
        return http.Response(v3Payload, 200);
      }),
      installer: installer,
    );
    addTearDown(updates.dispose);

    await updates.check();
    expect(updates.release?.tag, 'v0.1.3');
    // Stale v0.1.2 .part and metadata cleaned immediately on tag change.
    expect(await partFile.exists(), isFalse);
    expect(await metaFile.exists(), isFalse);

    await updates.download();
    expect(updates.transfer, UpdateTransfer.ready);
    expect(installer.preparations, 1);
  });

  test(
    'resumes existing .part across app restart (new controller instance)',
    () async {
      final root = await Directory.systemTemp.createTemp('release-restart-');
      addTearDown(() => root.delete(recursive: true));
      const payload = '0123456789abcdefghij'; // 20 bytes
      const asset = 'open-remote-windows-x64.zip';
      final bytes = utf8.encode(payload);
      final checksum = sha256.convert(bytes).toString();
      final installer1 = _TestInstaller(
        TargetPlatform.windows,
        root,
        expectedPayload: payload,
      );

      // Session 1: downloads first 10 bytes, then fails (all retries offline), and disposes (app exits).
      var session1Calls = 0;
      final first = updater(
        MockClient.streaming((request, _) async {
          if (request.url.path.endsWith('update-feed.json')) {
            return _streamedBytes(
              utf8.encode(jsonEncode([release('v0.1.2', asset: asset)])),
              200,
            );
          }
          if (request.url.path.endsWith('SHA256SUMS.txt')) {
            return _streamedBytes(utf8.encode('$checksum  $asset\n'), 200);
          }
          session1Calls++;
          if (session1Calls == 1) {
            return _failingStream(
              bytes.sublist(0, 10),
              200,
              contentLength: bytes.length,
              headers: {'etag': '"win-etag"'},
              error: const SocketException('disconnected'),
            );
          }
          throw const SocketException('offline');
        }),
        platform: TargetPlatform.windows,
        installer: installer1,
      );
      await first.check();
      await first.download();
      expect(first.transfer, UpdateTransfer.failed);
      first.dispose(); // Simulates exiting the app!

      // Verify .part and metadata survived dispose().
      expect(
        await File('${installer1.cacheDir.path}/$asset.part').readAsBytes(),
        bytes.sublist(0, 10),
      );
      expect(
        await File('${installer1.cacheDir.path}/$asset.part.json').exists(),
        isTrue,
      );

      // Session 2: brand new controller reads .part & metadata and resumes from byte 10.
      final installer2 = _TestInstaller(
        TargetPlatform.windows,
        root,
        expectedPayload: payload,
      );
      final percents = <int>[];
      String? resumedRange;
      String? resumedIfRange;
      final second = updater(
        MockClient.streaming((request, _) async {
          if (request.url.path.endsWith('update-feed.json')) {
            return _streamedBytes(
              utf8.encode(jsonEncode([release('v0.1.2', asset: asset)])),
              200,
            );
          }
          if (request.url.path.endsWith('SHA256SUMS.txt')) {
            return _streamedBytes(utf8.encode('$checksum  $asset\n'), 200);
          }
          resumedRange = request.headers['Range'];
          resumedIfRange = request.headers['If-Range'];
          return _streamedBytes(
            bytes.sublist(10),
            206,
            headers: {
              'content-range': 'bytes 10-${bytes.length - 1}/${bytes.length}',
              'etag': '"win-etag"',
            },
          );
        }),
        platform: TargetPlatform.windows,
        installer: installer2,
      );
      addTearDown(second.dispose);
      second.addListener(() {
        final p = second.downloadPercent;
        if (p != null && (percents.isEmpty || percents.last != p)) {
          percents.add(p);
        }
      });

      await second.check();
      await second.download();

      expect(resumedRange, 'bytes=10-');
      expect(resumedIfRange, '"win-etag"');
      expect(second.transfer, UpdateTransfer.ready);
      expect(installer2.preparations, 1);
      // Progress starts at 50% (10/20) and reaches 100%, never starting at 0.
      expect(percents.first, 50);
      expect(percents.last, 100);
    },
  );

  test('Android removes an APK cached under its old name', () async {
    final root = await Directory.systemTemp.createTemp('release-old-apk-');
    addTearDown(() => root.delete(recursive: true));
    final installer = _TestInstaller(TargetPlatform.android, root);
    await installer.cacheDir.create(recursive: true);
    for (final suffix in const ['', '.part', '.part.json']) {
      await File(
        '${installer.cacheDir.path}/open-remote-android-preview.apk$suffix',
      ).writeAsString('old');
    }
    final updates = updater(
      MockClient((_) async => http.Response('[]', 200)),
      platform: TargetPlatform.android,
      installer: installer,
    );
    addTearDown(updates.dispose);
    await updates.check();
    expect(updates.status, UpdateStatus.current);
    expect(await installer.cacheDir.exists(), isFalse);
  });

  test(
    'Android retries system installation without downloading twice',
    () async {
      final root = await Directory.systemTemp.createTemp('release-apk-test-');
      addTearDown(() => root.delete(recursive: true));
      final installer = _TestInstaller(TargetPlatform.android, root);
      const asset = 'open-remote-android.apk';
      final checksum = sha256.convert(utf8.encode('new package'));
      var downloads = 0;
      final updates = updater(
        MockClient((request) async {
          if (request.url.path.endsWith('update-feed.json')) {
            return http.Response.bytes(
              utf8.encode(jsonEncode([release('v0.1.2', asset: asset)])),
              200,
            );
          }
          if (request.url.path.endsWith('SHA256SUMS.txt')) {
            return http.Response('$checksum  $asset\n', 200);
          }
          downloads++;
          return http.Response('new package', 200);
        }),
        platform: TargetPlatform.android,
        installer: installer,
      );
      addTearDown(updates.dispose);
      await updates.check();
      await updates.download();
      expect(updates.transfer, UpdateTransfer.permission);
      await updates.install(() async {});
      expect(updates.transfer, UpdateTransfer.confirmation);
      expect(installer.androidPrompts, 2);
      expect(downloads, 1);
    },
  );

  test('rejects 206 response with mismatched Content-Range start or total without corrupting .part', () async {
    final root = await Directory.systemTemp.createTemp('release-bad-206-');
    addTearDown(() => root.delete(recursive: true));
    const payload = '0123456789abcdefghij';
    const asset = 'open-remote-macos-arm64.zip';
    final bytes = utf8.encode(payload);
    final checksum = sha256.convert(bytes).toString();
    final installer = _TestInstaller(
      TargetPlatform.macOS,
      root,
      expectedPayload: payload,
    );
    await installer.cacheDir.create(recursive: true);
    final part = File('${installer.cacheDir.path}/$asset.part');
    final meta = File('${installer.cacheDir.path}/$asset.part.json');
    await part.writeAsBytes(bytes.sublist(0, 8));
    await meta.writeAsString(
      jsonEncode({
        'tag': 'v0.1.2',
        'asset': asset,
        'totalBytes': bytes.length,
        'etag': '"e1"',
        'lastModified': null,
        'sha256': checksum,
      }),
    );

    final updates = updater(
      MockClient.streaming((request, _) async {
        if (request.url.path.endsWith('update-feed.json')) {
          return _streamedBytes(
            utf8.encode(jsonEncode([release('v0.1.2')])),
            200,
          );
        }
        if (request.url.path.endsWith('SHA256SUMS.txt')) {
          return _streamedBytes(utf8.encode('$checksum  $asset\n'), 200);
        }
        // Wrong start offset (bytes 4-19/20 instead of bytes 8-19/20).
        return _streamedBytes(
          bytes.sublist(4),
          206,
          headers: {
            'content-range': 'bytes 4-${bytes.length - 1}/${bytes.length}',
            'etag': '"e1"',
          },
        );
      }),
      installer: installer,
    );
    addTearDown(updates.dispose);

    await updates.check();
    await updates.download();

    expect(updates.transfer, UpdateTransfer.failed);
    expect(installer.preparations, 0);
    // Original partial bytes were not corrupted by appending the bad range.
    expect(await part.readAsBytes(), bytes.sublist(0, 8));
  });

  test('falls back to Last-Modified for If-Range when ETag is weak and keeps .part on dispose/cancel', () async {
    final root = await Directory.systemTemp.createTemp('release-cancel-');
    addTearDown(() => root.delete(recursive: true));
    const payload = '0123456789abcdefghij';
    const asset = 'open-remote-macos-arm64.zip';
    final bytes = utf8.encode(payload);
    final checksum = sha256.convert(bytes).toString();
    final installer = _TestInstaller(
      TargetPlatform.macOS,
      root,
      expectedPayload: payload,
    );

    final firstChunkWritten = Completer<void>();
    final controller = StreamController<List<int>>();
    final first = updater(
      MockClient.streaming((request, _) async {
        if (request.url.path.endsWith('update-feed.json')) {
          return _streamedBytes(
            utf8.encode(jsonEncode([release('v0.1.2')])),
            200,
          );
        }
        if (request.url.path.endsWith('SHA256SUMS.txt')) {
          return _streamedBytes(utf8.encode('$checksum  $asset\n'), 200);
        }
        scheduleMicrotask(() {
          controller.add(bytes.sublist(0, 5));
          firstChunkWritten.complete();
        });
        return http.StreamedResponse(
          controller.stream,
          200,
          contentLength: bytes.length,
          headers: {
            'etag': 'W/"weak-tag"',
            'last-modified': 'Sun, 13 Dec 2026 12:34:56 GMT',
          },
        );
      }),
      installer: installer,
    );

    await first.check();
    final pendingDownload = first.download();
    await firstChunkWritten.future;
    await Future<void>.delayed(const Duration(milliseconds: 20));
    first.dispose();
    controller.add(bytes.sublist(5, 8));
    await controller.close();
    await pendingDownload;

    final part = File('${installer.cacheDir.path}/$asset.part');
    final meta = File('${installer.cacheDir.path}/$asset.part.json');
    expect(await part.exists(), isTrue);
    expect(await part.readAsBytes(), bytes.sublist(0, 5));
    expect(await meta.exists(), isTrue);

    String? seenIfRange;
    final second = updater(
      MockClient.streaming((request, _) async {
        if (request.url.path.endsWith('update-feed.json')) {
          return _streamedBytes(
            utf8.encode(jsonEncode([release('v0.1.2')])),
            200,
          );
        }
        if (request.url.path.endsWith('SHA256SUMS.txt')) {
          return _streamedBytes(utf8.encode('$checksum  $asset\n'), 200);
        }
        expect(request.headers['Range'], 'bytes=5-');
        seenIfRange = request.headers['If-Range'];
        return _streamedBytes(
          bytes.sublist(5),
          206,
          headers: {
            'content-range': 'bytes 5-${bytes.length - 1}/${bytes.length}',
            'last-modified': 'Sun, 13 Dec 2026 12:34:56 GMT',
          },
        );
      }),
      installer: installer,
    );
    addTearDown(second.dispose);

    await second.check();
    await second.download();
    expect(seenIfRange, 'Sun, 13 Dec 2026 12:34:56 GMT');
    expect(second.transfer, UpdateTransfer.ready);
    expect(installer.preparations, 1);
  });

  group('Linux .deb updates', () {
    test(
      'selects open-remote-linux-x64.deb on x86_64 .deb install and ignores server tarballs',
      () async {
        final updates = updater(
          MockClient((request) async {
            expect(request.url.path.endsWith('update-feed.json'), isTrue);
            final entries = [
              release(
                'v0.2.0',
                asset: 'open-remote-server-linux-amd64.tar.gz',
                body: 'Server only',
              ),
              release(
                'v0.2.1',
                asset: 'open-remote-linux-x64.deb',
                body: 'Linux desktop deb',
              ),
              release(
                'v0.2.2',
                asset: 'open-remote-macos-arm64.zip',
                body: 'macOS only',
              ),
            ];
            return http.Response.bytes(utf8.encode(jsonEncode(entries)), 200);
          }),
          platform: TargetPlatform.linux,
          installedVersion: '0.1.9',
          installer: ReleaseInstaller(
            TargetPlatform.linux,
            linuxArchitectureOverride: 'x86_64',
            resolveExecutablePath: () async =>
                ReleaseInstaller.linuxInstalledExecutable,
            runProcess: (executable, arguments) async {
              expect(executable, 'dpkg');
              expect(arguments, ['-s', 'openremote-desktop']);
              return ProcessResult(
                0,
                0,
                'Package: openremote-desktop\nStatus: install ok installed\nVersion: 0.1.9\n',
                '',
              );
            },
          ),
        );
        addTearDown(updates.dispose);

        expect(updates.supported, isTrue);
        expect(updates.isLinux, isTrue);
        await updates.check();
        expect(updates.canDownload, isTrue);
        expect(updates.supportsRemoteInstall, isFalse);
        expect(updates.status, UpdateStatus.available);
        expect(updates.release?.tag, 'v0.2.1');
        expect(updates.release?.notes, 'Linux desktop deb');
      },
    );

    test(
      'non-x86_64 Linux shows external release page and never downloads assets',
      () async {
        var assetRequests = 0;
        Uri? openedUri;
        final updates = updater(
          MockClient((request) async {
            if (request.url.path.endsWith('update-feed.json')) {
              return http.Response.bytes(
                utf8.encode(
                  jsonEncode([
                    release(
                      'v0.2.1',
                      asset: 'open-remote-linux-x64.deb',
                      body: 'New version for Linux',
                    ),
                  ]),
                ),
                200,
              );
            }
            assetRequests++;
            throw StateError('Non-x86_64 Linux must not download x64 deb');
          }),
          platform: TargetPlatform.linux,
          installedVersion: '0.1.9',
          installer: ReleaseInstaller(
            TargetPlatform.linux,
            runProcess: (executable, arguments) async {
              expect(executable, 'uname');
              expect(arguments, ['-m']);
              return ProcessResult(0, 0, 'aarch64\n', '');
            },
            resolveExecutablePath: () async =>
                ReleaseInstaller.linuxInstalledExecutable,
          ),
          openExternalUrl: (uri) async {
            openedUri = uri;
            return true;
          },
        );
        addTearDown(updates.dispose);

        await updates.check();
        expect(updates.supported, isTrue);
        expect(updates.canDownload, isFalse);
        expect(updates.status, UpdateStatus.externalAvailable);
        expect(updates.release?.tag, 'v0.2.1');

        await updates.download();
        expect(assetRequests, 0);
        expect(updates.transfer, UpdateTransfer.idle);

        expect(await updates.openReleasePage(), isTrue);
        expect(
          openedUri,
          Uri.https(
            'github.com',
            '/pepedd864/open-remote-releases/releases/tag/v0.2.1',
          ),
        );
      },
    );

    test(
      'Linux x86_64 running from tarball or source only points to release page',
      () async {
        for (final path in [
          '/sandbox/unpacked/OpenRemote',
          '/sandbox/build/linux/x64/release/bundle/OpenRemote',
        ]) {
          var dpkgCalled = false;
          final updates = updater(
            MockClient(
              (_) async => http.Response.bytes(
                utf8.encode(
                  jsonEncode([
                    release('v0.2.1', asset: 'open-remote-linux-x64.deb'),
                  ]),
                ),
                200,
              ),
            ),
            platform: TargetPlatform.linux,
            installedVersion: '0.1.9',
            installer: ReleaseInstaller(
              TargetPlatform.linux,
              linuxArchitectureOverride: 'x86_64',
              resolveExecutablePath: () async => path,
              runProcess: (executable, arguments) async {
                if (executable == 'dpkg') dpkgCalled = true;
                return ProcessResult(
                  0,
                  0,
                  'Status: install ok installed\n',
                  '',
                );
              },
            ),
          );
          addTearDown(updates.dispose);

          await updates.check();
          expect(dpkgCalled, isFalse);
          expect(updates.canDownload, isFalse);
          expect(updates.status, UpdateStatus.externalAvailable);
          expect(updates.release?.tag, 'v0.2.1');
        }
      },
    );

    test(
      'Linux x86_64 at /opt/openremote without installed dpkg record points to release page',
      () async {
        final updates = updater(
          MockClient(
            (_) async => http.Response.bytes(
              utf8.encode(
                jsonEncode([
                  release('v0.2.1', asset: 'open-remote-linux-x64.deb'),
                ]),
              ),
              200,
            ),
          ),
          platform: TargetPlatform.linux,
          installedVersion: '0.1.9',
          installer: ReleaseInstaller(
            TargetPlatform.linux,
            linuxArchitectureOverride: 'x86_64',
            resolveExecutablePath: () async =>
                ReleaseInstaller.linuxInstalledExecutable,
            runProcess: (executable, arguments) async {
              expect(executable, 'dpkg');
              return ProcessResult(1, 1, '', 'package is not installed');
            },
          ),
        );
        addTearDown(updates.dispose);

        await updates.check();
        expect(updates.canDownload, isFalse);
        expect(updates.status, UpdateStatus.externalAvailable);
      },
    );

    test(
      'downloads, validates .deb, runs pkexec apt-get install, relaunches detached worker and exits on success',
      () async {
        final root = await Directory.systemTemp.createTemp('linux-pkexec-ok-');
        addTearDown(() => root.delete(recursive: true));
        final fakeHelper = File('${root.path}/open-remote');
        await fakeHelper.writeAsString('fake-helper');
        const asset = 'open-remote-linux-x64.deb';
        const payload = 'fake-deb-binary-payload';
        final checksum = sha256.convert(utf8.encode(payload)).toString();

        final ranCommands = <(String, List<String>)>[];
        final detachedCommands = <(String, List<String>)>[];
        int? exitCode;
        var preparedToQuit = false;

        final installer = _LinuxTestInstaller(
          root,
          linuxArchitectureOverride: 'x86_64',
          linuxDebInstalledOverride: true,
          resolveExecutablePath: () async =>
              ReleaseInstaller.linuxInstalledExecutable,
          helperExecutable: fakeHelper,
          findExecutable: (name) async => switch (name) {
            'pkexec' => '/usr/bin/pkexec',
            'apt-get' => '/usr/bin/apt-get',
            'xdg-open' => '/usr/bin/xdg-open',
            _ => null,
          },
          runProcess: (executable, arguments) async {
            ranCommands.add((executable, arguments));
            if (executable == 'dpkg-deb') {
              return ProcessResult(
                0,
                0,
                'openremote-desktop\n0.2.0\namd64\n',
                '',
              );
            }
            if (executable == '/usr/bin/pkexec') {
              return ProcessResult(0, 0, 'Setting up openremote-desktop', '');
            }
            if (executable == '/bin/chmod') {
              return ProcessResult(0, 0, '', '');
            }
            throw StateError('Unexpected process: $executable $arguments');
          },
          startDetachedProcess: (executable, arguments) async {
            detachedCommands.add((executable, arguments));
          },
          exitProcess: (code) => exitCode = code,
        );

        final updates = ReleaseUpdates(
          platform: TargetPlatform.linux,
          installer: installer,
          updateBaseUrl: 'http://127.0.0.1:18080',
          installedBuild: () async => PackageInfo(
            appName: 'OpenRemote',
            packageName: 'openremote_app',
            version: '0.1.9',
            buildNumber: '106',
          ),
          client: MockClient((request) async {
            if (request.url.path == '/update-feed.json') {
              return http.Response.bytes(
                utf8.encode(jsonEncode([release('v0.2.0', asset: asset)])),
                200,
              );
            }
            if (request.url.path == '/releases/download/v0.2.0/SHA256SUMS.txt') {
              return http.Response('$checksum  $asset\n', 200);
            }
            if (request.url.path == '/releases/download/v0.2.0/$asset') {
              return http.Response(payload, 200);
            }
            throw StateError('Unexpected URL: ${request.url}');
          }),
          retryDelay: (_) async {},
        );
        addTearDown(updates.dispose);

        await updates.check();
        expect(updates.status, UpdateStatus.available);

        await updates.download();
        expect(updates.transfer, UpdateTransfer.ready);
        expect(updates.canInstall, isTrue);

        await updates.install(() async => preparedToQuit = true);
        expect(preparedToQuit, isTrue);
        expect(exitCode, 0);

        final pkexecCall = ranCommands.firstWhere(
          (c) => c.$1 == '/usr/bin/pkexec',
        );
        expect(pkexecCall.$2.first, '/usr/bin/apt-get');
        expect(pkexecCall.$2, containsAllInOrder(['install', '-y', '--no-install-recommends']));
        expect(pkexecCall.$2.last, endsWith('/$asset'));

        expect(detachedCommands, hasLength(1));
        expect(detachedCommands.single.$1, endsWith('/update-worker'));
        expect(detachedCommands.single.$2.take(3).toList(), [
          'app-update',
          'relaunch',
          ReleaseInstaller.linuxInstalledExecutable,
        ]);
      },
    );

    test(
      'pkexec cancel (126) falls back to opening .deb folder and keeps update ready without hanging',
      () async {
        final root = await Directory.systemTemp.createTemp(
          'linux-pkexec-cancel-',
        );
        addTearDown(() => root.delete(recursive: true));
        const asset = 'open-remote-linux-x64.deb';
        const payload = 'fake-deb-binary-payload';
        final checksum = sha256.convert(utf8.encode(payload)).toString();

        final detachedCommands = <(String, List<String>)>[];
        var exited = false;
        var preparedToQuit = false;

        final installer = _LinuxTestInstaller(
          root,
          linuxArchitectureOverride: 'x86_64',
          linuxDebInstalledOverride: true,
          resolveExecutablePath: () async =>
              ReleaseInstaller.linuxInstalledExecutable,
          findExecutable: (name) async => switch (name) {
            'pkexec' => '/usr/bin/pkexec',
            'apt-get' => '/usr/bin/apt-get',
            'xdg-open' => '/usr/bin/xdg-open',
            _ => null,
          },
          runProcess: (executable, arguments) async {
            if (executable == 'dpkg-deb') {
              return ProcessResult(
                0,
                0,
                'openremote-desktop\n0.2.0\namd64\n',
                '',
              );
            }
            if (executable == '/usr/bin/pkexec') {
              return ProcessResult(0, 126, '', 'Request dismissed');
            }
            throw StateError('Unexpected process: $executable');
          },
          startDetachedProcess: (executable, arguments) async {
            detachedCommands.add((executable, arguments));
          },
          exitProcess: (_) => exited = true,
        );

        final updates = updater(
          MockClient((request) async {
            if (request.url.path.endsWith('update-feed.json')) {
              return http.Response.bytes(
                utf8.encode(jsonEncode([release('v0.2.0', asset: asset)])),
                200,
              );
            }
            if (request.url.path.endsWith('SHA256SUMS.txt')) {
              return http.Response('$checksum  $asset\n', 200);
            }
            return http.Response(payload, 200);
          }),
          platform: TargetPlatform.linux,
          installedVersion: '0.1.9',
          installer: installer,
        );
        addTearDown(updates.dispose);

        await updates.check();
        await updates.download();
        await updates.install(() async => preparedToQuit = true);

        expect(preparedToQuit, isFalse);
        expect(exited, isFalse);
        expect(updates.busy, isFalse);
        expect(updates.canInstall, isTrue);
        expect(updates.transfer, UpdateTransfer.confirmation);
        expect(updates.transferError, 'update_linux_auth_canceled');
        expect(detachedCommands, hasLength(1));
        expect(detachedCommands.single.$1, '/usr/bin/xdg-open');
        expect(detachedCommands.single.$2, [installer.cacheDir.path]);
      },
    );

    test(
      'pkexec exit 127 (no polkit agent) falls back to opening .deb folder and does not hang',
      () async {
        final root = await Directory.systemTemp.createTemp('linux-pkexec-127-');
        addTearDown(() => root.delete(recursive: true));
        const asset = 'open-remote-linux-x64.deb';
        const payload = 'fake-deb-binary-payload';
        final checksum = sha256.convert(utf8.encode(payload)).toString();

        final detachedCommands = <(String, List<String>)>[];
        var exited = false;

        final installer = _LinuxTestInstaller(
          root,
          linuxArchitectureOverride: 'x86_64',
          linuxDebInstalledOverride: true,
          resolveExecutablePath: () async =>
              ReleaseInstaller.linuxInstalledExecutable,
          findExecutable: (name) async => switch (name) {
            'pkexec' => '/usr/bin/pkexec',
            'apt-get' => '/usr/bin/apt-get',
            'xdg-open' => '/usr/bin/xdg-open',
            _ => null,
          },
          runProcess: (executable, arguments) async {
            if (executable == 'dpkg-deb') {
              return ProcessResult(
                0,
                0,
                'openremote-desktop\n0.2.0\namd64\n',
                '',
              );
            }
            if (executable == '/usr/bin/pkexec') {
              return ProcessResult(0, 127, '', 'Not authorized');
            }
            throw StateError('Unexpected process: $executable');
          },
          startDetachedProcess: (executable, arguments) async {
            detachedCommands.add((executable, arguments));
          },
          exitProcess: (_) => exited = true,
        );

        final updates = updater(
          MockClient((request) async {
            if (request.url.path.endsWith('update-feed.json')) {
              return http.Response.bytes(
                utf8.encode(jsonEncode([release('v0.2.0', asset: asset)])),
                200,
              );
            }
            if (request.url.path.endsWith('SHA256SUMS.txt')) {
              return http.Response('$checksum  $asset\n', 200);
            }
            return http.Response(payload, 200);
          }),
          platform: TargetPlatform.linux,
          installedVersion: '0.1.9',
          installer: installer,
        );
        addTearDown(updates.dispose);

        await updates.check();
        await updates.download();
        await updates.install(() async {});

        expect(exited, isFalse);
        expect(updates.busy, isFalse);
        expect(updates.canInstall, isTrue);
        expect(updates.transfer, UpdateTransfer.confirmation);
        expect(updates.transferError, 'update_linux_auth_canceled');
        expect(detachedCommands, hasLength(1));
        expect(detachedCommands.single.$1, '/usr/bin/xdg-open');
        expect(detachedCommands.single.$2, [installer.cacheDir.path]);
      },
    );

    test(
      'missing pkexec falls back to opening .deb folder and reports pkexec missing clearly',
      () async {
        final root = await Directory.systemTemp.createTemp(
          'linux-pkexec-missing-',
        );
        addTearDown(() => root.delete(recursive: true));
        const asset = 'open-remote-linux-x64.deb';
        const payload = 'fake-deb-binary-payload';
        final checksum = sha256.convert(utf8.encode(payload)).toString();

        final detachedCommands = <(String, List<String>)>[];
        var exited = false;

        final installer = _LinuxTestInstaller(
          root,
          linuxArchitectureOverride: 'x86_64',
          linuxDebInstalledOverride: true,
          resolveExecutablePath: () async =>
              ReleaseInstaller.linuxInstalledExecutable,
          findExecutable: (name) async => switch (name) {
            'pkexec' => null,
            'apt-get' => '/usr/bin/apt-get',
            'xdg-open' => '/usr/bin/xdg-open',
            _ => null,
          },
          runProcess: (executable, arguments) async {
            if (executable == 'dpkg-deb') {
              return ProcessResult(
                0,
                0,
                'openremote-desktop\n0.2.0\namd64\n',
                '',
              );
            }
            throw StateError('pkexec must not be invoked when missing');
          },
          startDetachedProcess: (executable, arguments) async {
            detachedCommands.add((executable, arguments));
          },
          exitProcess: (_) => exited = true,
        );

        final updates = updater(
          MockClient((request) async {
            if (request.url.path.endsWith('update-feed.json')) {
              return http.Response.bytes(
                utf8.encode(jsonEncode([release('v0.2.0', asset: asset)])),
                200,
              );
            }
            if (request.url.path.endsWith('SHA256SUMS.txt')) {
              return http.Response('$checksum  $asset\n', 200);
            }
            return http.Response(payload, 200);
          }),
          platform: TargetPlatform.linux,
          installedVersion: '0.1.9',
          installer: installer,
        );
        addTearDown(updates.dispose);

        await updates.check();
        await updates.download();
        await updates.install(() async {});

        expect(exited, isFalse);
        expect(updates.busy, isFalse);
        expect(updates.canInstall, isTrue);
        expect(updates.transfer, UpdateTransfer.confirmation);
        expect(updates.transferError, 'update_linux_pkexec_missing');
        expect(updates.isLinuxPkexecMissing, isTrue);
        expect(detachedCommands, hasLength(1));
        expect(detachedCommands.single.$1, '/usr/bin/xdg-open');
        expect(detachedCommands.single.$2, [installer.cacheDir.path]);
      },
    );

    test(
      'missing pkexec and missing xdg-open reports manual install hint without hanging',
      () async {
        final root = await Directory.systemTemp.createTemp(
          'linux-pkexec-manual-',
        );
        addTearDown(() => root.delete(recursive: true));
        const asset = 'open-remote-linux-x64.deb';
        const payload = 'fake-deb-binary-payload';
        final checksum = sha256.convert(utf8.encode(payload)).toString();

        final installer = _LinuxTestInstaller(
          root,
          linuxArchitectureOverride: 'x86_64',
          linuxDebInstalledOverride: true,
          resolveExecutablePath: () async =>
              ReleaseInstaller.linuxInstalledExecutable,
          findExecutable: (_) async => null,
          runProcess: (executable, arguments) async {
            if (executable == 'dpkg-deb') {
              return ProcessResult(
                0,
                0,
                'openremote-desktop\n0.2.0\namd64\n',
                '',
              );
            }
            throw StateError('Unexpected process: $executable');
          },
        );

        final updates = updater(
          MockClient((request) async {
            if (request.url.path.endsWith('update-feed.json')) {
              return http.Response.bytes(
                utf8.encode(jsonEncode([release('v0.2.0', asset: asset)])),
                200,
              );
            }
            if (request.url.path.endsWith('SHA256SUMS.txt')) {
              return http.Response('$checksum  $asset\n', 200);
            }
            return http.Response(payload, 200);
          }),
          platform: TargetPlatform.linux,
          installedVersion: '0.1.9',
          installer: installer,
        );
        addTearDown(updates.dispose);

        await updates.check();
        await updates.download();
        await updates.install(() async {});

        expect(updates.busy, isFalse);
        expect(updates.canInstall, isTrue);
        expect(updates.transfer, UpdateTransfer.confirmation);
        expect(updates.transferError, 'update_linux_pkexec_missing_manual');
        expect(updates.isLinuxPkexecMissing, isTrue);
        expect(updates.downloadedArchivePath, endsWith('/$asset'));
      },
    );

    test(
      'apt-get failure keeps update installable for retry without quitting',
      () async {
        final root = await Directory.systemTemp.createTemp('linux-apt-fail-');
        addTearDown(() => root.delete(recursive: true));
        const asset = 'open-remote-linux-x64.deb';
        const payload = 'fake-deb-binary-payload';
        final checksum = sha256.convert(utf8.encode(payload)).toString();
        var exited = false;

        final installer = _LinuxTestInstaller(
          root,
          linuxArchitectureOverride: 'x86_64',
          linuxDebInstalledOverride: true,
          resolveExecutablePath: () async =>
              ReleaseInstaller.linuxInstalledExecutable,
          findExecutable: (name) async => switch (name) {
            'pkexec' => '/usr/bin/pkexec',
            'apt-get' => '/usr/bin/apt-get',
            _ => null,
          },
          runProcess: (executable, arguments) async {
            if (executable == 'dpkg-deb') {
              return ProcessResult(
                0,
                0,
                'openremote-desktop\n0.2.0\namd64\n',
                '',
              );
            }
            if (executable == '/usr/bin/pkexec') {
              return ProcessResult(0, 100, '', 'Could not get lock');
            }
            throw StateError('Unexpected process: $executable');
          },
          exitProcess: (_) => exited = true,
        );

        final updates = updater(
          MockClient((request) async {
            if (request.url.path.endsWith('update-feed.json')) {
              return http.Response.bytes(
                utf8.encode(jsonEncode([release('v0.2.0', asset: asset)])),
                200,
              );
            }
            if (request.url.path.endsWith('SHA256SUMS.txt')) {
              return http.Response('$checksum  $asset\n', 200);
            }
            return http.Response(payload, 200);
          }),
          platform: TargetPlatform.linux,
          installedVersion: '0.1.9',
          installer: installer,
        );
        addTearDown(updates.dispose);

        await updates.check();
        await updates.download();
        await updates.install(() async {});

        expect(exited, isFalse);
        expect(updates.busy, isFalse);
        expect(updates.canInstall, isTrue);
        expect(updates.transfer, UpdateTransfer.failed);
        expect(updates.transferError, 'update_install_failed');
      },
    );

    test(
      'rejects Linux .deb with mismatched package name or version during prepare',
      () async {
        final root = await Directory.systemTemp.createTemp('linux-bad-deb-');
        addTearDown(() => root.delete(recursive: true));
        const asset = 'open-remote-linux-x64.deb';
        const payload = 'fake-deb';
        final checksum = sha256.convert(utf8.encode(payload)).toString();

        final installer = _LinuxTestInstaller(
          root,
          linuxArchitectureOverride: 'x86_64',
          linuxDebInstalledOverride: true,
          runProcess: (executable, arguments) async {
            if (executable == 'dpkg-deb') {
              return ProcessResult(0, 0, 'other-pkg\n0.2.0\namd64\n', '');
            }
            throw StateError('Unexpected process: $executable');
          },
        );

        final updates = updater(
          MockClient((request) async {
            if (request.url.path.endsWith('update-feed.json')) {
              return http.Response.bytes(
                utf8.encode(jsonEncode([release('v0.2.0', asset: asset)])),
                200,
              );
            }
            if (request.url.path.endsWith('SHA256SUMS.txt')) {
              return http.Response('$checksum  $asset\n', 200);
            }
            return http.Response(payload, 200);
          }),
          platform: TargetPlatform.linux,
          installedVersion: '0.1.9',
          installer: installer,
        );
        addTearDown(updates.dispose);

        await updates.check();
        await updates.download();
        expect(updates.transfer, UpdateTransfer.failed);
        expect(updates.transferError, 'update_package_mismatch');
        expect(updates.canInstall, isFalse);
      },
    );
  });
}

class _LinuxTestInstaller extends ReleaseInstaller {
  _LinuxTestInstaller(
    this.root, {
    super.runProcess,
    super.startDetachedProcess,
    super.findExecutable,
    super.resolveExecutablePath,
    super.helperExecutable,
    super.exitProcess,
    super.linuxArchitectureOverride,
    super.linuxDebInstalledOverride,
  }) : super(TargetPlatform.linux);

  final Directory root;

  Directory get cacheDir => Directory('${root.path}/openremote-update-cache');

  @override
  Future<Directory> downloadDirectory() async {
    await cacheDir.create(recursive: true);
    return cacheDir;
  }

  @override
  Future<Directory?> existingDownloadDirectory() async =>
      await cacheDir.exists() ? cacheDir : null;
}
