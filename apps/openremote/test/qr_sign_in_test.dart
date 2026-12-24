// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'dart:convert';

import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:openremote_client/openremote_client.dart';
import 'package:openremote_ui/openremote_ui.dart';
import 'package:openremote_app/pages/me.dart';
import 'package:openremote_app/qr_pairing_code.dart';
import 'package:openremote_app/state.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const origin = 'https://remote.example.com';
  const user = 'person@example.com';
  final token = 'a' * 64;
  final code = 'b' * 48;
  int futureExpiry() =>
      DateTime.now().add(const Duration(minutes: 2)).millisecondsSinceEpoch ~/
      1000;

  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<void> openScanner(WidgetTester tester, AppState state) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    const scanner = MethodChannel(
      'dev.steenbakker.mobile_scanner/scanner/method',
    );
    const events = MethodChannel(
      'dev.steenbakker.mobile_scanner/scanner/event',
    );
    messenger.setMockMethodCallHandler(
      scanner,
      (call) async => switch (call.method) {
        'state' => 1,
        'start' => {
          'textureId': 1,
          'size': {'width': 640.0, 'height': 480.0},
          'torchState': 0,
          'cameraDirection': 1,
        },
        _ => null,
      },
    );
    messenger.setMockMethodCallHandler(events, (_) async => null);
    addTearDown(() {
      messenger.setMockMethodCallHandler(scanner, null);
      messenger.setMockMethodCallHandler(events, null);
    });
    await tester.pumpWidget(
      AppScope(
        state: state,
        child: MaterialApp(
          theme: ORTheme.build(brightness: Brightness.light),
          locale: const Locale('zh'),
          supportedLocales: const [Locale('zh')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: Scaffold(body: MePage(openSettings: () {})),
        ),
      ),
    );
    await tester.tap(find.byTooltip('扫一扫'));
    await tester.pumpAndSettle();
  }

  void readQr(WidgetTester tester, String link) {
    tester.widget<MobileScanner>(find.byType(MobileScanner)).onDetect!(
      BarcodeCapture(
        barcodes: [Barcode(rawValue: link, format: BarcodeFormat.qrCode)],
      ),
    );
  }

  test('LAN pairing QR carries every address, distinct from login', () {
    const address = '10.0.0.42:52100', overlay = '100.64.0.9:52100';
    for (final list in [
      [address],
      [address, overlay],
    ]) {
      final parsed = LanInvite.parse(Uri.parse(LanInvite(list).link))!;
      expect(parsed.addresses, list);
      expect(parsed.open, isFalse);
    }
    final ticket = 'c' * 64, pin = 'e' * 64;
    final open = LanInvite.parse(
      Uri.parse(LanInvite([address], ticket: ticket, pin: pin).link),
    )!;
    expect((open.addresses.single, open.ticket, open.pin), (
      address,
      ticket,
      pin,
    ));
    for (final text in [
      'openremote://lan?address=$address&ticket=$ticket',
      'openremote://lan?address=$address&ticket=$ticket&x=$pin',
      'openremote://lan?address=$address&ticket=short&pin=$pin',
      'openremote://lan?address=$address&ticket=$ticket&ticket=$ticket&pin=$pin',
      '$origin/authorize#scan=$code',
      'openremote://lan:80?address=$address',
      'openremote://lan/other?address=$address',
      'openremote://lan?${List.filled(9, 'address=$address').join('&')}',
      'openremote://lan?address=$address&x=1',
      'openremote://lan?address=$address#scan=$code',
    ]) {
      expect(LanInvite.parse(Uri.parse(text)), isNull, reason: text);
    }
  });

  testWidgets('a guest can scan a LAN code but cannot grant a login', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final requests = <http.Request>[];
    final state = AppState(
      appearance: ORAppearance(),
      client: OpenRemoteClient(
        presence: false,
        httpClient: MockClient((request) async {
          requests.add(request);
          return http.Response('', 404);
        }),
      ),
    );
    state.lan.origin = 'http://127.0.0.1:4567';
    await openScanner(tester, state);
    readQr(tester, '$origin/authorize#scan=$code');
    await tester.pumpAndSettle();
    expect(find.text('请先在手机上登录账号。'), findsOneWidget);
    await tester.tap(find.text('重新扫码'));
    await tester.pumpAndSettle();
    readQr(tester, const LanInvite(['127.0.0.1:52100']).link);
    await tester.pumpAndSettle();
    expect(find.text('请输入有效的内网地址和端口'), findsOneWidget);
    await tester.tap(find.text('重新扫码'));
    await tester.pumpAndSettle();
    readQr(tester, const LanInvite(['127.0.0.1:52100', '10.0.0.42:52100']).link);
    await tester.pumpAndSettle();
    expect(find.byType(MobileScanner), findsNothing);
    expect(state.lan.connecting, ['10.0.0.42:52100']);
    state.lan.cancelAddress();
    expect(state.loggedIn, isFalse);
    expect(state.lan.paired, isEmpty);
    expect(requests, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    state.dispose();
    await tester.pump();
  });

  testWidgets('the phone only approves a scanned login after confirmation', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final requests = <http.Request>[];
    final client = OpenRemoteClient(
      presence: false,
      httpClient: MockClient((request) async {
        requests.add(request);
        if (request.url.path.endsWith('/info')) {
          return http.Response(
            jsonEncode({
              'device': {'name': 'Office PC', 'platform': 'windows'},
              'check': 'BBCDEF',
              'expires': futureExpiry(),
              'approved': false,
            }),
            200,
          );
        }
        return http.Response('', 204);
      }),
    );
    final state = AppState(appearance: ORAppearance(), client: client);
    addTearDown(state.dispose);
    await state.setServer(origin, save: false);
    expect(
      client.restoreSession(
        StoredSession(
          server: origin,
          user: user,
          token: token,
          expires: futureExpiry(),
        ),
      ),
      isTrue,
    );

    await openScanner(tester, state);

    readQr(tester, 'https://another.example.com/authorize#scan=$code');
    await tester.pumpAndSettle();
    expect(requests, isEmpty);
    await tester.tap(find.text('重新扫码'));
    await tester.pumpAndSettle();

    await tester.runAsync(() async {
      readQr(tester, '$origin/authorize#scan=$code');
      await Future<void>.delayed(Duration.zero);
    });
    await tester.pumpAndSettle();
    expect(find.text('Office PC'), findsOneWidget);
    expect(find.text('BBCDEF'), findsOneWidget);
    expect(requests.single.url.path, '/api/accounts/qr/info');
    await tester.runAsync(() async {
      await tester.tap(find.widgetWithText(ORButton, '确认登录'));
      await Future<void>.delayed(Duration.zero);
    });
    await tester.pumpAndSettle();
    expect(requests, hasLength(2));
    expect(requests.last.url.path, '/api/accounts/qr/approve');
    expect(requests.last.headers['Authorization'], 'Bearer $token');
    for (final request in requests) {
      expect(jsonDecode(request.body), {'code': code});
    }
    expect(find.text('已授权登录，请返回电脑。'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('an authorized QR session persists its server on a new PC', (
    tester,
  ) async {
    final state = AppState(
      appearance: ORAppearance(),
      client: OpenRemoteClient(
        presence: false,
        httpClient: MockClient((_) async => http.Response('{}', 200)),
      ),
    );
    expect(state.client.server, isNull);
    await state.acceptPairedQr(
      StoredSession(
        server: origin,
        user: user,
        token: token,
        expires: futureExpiry(),
      ),
      null,
    );
    final preferences = await SharedPreferences.getInstance();
    expect(state.loggedIn, isTrue);
    expect(preferences.getString('connection.server'), origin);
    final saved = StoredSession.fromJson(
      jsonDecode(preferences.getString('connection.session')!),
    );
    expect(saved?.server, origin);
    expect(saved?.user, user);
    state.dispose();
    await tester.pump();
  });
}
