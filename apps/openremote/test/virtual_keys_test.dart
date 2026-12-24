// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'dart:convert';

import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openremote_app/pages/phone_session.dart';
import 'package:openremote_app/pages/session/remote_models.dart';
import 'package:openremote_app/virtual_keys.dart';
import 'package:openremote_ui/openremote_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _names = (
  standard: 'Standard',
  wasd: 'WASD game',
  arrows: 'Arrow keys',
  empty: 'Empty',
);

void main() {
  group('layout model', () {
    test('round-trips through JSON and always keeps one toolbar handle', () {
      final layout = VKLayout(
        id: 'u1',
        name: 'Office',
        controls: const [
          VKControl(
            id: 'c0',
            type: VKType.combo,
            cx: .3,
            cy: .4,
            scale: 1.4,
            inputs: ['ControlLeft', 'KeyC'],
            trigger: VKTrigger.tap,
            label: 'Copy',
          ),
          VKControl(
            id: 'c1',
            type: VKType.dpad,
            dpad: VKDpad.arrows,
            cx: .1,
            cy: .7,
          ),
        ],
      );
      expect(
        layout.controls.where((c) => c.type == VKType.handle),
        hasLength(1),
      );
      final copy = VKLayout.fromJson(jsonDecode(jsonEncode(layout.toJson())))!;
      expect(copy.name, 'Office');
      expect(copy.controls, hasLength(3));
      final combo = copy.controls.first;
      expect(combo.inputs, ['ControlLeft', 'KeyC']);
      expect(combo.trigger, VKTrigger.tap);
      expect(combo.scale, 1.4);
      expect(combo.label, 'Copy');
      expect(copy.controls[1].dpad, VKDpad.arrows);
    });

    test('rejects controls whose inputs do not fit their type', () {
      Map<String, Object?> control(String type, List<String> inputs) => {
        'id': 'c',
        'type': type,
        'cx': .5,
        'cy': .5,
        'inputs': inputs,
      };
      expect(VKControl.fromJson(control('key', ['KeyQ'])), isNotNull);
      expect(VKControl.fromJson(control('key', ['MouseLeft'])), isNull);
      expect(VKControl.fromJson(control('mouse', ['KeyQ'])), isNull);
      expect(VKControl.fromJson(control('combo', ['KeyQ'])), isNull);
      expect(VKControl.fromJson(control('combo', ['KeyQ', 'KeyQ'])), isNull);
      expect(
        VKControl.fromJson(control('combo', ['ShiftLeft', 'MouseLeft'])),
        isNotNull,
      );
      expect(VKControl.fromJson(control('wheel', ['KeyQ'])), isNull);
      expect(
        VKControl.fromJson({
          ...control('key', ['KeyQ']),
          'cx': 2,
        }),
        isNull,
      );
    });

    test('library keeps the newest layout first and survives bad data', () {
      final library = VKLibrary();
      final builtIns = vkBuiltInLayouts(_names);
      library.put(builtIns[1].copyWith(id: 'a', builtIn: false));
      library.put(builtIns[2].copyWith(id: 'b', builtIn: false));
      library.put(library.byId('a')!.copyWith(name: 'Renamed'));
      final decoded = VKLibrary.decode(library.encode());
      expect(decoded.layouts.map((l) => l.id), ['a', 'b']);
      expect(decoded.layouts.first.name, 'Renamed');
      expect(VKLibrary.decode('not json').layouts, isEmpty);
      expect(VKLibrary.decode('[{"v":1}]').layouts, isEmpty);

      final shared = vkEncodeShared(decoded.layouts.last);
      expect(vkDecodeShared(shared)?.name, decoded.layouts.last.name);
      expect(vkDecodeShared('{"other":1}'), isNull);
    });
  });

  test('portrait and landscape keep their own places', () {
    const control = VKControl(
      id: 'k',
      type: VKType.key,
      cx: .8,
      cy: .5,
      inputs: ['KeyF'],
    );
    // Portrait falls back to the landscape place until moved there.
    expect(control.at(portrait: true).cx, .8);
    final moved = control.store(
      control.at(portrait: true).copyWith(cx: .3, cy: .9, scale: 1.4),
      portrait: true,
    );
    expect(moved.cx, .8);
    expect(moved.scale, 1);
    expect(moved.at(portrait: true).cx, .3);
    expect(moved.at(portrait: true).scale, 1.4);
    // A rebinding in either orientation is shared.
    final rebound = moved.store(
      moved.at(portrait: false).copyWith(inputs: ['KeyG']),
      portrait: false,
    );
    expect(rebound.at(portrait: true).inputs, ['KeyG']);
    expect(rebound.at(portrait: true).cx, .3);
    final restored = VKControl.fromJson(
      jsonDecode(jsonEncode(rebound.toJson())),
    )!;
    expect(restored.at(portrait: true).cy, .9);
    expect(restored.at(portrait: false).cy, .5);
  });

  testWidgets('default layout, layout switching, and in-place editing', (
    tester,
  ) async {
    const host = RemoteTarget(
      server: 'https://remote.example.com',
      token: 'test',
      source: 'source',
      target: 'keys-target',
      platform: 'windows',
    );
    const remote = MethodChannel('openremote_native/remote');
    final messenger = tester.binding.defaultBinaryMessenger;
    final inputs = <Map<Object?, Object?>>[];
    messenger.setMockMethodCallHandler(remote, (call) async {
      if (call.method == 'viewerStart') {
        return {'id': 'mobile-keys', 'textureId': 1};
      }
      if (call.method == 'viewerInput') {
        final input = (call.arguments as Map)['input'] as Map<Object?, Object?>;
        if (const {'key', 'click'}.contains(input['kind'])) inputs.add(input);
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(remote, null));
    SharedPreferences.setMockInitialValues({});
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(820, 410);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    Future<void> start() async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ORTheme.build(brightness: Brightness.dark),
          home: const PhoneSessionPage(
            deviceName: 'Keys PC',
            landscape: true,
            remote: host,
          ),
        ),
      );
      await tester.pump();
      for (final event in [
        {'kind': 'accepted', 'mode': 'control'},
        {'kind': 'video-size', 'width': 1920, 'height': 1080},
      ]) {
        await messenger.handlePlatformMessage(
          remote.name,
          const StandardMethodCodec().encodeMethodCall(
            MethodCall('viewerEvent', {'id': 'mobile-keys', 'event': event}),
          ),
          (_) {},
        );
        await tester.pump();
        if (event['kind'] == 'accepted') {
          // Still connecting: no keys or toolbar over the status screen.
          expect(find.byKey(const ValueKey('vk-pill')), findsNothing);
          expect(find.byType(ORPadMouseGlyph), findsNothing);
          expect(find.byType(ORSessionDock).hitTestable(), findsNothing);
        }
      }
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('vk-pill')), findsOneWidget);
      expect(find.byType(ORSessionDock).hitTestable(), findsOneWidget);
    }

    Future<void> tap(Finder target) async {
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    List<(Object?, Object?, Object?)> events() => [
      for (final input in inputs)
        (input['kind'], input['key'] ?? input['button'], input['down']),
    ];

    await start();
    // The standard layout: pointer ball, scroll strip, left and right buttons.
    expect(find.byType(ORPadCursor), findsOneWidget);
    expect(find.byType(ORPadWheel), findsOneWidget);
    expect(find.byType(ORPadMouseGlyph), findsNWidgets(3));
    final rightButton = find.ancestor(
      of: find.byWidgetPredicate(
        (w) => w is ORPadMouseGlyph && w.part == ORPadMousePart.right,
      ),
      matching: find.byType(ORPadButton),
    );
    final right = await tester.startGesture(tester.getCenter(rightButton));
    await tester.pump();
    expect(events(), [('click', 2, true)]);
    await right.up();
    await tester.pump();
    expect(events().last, ('click', 2, false));

    // Switch layouts from the pill's quick menu.
    final pill = find.byKey(const ValueKey('vk-pill'));
    final tabState = tester.state(
      find.ancestor(
        of: pill,
        matching: find.byType(TweenAnimationBuilder<double>),
      ),
    );
    // The menu grows in from the tab instead of popping up, and the tab
    // itself stays put (no replayed entrance).
    await tester.tap(pill);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final fade = tester.widget<FadeTransition>(
      find
          .ancestor(
            of: find.byKey(const ValueKey('vk-quick-menu')),
            matching: find.byType(FadeTransition),
          )
          .first,
    );
    expect(fade.opacity.value, inExclusiveRange(0, 1));
    await tester.pumpAndSettle();
    expect(
      tester.state(
        find.ancestor(
          of: pill,
          matching: find.byType(TweenAnimationBuilder<double>),
        ),
      ),
      same(tabState),
    );
    expect(find.byKey(const ValueKey('vk-quick-menu')), findsOneWidget);
    await tap(find.text('WASD game'));
    expect(find.byKey(const ValueKey('vk-quick-menu')), findsNothing);
    expect(find.byType(ORPadStick), findsOneWidget);
    expect(find.byType(ORPadCursor), findsNothing);

    // Holding the pill opens the editor; keys stop reaching the remote.
    await tester.longPress(pill);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('vk-save')), findsOneWidget);
    inputs.clear();
    await tap(find.byKey(const ValueKey('vk-add')));
    await tap(find.byKey(const ValueKey('vk-palette-key')));
    await tap(find.byKey(const ValueKey('vk-key-KeyF')));
    expect(find.byTooltip('Unsaved'), findsOneWidget);
    expect(inputs, isEmpty);

    // Undo and redo the added key.
    final added = find.byKey(const ValueKey('vk-edit-c9'));
    expect(added, findsOneWidget);
    await tap(find.byKey(const ValueKey('vk-undo')));
    expect(added, findsNothing);
    await tap(find.byKey(const ValueKey('vk-redo')));
    expect(added, findsOneWidget);

    // Drag it somewhere else, then make it bigger.
    final before = tester.getCenter(added);
    await tester.drag(added, const Offset(-120, -60));
    await tester.pumpAndSettle();
    expect(tester.getCenter(added), isNot(before));
    final small = tester.getSize(added);
    await tester.drag(
      find.byKey(const ValueKey('vk-resize')),
      const Offset(30, 30),
    );
    await tester.pumpAndSettle();
    expect(tester.getSize(added).width, greaterThan(small.width));

    // Saving a built-in layout keeps a copy of your own.
    await tap(find.byKey(const ValueKey('vk-save')));
    expect(find.byKey(const ValueKey('vk-save')), findsNothing);
    final semantics = tester.ensureSemantics();
    expect(
      find.bySemanticsLabel('Virtual keys · WASD game copy'),
      findsOneWidget,
    );
    semantics.dispose();
    final store = await SharedPreferences.getInstance();
    final saved = VKLibrary.decode(store.getString(VKLibrary.storageKey));
    expect(saved.layouts.single.name, 'WASD game copy');
    expect(
      saved.layouts.single.controls.where((c) => c.inputs.contains('KeyF')),
      hasLength(1),
    );

    final key = find.widgetWithText(ORPadButton, 'F');
    final hold = await tester.startGesture(tester.getCenter(key));
    await tester.pump();
    expect(events(), [('key', 'KeyF', true)]);
    await hold.up();
    await tester.pump();
    expect(events().last, ('key', 'KeyF', false));

    // Cancelling an edited draft asks first and then restores the layout.
    await tester.longPress(pill);
    await tester.pumpAndSettle();
    await tap(find.byKey(const ValueKey('vk-edit-c9')));
    await tap(find.byKey(const ValueKey('vk-delete')));
    await tap(find.byKey(const ValueKey('vk-cancel')));
    await tap(find.byKey(const ValueKey('vk-discard')));
    expect(find.byKey(const ValueKey('vk-save')), findsNothing);
    expect(find.widgetWithText(ORPadButton, 'F'), findsOneWidget);

    // The choice of layout belongs to this device and survives a restart.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await start();
    final restarted = tester.ensureSemantics();
    expect(
      find.bySemanticsLabel('Virtual keys · WASD game copy'),
      findsOneWidget,
    );
    restarted.dispose();
    expect(find.widgetWithText(ORPadButton, 'F'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('scroll speed is saved only for the scroll strip', () {
    Map<String, Object?> wheel([Object? speed]) => {
      'id': 'w',
      'type': 'wheel',
      'cx': .5,
      'cy': .5,
      'speed': ?speed,
    };
    // Layouts saved before the setting existed use the normal speed.
    expect(VKControl.fromJson(wheel())!.speed, 1);
    expect(VKControl.fromJson(wheel('fast'))!.speed, 1);
    expect(VKControl.fromJson(wheel(99))!.speed, VKControl.maxSpeed);
    expect(VKControl.fromJson(wheel(0))!.speed, VKControl.minSpeed);
    final fast = VKControl.fromJson(wheel(2.5))!;
    expect(VKControl.fromJson(fast.toJson())!.speed, 2.5);
    expect(VKControl.fromJson(wheel())!.toJson(), isNot(contains('speed')));
    // Both orientations share it.
    final moved = fast.store(fast.at(portrait: true), portrait: true);
    expect(moved.at(portrait: true).speed, 2.5);
  });

  for (final size in const [Size(820, 410), Size(393, 852)]) {
    final portrait = size.height > size.width;
    testWidgets(
      'scroll speed can be set, ${portrait ? 'portrait' : 'landscape'}',
      (tester) async {
        const remote = MethodChannel('openremote_native/remote');
        final messenger = tester.binding.defaultBinaryMessenger;
        final wheel = <int>[];
        messenger.setMockMethodCallHandler(remote, (call) async {
          if (call.method == 'viewerStart') {
            return {'id': 'wheel-keys', 'textureId': 1};
          }
          if (call.method == 'viewerInput') {
            final input = (call.arguments as Map)['input'] as Map;
            if (input['kind'] == 'wheel') wheel.add(input['dy'] as int);
          }
          return null;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(remote, null));
        SharedPreferences.setMockInitialValues({});
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          MaterialApp(
            theme: ORTheme.build(brightness: Brightness.dark),
            home: PhoneSessionPage(
              deviceName: 'Keys PC',
              landscape: !portrait,
              remote: const RemoteTarget(
                server: 'https://remote.example.com',
                token: 'test',
                source: 'source',
                target: 'wheel-target',
                platform: 'windows',
              ),
            ),
          ),
        );
        await tester.pump();
        for (final event in [
          {'kind': 'accepted', 'mode': 'control'},
          {'kind': 'video-size', 'width': 1920, 'height': 1080},
        ]) {
          await messenger.handlePlatformMessage(
            remote.name,
            const StandardMethodCodec().encodeMethodCall(
              MethodCall('viewerEvent', {'id': 'wheel-keys', 'event': event}),
            ),
            (_) {},
          );
          await tester.pump();
        }
        await tester.pumpAndSettle();
        Future<void> tap(Finder target) async {
          await tester.tap(target);
          await tester.pumpAndSettle();
        }

        Future<int> scroll() async {
          wheel.clear();
          final slide = await tester.startGesture(
            tester.getCenter(find.byType(ORPadWheel)),
          );
          await slide.moveBy(const Offset(0, 22));
          await slide.moveBy(const Offset(0, 10));
          await slide.up();
          await tester.pumpAndSettle();
          return wheel.last;
        }

        expect(await scroll(), 64);

        await tap(find.byKey(const ValueKey('vk-pill')));
        await tap(find.byKey(const ValueKey('vk-edit-current')));
        await tap(find.byKey(const ValueKey('vk-edit-wheel')));
        final slider = find.byKey(const ValueKey('vk-speed'));
        expect(slider.hitTestable(), findsOneWidget);
        expect(find.byKey(const ValueKey('vk-size')), findsOneWidget);
        // The sheet leaves the strip it changes in view.
        expect(
          find.byKey(const ValueKey('vk-edit-wheel')).hitTestable(),
          findsOneWidget,
        );
        final bar = tester.getRect(slider);
        await tester.dragFrom(bar.center, Offset(bar.width, 0));
        await tester.pumpAndSettle();
        expect(find.text('3.0×'), findsOneWidget);

        await tap(find.byKey(const ValueKey('vk-save')));
        expect(await scroll(), 192);
        final store = await SharedPreferences.getInstance();
        final saved = VKLibrary.decode(store.getString(VKLibrary.storageKey));
        expect(
          saved.layouts.single.controls
              .singleWhere((c) => c.type == VKType.wheel)
              .speed,
          3,
        );
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets('portrait settings use a full-width sheet clear of the key', (
    tester,
  ) async {
    const remote = MethodChannel('openremote_native/remote');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      remote,
      (call) async => call.method == 'viewerStart'
          ? {'id': 'portrait-keys', 'textureId': 1}
          : null,
    );
    addTearDown(() => messenger.setMockMethodCallHandler(remote, null));
    SharedPreferences.setMockInitialValues({});
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: ORTheme.build(brightness: Brightness.dark),
        home: const PhoneSessionPage(
          deviceName: 'Keys PC',
          landscape: false,
          remote: RemoteTarget(
            server: 'https://remote.example.com',
            token: 'test',
            source: 'source',
            target: 'portrait-target',
            platform: 'windows',
          ),
        ),
      ),
    );
    await tester.pump();
    for (final event in [
      {'kind': 'accepted', 'mode': 'control'},
      {'kind': 'video-size', 'width': 1920, 'height': 1080},
    ]) {
      await messenger.handlePlatformMessage(
        remote.name,
        const StandardMethodCodec().encodeMethodCall(
          MethodCall('viewerEvent', {'id': 'portrait-keys', 'event': event}),
        ),
        (_) {},
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
    Future<void> tap(Finder target) async {
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    await tap(find.byKey(const ValueKey('vk-pill')));
    await tap(find.byKey(const ValueKey('vk-edit-current')));
    await tap(find.byKey(const ValueKey('vk-add')));
    final palette = find.byKey(const ValueKey('add'));
    expect(tester.getSize(palette.last).width, greaterThan(350));
    // The key picker replaces the sheet instead of stacking on it.
    await tap(find.byKey(const ValueKey('vk-palette-key')));
    expect(palette, findsNothing);
    await tap(find.text('F'));
    final size = find.byKey(const ValueKey('vk-size'));
    final added = find.byWidgetPredicate(
      (w) =>
          w.key is ValueKey<String> &&
          (w.key! as ValueKey<String>).value.startsWith('vk-edit-c') &&
          w.key != const ValueKey('vk-edit-cursor'),
    );
    if (size.evaluate().isEmpty) await tap(added);
    // A key in the middle keeps clear of the sheet below it.
    expect(
      tester.getRect(added).bottom,
      lessThan(tester.getRect(find.text('Trigger')).top - 80),
    );
    // Moved low, the sheet opens above it.
    await tester.drag(added, const Offset(0, 200));
    await tester.pumpAndSettle();
    expect(tester.getRect(size).bottom, lessThan(tester.getRect(added).top));
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('the toolbar hides from its own button and comes back', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(820, 410);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: ORTheme.build(brightness: Brightness.dark),
        home: const PhoneSessionPage(deviceName: 'Preview', landscape: true),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(ORPadHandle), findsNothing);
    final dock = find.byType(ORSessionDock);
    final viewport = find.byKey(const ValueKey('phone-session-viewport'));
    final shown = tester.getTopLeft(dock);
    final picture = tester.getRect(viewport);

    await tester.tap(find.descendant(of: dock, matching: find.text('Hide')));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(dock).dx, greaterThan(shown.dx));
    // The picture stays where it was.
    expect(tester.getRect(viewport), picture);
    final handle = find.byType(ORPadHandle);
    expect(handle, findsOneWidget);

    await tester.tap(handle);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(dock), shown);
    expect(tester.getRect(viewport), picture);
    expect(handle, findsNothing);
    // It stays until hidden again.
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(dock), shown);
    expect(tester.takeException(), isNull);
  });
}
