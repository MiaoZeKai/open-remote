// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as hash;
import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:openremote_app/logging/update_events.dart';
import 'package:openremote_app/release_installer.dart';
import 'package:openremote_app/release_updates.dart';
import 'package:openremote_app/update_feed.dart';
import 'package:package_info_plus/package_info_plus.dart';

const _asset = 'open-remote-windows-x64.zip';
final _package = List.generate(4000, (i) => i % 251);

class _Client extends http.BaseClient {
  _Client(this.answer);
  final FutureOr<http.StreamedResponse> Function(http.BaseRequest) answer;
  final seen = <String>[];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (!request.url.path.endsWith('.json')) seen.add(request.url.host);
    return answer(request);
  }
}

class _Installer extends ReleaseInstaller {
  _Installer(this.root) : super(TargetPlatform.windows);
  final Directory root;

  @override
  Future<Directory> downloadDirectory() async => root;
  @override
  Future<Directory?> existingDownloadDirectory() async => root;
  @override
  Future<Directory> stage(File archive, String checksum, String version) async {
    expect(await archive.readAsBytes(), _package);
    return root.createTemp('stage-');
  }
}

http.StreamedResponse _bytes(
  List<int> bytes, {
  int status = 200,
  Map<String, String> headers = const {},
}) => http.StreamedResponse(
  Stream.value(bytes),
  status,
  contentLength: bytes.length,
  headers: headers,
);

/// The package from the requested offset on, like a real file server.
http.StreamedResponse _served(http.BaseRequest request, {String? etag}) {
  final range = request.headers['Range'];
  final headers = {'etag': ?etag};
  if (range == null) return _bytes(_package, headers: headers);
  final start = int.parse(RegExp(r'\d+').firstMatch(range)!.group(0)!);
  return _bytes(
    _package.sublist(start),
    status: 206,
    headers: {
      ...headers,
      'content-range': 'bytes $start-${_package.length - 1}/${_package.length}',
    },
  );
}

