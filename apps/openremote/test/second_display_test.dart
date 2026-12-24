// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openremote_app/pages/second_display_receiver.dart';
import 'package:openremote_app/second_display.dart';
import 'package:openremote_client/openremote_client.dart';
import 'package:openremote_native/openremote_native.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _remote = MethodChannel('openremote_native/remote');

Future<void> _emitViewerEvent(
  WidgetTester tester,
  Map<String, Object?> event,
) => tester.binding.defaultBinaryMessenger.handlePlatformMessage(
  _remote.name,
  const StandardMethodCodec().encodeMethodCall(
    MethodCall('viewerEvent', {'id': 'display-test', 'event': event}),
  ),
  (_) {},
);

void _mockViewer(WidgetTester tester, List<Map<Object?, Object?>> inputs) {
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(_remote, (call) async {
    if (call.method == 'viewerStart') {
      return {'id': 'display-test', 'textureId': 1};
    }
    if (call.method == 'viewerInput') {
      inputs.add((call.arguments as Map)['input'] as Map<Object?, Object?>);
    }
    return null;
  });
  addTearDown(() async {
    await _emitViewerEvent(tester, {'kind': 'ended'});
    messenger.setMockMethodCallHandler(_remote, null);
  });
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('touch follows the picture after resizing and rotating', (
    tester,
  ) async {
    final inputs = <Map<Object?, Object?>>[];
    _mockViewer(tester, inputs);
    final viewer = await ORRemoteViewer.start(
      server: 'https://display.example.test',
      token: 'test',
      source: 'phone',
      target: 'desktop',
      mode: 'second-display',
    );
    viewer.events.listen((_) {});
    Widget picture(Size window, Size pixels) => MaterialApp(
      home: Center(
        child: SizedBox.fromSize(
          size: window,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final bounds = secondDisplayBounds(pixels, constraints.biggest);
              return Stack(
                children: [
                  Positioned.fromRect(
                    rect: bounds,
                    child: SecondDisplayTouchSurface(
                      viewer: viewer,
                      size: bounds.size,
                      videoSize: pixels,
                      enabled: true,
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
    await tester.pumpWidget(
      picture(const Size(400, 540), const Size(1920, 1080)),
    );
    var bounds = tester.getRect(find.byType(Texture));
    expect(bounds.size, const Size(400, 225));
    await tester.tapAt(Offset(bounds.center.dx, bounds.top - 10));
    expect(inputs, isEmpty);
    await tester.tapAt(bounds.center);
    expect(inputs, [
      {'kind': 'click', 'x': 0.5, 'y': 0.5, 'button': 0, 'down': true},
      {'kind': 'click', 'x': 0.5, 'y': 0.5, 'button': 0, 'down': false},
    ]);

    final drag = await tester.startGesture(bounds.center);
    await drag.moveBy(const Offset(50, 40));
    expect(inputs[inputs.length - 2]['down'], true);
    expect(inputs.last['kind'], 'move');

    await tester.pumpWidget(
      picture(const Size(600, 340), const Size(900, 1600)),
    );
    expect(inputs.last, {'kind': 'release'});
    await drag.up();
    expect(inputs.last, {'kind': 'release'});
    bounds = tester.getRect(find.byType(Texture));
    expect(bounds.height, 340);
    expect(bounds.width, closeTo(191.25, 0.01));
    await tester.tapAt(
      bounds.topLeft + Offset(bounds.width * .2, bounds.height * .7),
    );
    expect(inputs.last['down'], false);
    expect(inputs.last['x'], closeTo(.2, .01));
    expect(inputs.last['y'], closeTo(.7, .01));
  });

  testWidgets('desktop view-only updates release touch and enable local zoom', (
    tester,
  ) async {
    final inputs = <Map<Object?, Object?>>[];
    _mockViewer(tester, inputs);
    const server = 'https://display.example.test';
    final client = OpenRemoteClient(presence: false)
      ..setServer(server)
      ..device = LocalDevice(id: 'b' * 32, name: 'Phone', platform: 'android');
    final expires = DateTime.now().add(const Duration(minutes: 1));
    expect(
      client.restoreSession(
        StoredSession(
          server: server,
          user: 'display@example.test',
          token: 'c' * 64,
          expires: expires.millisecondsSinceEpoch ~/ 1000,
        ),
      ),
      isTrue,
    );
    final display = SecondDisplay(client);
    addTearDown(client.close);
    addTearDown(display.dispose);
    await display.receive(
      SecondDisplayInvite('d' * 32, 'a' * 32, 'Desktop', 'balanced', expires),
    );
    await _emitViewerEvent(tester, {'kind': 'channel', 'channel': 'input-v1'});
    await _emitViewerEvent(tester, {
      'kind': 'video-size',
      'width': 1920,
      'height': 1080,
    });
    await _emitViewerEvent(tester, {'kind': 'video-output-first'});
    await tester.pumpWidget(
      MaterialApp(home: SecondDisplayReceiverPage(display)),
    );
    final texture = find.byType(Texture);
    expect(find.text('View only'), findsNothing);
    final bounds = tester.getRect(texture);

    Future<void> setViewOnly(bool value) async {
      await _emitViewerEvent(tester, {
        'kind': 'second-display-view-only',
        'viewOnly': value,
      });
      await tester.pumpAndSettle();
    }

    final drag = await tester.startGesture(bounds.center);
    await drag.moveBy(const Offset(50, 40));
    expect(inputs.last['kind'], 'move');
    await setViewOnly(true);
    expect(inputs.last, {'kind': 'release'});

    inputs.clear();
    await drag.up();
    await tester.tapAt(bounds.center);
    final first = await tester.startGesture(
      bounds.center - const Offset(45, 0),
    );
    final second = await tester.startGesture(
      bounds.center + const Offset(45, 0),
    );
    await first.moveBy(const Offset(-45, 0));
    await second.moveBy(const Offset(45, 0));
    await first.up();
    await second.up();
    await tester.pumpAndSettle();
    expect(tester.getRect(texture).width, greaterThan(bounds.width));
    expect(inputs, isEmpty);

    await setViewOnly(false);
    expect(tester.getRect(texture), bounds);
    await tester.tapAt(bounds.center);
    expect(inputs, [
      {'kind': 'click', 'x': 0.5, 'y': 0.5, 'button': 0, 'down': true},
      {'kind': 'click', 'x': 0.5, 'y': 0.5, 'button': 0, 'down': false},
    ]);
    await setViewOnly(true);
    await tester.tap(find.byTooltip('Disconnect display'));
    await tester.pump();
    expect(display.receiverViewOnly, isFalse);
    expect(tester.takeException(), isNull);
  });
}
