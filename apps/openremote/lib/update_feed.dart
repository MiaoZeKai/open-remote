// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'dart:async';
import 'dart:convert';

import 'package:cryptography/dart.dart';
import 'package:cryptography/cryptography.dart';
import 'package:http/http.dart' as http;

import 'logging/update_events.dart';

/// Copies of one signed feed. Keep in step with internal/appupdate/feed.go.
/// GitHub is often unreachable in mainland China, where the others work.
final updateFeedUris = [
  'https://cnb.cool/openremote-app/open-remote-release/-/git/raw/main/update-feed.signed.json',
  'https://cdn.jsdelivr.net/gh/pepedd864/open-remote-releases@master/.github/update-feed.signed.json',
  'https://fastly.jsdelivr.net/gh/pepedd864/open-remote-releases@master/.github/update-feed.signed.json',
  'https://raw.githubusercontent.com/pepedd864/open-remote-releases/master/.github/update-feed.signed.json',
].map(Uri.parse).toList();

/// Ed25519. The private half signs the feed when a release is published.
const updateFeedKey = 'FtTtuAe3iF7a6MuVQ0gmmSSure4MQEf5+ib/I1haIEQ=';

/// The signature covers package checksums and download addresses, so any
/// mirror may carry the feed and the packages.
class SignedUpdateFeed {
  SignedUpdateFeed._(this.policy, this.serial, this.sources, this.pages);

  final Map<String, dynamic> policy;

  /// Rises with every signing. The highest one is the current feed.
  final int serial;

  /// HTTPS addresses holding {tag} and {asset}, in order of preference.
  final List<String> sources;

  /// HTTPS addresses of a release's web page, holding {tag}.
  final List<String> pages;

  /// Null unless [body] was signed with [key].
  static Future<SignedUpdateFeed?> verify(
    String body, {
    String key = updateFeedKey,
  }) async {
    try {
      final envelope = jsonDecode(body) as Map<String, dynamic>;
      final payload = envelope['payload'] as String;
      final valid = await DartEd25519().verify(
        utf8.encode(payload),
        signature: Signature(
          base64Decode(envelope['signature'] as String),
          publicKey: SimplePublicKey(
            base64Decode(key),
            type: KeyPairType.ed25519,
          ),
        ),
      );
      if (!valid) return null;
      final policy = jsonDecode(payload) as Map<String, dynamic>;
      return SignedUpdateFeed._(
        policy,
        policy['serial'] as int,
        _https(policy['sources']),
        _https(policy['pages']),
      );
    } catch (_) {
      return null;
    }
  }

  static List<String> _https(Object? raw) => [
    if (raw is List)
      for (final address in raw.whereType<String>())
        if (address.startsWith('https://') && address.contains('{tag}'))
          address,
  ];

  /// Asks every copy at once and takes the newest valid one. Slow copies get
  /// [grace] more once one has answered.
  static Future<SignedUpdateFeed?> fetch(
    http.Client client, {
    String key = updateFeedKey,
    Duration timeout = const Duration(seconds: 10),
    Duration grace = const Duration(seconds: 2),
    UpdateLog? log,
  }) async {
    final done = Completer<void>();
    SignedUpdateFeed? newest;
    Timer? timer;
    void finish() {
      if (!done.isCompleted) done.complete();
    }

    Future<void> ask(Uri uri) async {
      final source = updateSource(uri);
      final clock = Stopwatch()..start();
      try {
        final response = await client
            .get(uri, headers: {'Accept': 'application/json'})
            .timeout(timeout);
        if (response.statusCode != 200) {
          throw StateError('HTTP ${response.statusCode}');
        }
        final feed = await verify(utf8.decode(response.bodyBytes), key: key);
        if (feed == null) {
          log?.call('update_feed_failed', {
            'source': source,
            'reason': 'signature',
          });
          return;
        }
        log?.call('update_feed', {
          'source': source,
          'serial': feed.serial,
          'ms': clock.elapsedMilliseconds,
        });
        if (done.isCompleted) return;
        if (feed.serial > (newest?.serial ?? -1)) newest = feed;
        timer ??= Timer(grace, finish);
      } catch (error) {
        // Another copy may answer.
        log?.call('update_feed_failed', {
          'source': source,
          ...updateFailure(error),
        });
      }
    }

    unawaited(Future.wait(updateFeedUris.map(ask)).then((_) => finish()));
    await done.future;
    timer?.cancel();
    return newest;
  }
}