void main() {
  late SimpleKeyPair pair;
  late String key;
  late Directory root;
  late List<String> events;

  setUp(() async {
    events = [];
    pair = await DartEd25519().newKeyPair();
    key = base64Encode((await pair.extractPublicKey()).bytes);
    root = await Directory.systemTemp.createTemp('signed-updates-');
    addTearDown(() async {
      if (await root.exists()) await root.delete(recursive: true);
    });
  });

  Future<String> feed({
    int serial = 1,
    String tag = 'v0.2.0',
    SimpleKeyPair? signer,
  }) async {
    final payload = jsonEncode({
      'serial': serial,
      'sources': [
        'https://one.example/{tag}/{asset}',
        'http://plain.example/{tag}/{asset}',
        'https://two.example/{tag}/{asset}',
      ],
      'pages': ['https://one.example/{tag}'],
      'releases': [
        {
          'tag_name': tag,
          'prerelease': false,
          'body': '',
          'assets': [
            {'name': _asset, 'sha256': '${hash.sha256.convert(_package)}'},
          ],
        },
      ],
    });
    final signature = await DartEd25519().sign(
      utf8.encode(payload),
      keyPair: signer ?? pair,
    );
    return jsonEncode({
      'payload': payload,
      'signature': base64Encode(signature.bytes),
    });
  }

  ReleaseUpdates updater(_Client client, {Duration? speedWindow}) {
    final updates = ReleaseUpdates(
      client: client,
      platform: TargetPlatform.windows,
      installer: _Installer(root),
      feedKey: key,
      log: (event, [kv = const {}]) {
        // Everything written must also survive the export filter.
        expect(updateEvents, contains(event));
        expect(safeUpdateFields(kv), kv);
        events.add(
          [event, kv['source'], kv['reason'], kv['status']].nonNulls.join(' '),
        );
      },
      speedWindow: speedWindow ?? const Duration(seconds: 15),
      retryDelay: (_) async {},
      installedBuild: () async => PackageInfo(
        appName: 'OpenRemote',
        packageName: 'openremote_app',
        version: '0.1.0',
        buildNumber: '1',
      ),
    );
    addTearDown(updates.dispose);
    return updates;
  }

  Future<ReleaseUpdates> download(
    FutureOr<http.StreamedResponse> Function(http.BaseRequest) packages, {
    Duration? speedWindow,
    List<String>? hosts,
  }) async {
    final body = utf8.encode(await feed());
    final client = _Client(
      (r) => r.url.path.endsWith('.json') ? _bytes(body) : packages(r),
    );
    final updates = updater(client, speedWindow: speedWindow);
    await updates.check();
    expect(updates.release?.tag, 'v0.2.0');
    await updates.download();
    hosts?.addAll(client.seen);
    return updates;
  }

  test('the newest valid copy of the feed wins', () async {
    final other = await DartEd25519().newKeyPair();
    final copies = {
      updateFeedUris[0]: await feed(serial: 4, tag: 'v0.2.0'),
      updateFeedUris[1]: await feed(serial: 9, tag: 'v9.0.0', signer: other),
      updateFeedUris[2]: await feed(serial: 5, tag: 'v0.3.0'),
    };
    final updates = updater(
      _Client((r) => _bytes(utf8.encode(copies[r.url]!))),
    );
    await updates.check();
    expect(updates.release?.tag, 'v0.3.0');
    expect(updates.releasePageUri, Uri.parse('https://one.example/v0.3.0'));
    // An older copy must not bring back what a newer one replaced.
    copies[updateFeedUris[2]] = 'gone';
    await updates.check();
    expect(updates.status, UpdateStatus.unavailable);
    expect(updates.release?.tag, 'v0.3.0');
    expect(events, contains('update_feed_failed jsdelivr signature'));
    expect(events, contains('update_feed_failed outdated'));
  });

  test('a changed feed is refused', () async {
    final altered = (await feed()).replaceFirst('v0.2.0', 'v0.9.0');
    expect(await SignedUpdateFeed.verify(altered, key: key), isNull);
    expect(await SignedUpdateFeed.verify(await feed(), key: key), isNotNull);
    expect(await SignedUpdateFeed.verify(await feed()), isNull);
  });

  test('moves to the next source and resumes there', () async {
    final hosts = <String>[];
    final updates = await download((r) {
      if (r.url.host == 'one.example') {
        return http.StreamedResponse(
          Stream.value(_package.sublist(0, 1500)),
          200,
          contentLength: _package.length,
          headers: {'etag': '"one"'},
        );
      }
      expect(r.headers['Range'], 'bytes=1500-');
      expect(r.headers.containsKey('If-Range'), isFalse);
      return _served(r, etag: '"two"');
    }, hosts: hosts);
    expect(updates.transfer, UpdateTransfer.ready);
    expect(hosts, ['one.example', 'two.example']);
  });

  test('a missing package on one source is taken from the next', () async {
    final hosts = <String>[];
    final updates = await download(
      (r) =>
          r.url.host == 'one.example' ? _bytes([1], status: 404) : _served(r),
      hosts: hosts,
    );
    expect(updates.transfer, UpdateTransfer.ready);
    expect(hosts, ['one.example', 'two.example']);
    expect(events.where((e) => e.startsWith('update_feed ')).toSet(), {
      'update_feed cnb',
      'update_feed jsdelivr',
      'update_feed jsdelivr-fastly',
      'update_feed github',
    });
    expect(events.skipWhile((e) => e != 'update_check').skip(1), [
      'update_source other',
      'update_source_failed other http 404',
      'update_source other',
      'update_downloaded other',
      'update_ready',
    ]);
  });

  test('a tampered package is replaced from the next source', () async {
    final hosts = <String>[];
    final updates = await download(
      (r) => r.url.host == 'one.example'
          ? _bytes([..._package]..[7] = 99)
          : _served(r),
      hosts: hosts,
    );
    expect(updates.transfer, UpdateTransfer.ready);
    expect(hosts, ['one.example', 'two.example']);
  });

  test('fails when every source is tampered with', () async {
    final updates = await download((_) => _bytes([1, 2, 3]));
    expect(updates.transfer, UpdateTransfer.failed);
    expect(updates.canInstall, isFalse);
    expect(events.last, 'update_failed checksum');
  });

  test('leaves a slow source and returns to the faster one', () async {
    Stream<List<int>> slowly(List<int> bytes, int step) async* {
      for (var i = 0; i < bytes.length; i += step) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        yield bytes.sublist(i, (i + step).clamp(0, bytes.length));
      }
    }

    final hosts = <String>[];
    final updates = await download(
      (r) {
        final whole = _served(r);
        final from = r.headers['Range'];
        final start = from == null
            ? 0
            : int.parse(RegExp(r'\d+').firstMatch(from)!.group(0)!);
        return http.StreamedResponse(
          slowly(
            _package.sublist(start),
            r.url.host == 'one.example' ? 200 : 20,
          ),
          whole.statusCode,
          contentLength: _package.length - start,
          headers: whole.headers,
        );
      },
      hosts: hosts,
      speedWindow: const Duration(milliseconds: 60),
    );
    expect(updates.transfer, UpdateTransfer.ready);
    expect(hosts, ['one.example', 'two.example', 'one.example']);
    expect(
      events.where((e) => e == 'update_source_failed other slow'),
      hasLength(2),
    );
  });
}
