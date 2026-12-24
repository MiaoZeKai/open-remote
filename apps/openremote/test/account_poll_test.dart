// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'dart:convert';

import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openremote_app/main.dart';
import 'package:openremote_app/shell.dart';
import 'package:openremote_app/state.dart';
import 'package:openremote_client/openremote_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final counts = <String, int>{};
  var policy = 'after_session';
  var favorites = <Map<String, Object>>[];
  var notificationsOk = true;

  // Response bodies complete on the real event loop. Deliver them before the
  // fake clock jumps past the request timeout.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1)));
      await tester.pump();
    }
  }

  Future<AppState> start(WidgetTester tester) async {
    policy = 'after_session';
    favorites = [];
    notificationsOk = true;
    const server = 'http://127.0.0.1:8080';
    SharedPreferences.setMockInitialValues({
      'connection.server': server,
      'connection.session': jsonEncode({
        'server': server,
        'user': 'alice@example.com',
        'token': 'a' * 64,
        'expires': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 86400,
      }),
    });
    http.Response json(Object? value, [int status = 200]) => http.Response(
      jsonEncode(value),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );
    final client = OpenRemoteClient(
      httpClient: MockClient((request) async {
        final path = request.url.path;
        final key = path.endsWith('/assist') ? 'assist' : path.split('/').last;
        counts[key] = (counts[key] ?? 0) + 1;
        return switch (key) {
          'devices' => json([]),
          'account' => json({
            'user': 'alice@example.com', 'devices': 1, 'deviceLimit': 8,
          }),
          'notifications' => notificationsOk ? json([]) : json({}, 503),
          'favorites' => json(favorites),
          'assist' => json({
            'deviceId': path.split('/')[4], 'assistId': '123456789',
            'enabled': true, 'verifyMode': 'allow_no_code',
            'refreshPolicy': policy, 'tempCode': '123456',
            'tempCodeAt': 1765000000, 'hasFixedPassword': false,
          }),
          _ => json({}, 404),
        };
      }),
    );
    await tester.pumpWidget(OpenRemoteApp(client: client));
    await tester.pumpAndSettle();
    // Starting presence waits for native device details before it settles.
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await settle(tester);
    final state = AppScope.of(tester.element(find.byType(AppShell)));
    expect(state.connected, isTrue);
    return state;
  }

  Future<Map<String, int>> during(WidgetTester tester, Duration time) async {
    counts.clear();
    for (var t = Duration.zero; t < time; t += const Duration(seconds: 30)) {
      await tester.pump(const Duration(seconds: 30));
      await settle(tester);
    }
    return {
      for (final key in ['devices', 'account', 'notifications', 'favorites', 'assist'])
        key: counts[key] ?? 0,
    };
  }

  void check(String name, Future<void> Function(WidgetTester, AppState) body) {
    testWidgets(name, (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      try {
        await body(tester, await start(tester));
        await tester.pumpWidget(const SizedBox());
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }

  check('polls every 30 seconds only while pushes are down', (tester, state) async {
    var n = await during(tester, const Duration(minutes: 5));
    expect(n, {'devices': 10, 'account': 10, 'notifications': 10, 'favorites': 10, 'assist': 10});

    state.pushOnline = true;
    // The first tick may complete the countdown left by the outage.
    await during(tester, const Duration(minutes: 13));
    n = await during(tester, const Duration(hours: 1));
    for (final count in n.values) {
      expect(count, inInclusiveRange(4, 6));
    }

    state.pushOnline = false;
    n = await during(tester, const Duration(minutes: 5));
    expect(n['devices'], 10);
  });

  check('keeps polling what the server does not push', (tester, state) async {
    policy = 'daily';
    favorites = [
      {'assistId': '987654321', 'alias': '', 'name': 'Partner', 'platform': 'windows',
        'online': true, 'hasCode': false, 'addedAt': 1765000000},
    ];
    await tester.runAsync(() => state.refreshAssistSettings());
    await tester.runAsync(() => state.refreshFavorites());
    expect(state.favorites, hasLength(1));
    state.pushOnline = true;
    final n = await during(tester, const Duration(minutes: 5));
    expect(n, {'devices': 0, 'account': 0, 'notifications': 0, 'favorites': 10, 'assist': 10});
  });

  check('retries a failed read on the next tick', (tester, state) async {
    notificationsOk = false;
    await tester.runAsync(() => state.refreshNotifications());
    state.pushOnline = true;
    var n = await during(tester, const Duration(minutes: 2));
    expect(n['notifications'], 4);
    expect(n['devices'], 0);
    notificationsOk = true;
    await during(tester, const Duration(seconds: 30));
    n = await during(tester, const Duration(minutes: 2));
    expect(n['notifications'], 0);
  });
}
