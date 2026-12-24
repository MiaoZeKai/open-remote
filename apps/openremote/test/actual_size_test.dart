// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openremote_app/pages/remote_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:openremote_app/pages/session.dart';
import 'package:openremote_ui/openremote_ui.dart';

const _channel = MethodChannel('openremote_native/remote');
const _target = RemoteTarget(server: 'https://relay.example.com', token: 'test', source: 'source', target: 'actual');

Future<List<Map<Object?, Object?>>> _open(
  WidgetTester tester,
  Widget child, {
  double density = 1,
  Size video = const Size(1920, 1080),
}) async {
  tester.view.physicalSize = const Size(1000, 600) * density;
  tester.view.devicePixelRatio = density;
  addTearDown(tester.view.reset);
  final inputs = <Map<Object?, Object?>>[];
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(_channel, (call) async {
    if (call.method == 'viewerStart') return {'id': 'actual', 'textureId': 1};
    if (call.method == 'viewerInput') inputs.add(call.arguments as Map<Object?, Object?>);
    return null;
  });
  addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));
  await tester.pumpWidget(MaterialApp(
    theme: ORTheme.build(brightness: Brightness.light),
    locale: const Locale('zh'),
    supportedLocales: const [Locale('zh')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    home: Scaffold(body: child),
  ));
  await tester.pump();
  for (final event in [
    {'kind': 'accepted', 'mode': 'control'},
    {'kind': 'video-size', 'width': video.width.toInt(), 'height': video.height.toInt()},
  ]) {
    await messenger.handlePlatformMessage(
      _channel.name,
      _channel.codec.encodeMethodCall(MethodCall('viewerEvent', {'id': 'actual', 'event': event})),
      (_) {},
    );
    await tester.pump();
  }
  await tester.pump(const Duration(seconds: 1));
  return inputs;
}

Future<void> _close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 20));
}

Rect _picture(WidgetTester tester) => tester.getRect(find.byType(Texture));

RemoteScreen _screen({bool actual = true}) =>
    RemoteScreen(target: _target, actualSize: actual, onPhase: (_, _) {});

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('shows one remote pixel per screen pixel', (tester) async {
    await _open(tester, _screen(), density: 2);
    expect(_picture(tester), const Rect.fromLTWH(20, 30, 960, 540));
    await _close(tester);
  });

  testWidgets('fits the window otherwise', (tester) async {
    await _open(tester, _screen(actual: false));
    expect(_picture(tester).width, 1000);
    await _close(tester);
  });

  testWidgets('an edge moves a larger picture, and the pointer with it', (tester) async {
    final inputs = await _open(tester, _screen());
    expect(_picture(tester), const Rect.fromLTWH(0, 0, 1920, 1080));

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(999, 300));
    await mouse.moveTo(const Offset(998, 300));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    expect(_picture(tester).left, 0, reason: 'the pointer only just came in');

    await mouse.moveTo(const Offset(500, 300));
    await mouse.moveTo(const Offset(998, 300));
    inputs.clear();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final left = _picture(tester).left;
    expect(left, lessThan(-50));
    expect(_picture(tester).top, 0);
    expect(inputs, isNotEmpty);
    expect('${inputs.last}', contains('${(998 - left) / 1920}'));

    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(_picture(tester).right, 1000);

    await mouse.moveTo(const Offset(500, 300));
    await mouse.moveTo(const Offset(500, 599));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await mouse.moveTo(const Offset(500, 700));
    await tester.pump();
    final top = _picture(tester).top;
    expect(top, lessThan(0));
    await tester.pump(const Duration(milliseconds: 300));
    expect(_picture(tester).top, top, reason: 'the pointer left the picture');
    await mouse.removePointer();
    await _close(tester);
  });

  testWidgets('the menu switches it and the device remembers', (tester) async {
    await _open(tester, const SessionPreviewPage(remote: _target));
    expect(_picture(tester).width, lessThan(1000));
    await tester.tap(find.text('窗口'));
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.text('原始大小'));
    await tester.pump(const Duration(seconds: 1));
    expect(_picture(tester).width, 1920);
    final store = await SharedPreferences.getInstance();
    expect(store.getKeys().where((k) => k.endsWith('.actualSize')).map(store.get), [true]);
    await _close(tester);

    await _open(tester, const SessionPreviewPage(remote: _target, menuOpen: false));
    expect(_picture(tester).width, 1920);
    await _close(tester);
  });
}
