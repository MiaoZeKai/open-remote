// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:openremote_app/pages/session/remote_models.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openremote_app/keyboard.dart';
import 'package:openremote_app/mobile_input.dart';
import 'package:openremote_app/pages/keyboard_settings.dart';
import 'package:openremote_app/pages/phone_session.dart';
import 'package:openremote_ui/openremote_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const sessionChannel = MethodChannel('openremote/session_window');

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(sessionChannel, null);
  });

  testWidgets('tablet trackpad pan reaches remote wheel', (tester) async {
    SharedPreferences.setMockInitialValues({});
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(1366, 1024);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    const remote = MethodChannel('openremote_native/remote');
    final messenger = tester.binding.defaultBinaryMessenger;
    final moves = <Map<Object?, Object?>>[];
    messenger.setMockMethodCallHandler(remote, (call) async {
      if (call.method == 'viewerStart') {
        return {'id': 'mobile-edge', 'textureId': 1};
      }
      if (call.method == 'viewerInput') {
        final input = (call.arguments as Map)['input'] as Map<Object?, Object?>;
        if (input['kind'] == 'wheel') moves.add(input);
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(remote, null));

    await tester.pumpWidget(
      MaterialApp(
        theme: ORTheme.build(brightness: Brightness.dark),
        home: const PhoneSessionPage(
          deviceName: 'Remote Mac',
          landscape: true,
          remote: RemoteTarget(
            server: 'https://remote.example.com',
            token: 'test',
            source: 'source',
            target: 'target',
            platform: 'macos',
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
          MethodCall('viewerEvent', {'id': 'mobile-edge', 'event': event}),
        ),
        (_) {},
      );
      await tester.pump();
    }
    await tester.pump(const Duration(seconds: 1)); // let the session chrome animate in
    await tester.pumpAndSettle();

    final picture = tester.getRect(find.byType(Texture));
    final pad = await tester.createGesture(kind: PointerDeviceKind.trackpad);
    await pad.panZoomStart(picture.center);
    await pad.panZoomUpdate(picture.center, pan: const Offset(4, -11));
    await pad.panZoomEnd();
    expect(moves.single['dx'], -4);
    expect(moves.single['dy'], 11);
    await tester.pumpWidget(const SizedBox());
  });

  group('Keyboard mapping reuse (keyboard.dart + MobileKeyPipeline)', () {
    test('keyMapFor maps mobile external keyboard by layout (PC vs Mac)', () {
      final settings = KeyboardSettings();
      settings.toMac[KeyRole.control] = KeyRole.meta;
      settings.toMac[KeyRole.meta] = KeyRole.control;
      settings.toWindows[KeyRole.meta] = KeyRole.control;
      settings.toWindows[KeyRole.control] = KeyRole.meta;

      // PC keyboard on Android controlling Mac -> uses toMac.
      final androidToMac = keyMapFor(
        settings,
        'android',
        'macos',
        layout: ExternalKeyboardLayout.pc,
      );
      expect(mapKey('ControlLeft', androidToMac), 'MetaLeft');
      expect(mapKey('MetaLeft', androidToMac), 'ControlLeft');

      // Auto-detected Apple Magic Keyboard on iOS controlling Windows -> uses toWindows.
      final ipadToWin = keyMapFor(
        settings,
        'ios',
        'windows',
        layout: ExternalKeyboardLayout.auto,
        detectedLayout: inferKeyboardLayout('Apple Magic Keyboard', isIOS: true),
      );
      expect(mapKey('MetaLeft', ipadToWin), 'ControlLeft');
      expect(mapKey('ControlLeft', ipadToWin), 'MetaLeft');

      // Same-layout pair (PC -> Windows) -> identity mapping.
      final pcToWin = keyMapFor(
        settings,
        'android',
        'windows',
        layout: ExternalKeyboardLayout.pc,
      );
      expect(pcToWin, isEmpty);
      expect(mapKey('ControlLeft', pcToWin), 'ControlLeft');
    });

    test('MobileKeyPipeline handles Android substitutions without stuck keys', () {
      final kb = KeyboardSettings();
      final mobile = MobileInputSettings()
        ..androidRightCtrlAsMeta = true
        ..androidRightAltAsEscape = true;
      final pipe = MobileKeyPipeline(
        keyboardSettings: kb,
        mobileSettings: mobile,
        viewerOs: 'android',
        hostOs: 'macos',
      );

      // Right Ctrl -> MetaRight (Cmd on Mac), Right Alt -> Escape.
      final downCtrl = pipe.handle('ControlRight', down: true) as MobileSendKey;
      expect(downCtrl.code, 'MetaRight');
      expect(downCtrl.down, isTrue);

      // Toggle off mid-hold: releasing ControlRight must still release MetaRight!
      mobile.androidRightCtrlAsMeta = false;
      final upCtrl = pipe.handle('ControlRight', down: false) as MobileSendKey;
      expect(upCtrl.code, 'MetaRight');
      expect(upCtrl.down, isFalse);

      // Next press uses regular ControlRight (no longer substituted).
      final nextCtrl = pipe.handle('ControlRight', down: true) as MobileSendKey;
      expect(nextCtrl.code, 'ControlRight');

      final downAlt = pipe.handle('AltRight', down: true) as MobileSendKey;
      expect(downAlt.code, 'Escape');
      final upAlt = pipe.handle('AltRight', down: false) as MobileSendKey;
      expect(upAlt.code, 'Escape');
      expect(upAlt.down, isFalse);

      // Long-press repeat forwards repeat flag cleanly.
      pipe.handle('ArrowRight', down: true);
      final rep =
          pipe.handle('ArrowRight', down: true, repeat: true) as MobileSendKey;
      expect(rep.code, 'ArrowRight');
      expect(rep.repeat, isTrue);
    });

    test('MobileKeyPipeline intercepts Ctrl+Alt+Enter to toggle immersive mouse', () {
      final kb = KeyboardSettings();
      final mobile = MobileInputSettings();
      final pipe = MobileKeyPipeline(
        keyboardSettings: kb,
        mobileSettings: mobile,
        viewerOs: 'android',
        hostOs: 'windows',
      );

      expect(pipe.handle('ControlLeft', down: true), isA<MobileSendKey>());
      expect(pipe.handle('AltLeft', down: true), isA<MobileSendKey>());
      expect(
        pipe.handle('Enter', down: true),
        isA<MobileToggleImmersiveMouse>(),
      );
      // Key-up of Enter is dropped cleanly so no stray Enter reaches the host.
      expect(pipe.handle('Enter', down: false), isA<MobileDropKey>());
      expect(pipe.handle('AltLeft', down: false), isA<MobileSendKey>());
      expect(pipe.handle('ControlLeft', down: false), isA<MobileSendKey>());
    });

    test('Android substitutions do not apply on iOS', () {
      final pipe = MobileKeyPipeline(
        keyboardSettings: KeyboardSettings(),
        mobileSettings: MobileInputSettings()
          ..androidRightCtrlAsMeta = true
          ..androidRightAltAsEscape = true,
        viewerOs: 'ios',
        hostOs: 'macos',
      );
      final ctrl = pipe.handle('ControlRight', down: true) as MobileSendKey;
      expect(ctrl.code, 'ControlRight');
      final alt = pipe.handle('AltRight', down: true) as MobileSendKey;
      expect(alt.code, 'AltRight');
    });
  });

  group('ImmersiveMouseController state machine & relative delta', () {
    test('transitions capture on mouse connect, overlay, background, shortcut, exit', () {
      final calls = <bool>[];
      final controller = ImmersiveMouseController(
        settingEnabled: true,
        forwardHardware: true,
        onCaptureDesiredChanged: calls.add,
      );

      // No mouse connected -> no capture.
      controller.update(sessionControllable: true, appForeground: true);
      expect(controller.shouldCapture, isFalse);
      expect(controller.forcesLocalCursor, isFalse);
      expect(calls, isEmpty);

      // Mouse connected -> captures and forces zero-latency local cursor.
      controller.update(mouseConnected: true);
      expect(controller.shouldCapture, isTrue);
      expect(controller.forcesLocalCursor, isTrue);
      expect(calls, [true]);

      // Opening operations panel releases capture; closing restores it.
      controller.update(overlayOpen: true);
      expect(controller.shouldCapture, isFalse);
      expect(calls, [true, false]);

      controller.update(overlayOpen: false);
      expect(controller.shouldCapture, isTrue);
      expect(calls, [true, false, true]);

      // Moving app to background releases capture; resuming restores it.
      controller.update(appForeground: false);
      expect(controller.shouldCapture, isFalse);
      controller.update(appForeground: true);
      expect(controller.shouldCapture, isTrue);

      // Shortcut toggles capture off & back on.
      expect(controller.toggleByShortcut(), isFalse);
      expect(controller.shouldCapture, isFalse);
      expect(controller.forcesLocalCursor, isFalse);
      expect(controller.toggleByShortcut(), isTrue);
      expect(controller.shouldCapture, isTrue);
      expect(controller.forcesLocalCursor, isTrue);

      // Exiting session releases capture cleanly.
      controller.releaseAll();
      expect(controller.shouldCapture, isFalse);
      expect(controller.forcesLocalCursor, isFalse);
    });

    test('applyRelativeMouseDelta scales by sensitivity and clamps inside 0..1', () {
      final moved = applyRelativeMouseDelta(
        currentCursor: const Offset(0.5, 0.5),
        deltaPx: const Offset(100, -50),
        screenSize: const Size(1000, 500),
        sensitivity: 2.0,
      );
      expect(moved.dx, closeTo(0.7, 0.0001));
      expect(moved.dy, closeTo(0.3, 0.0001));

      final clamped = applyRelativeMouseDelta(
        currentCursor: const Offset(0.95, 0.05),
        deltaPx: const Offset(500, -500),
        screenSize: const Size(1000, 500),
        sensitivity: 1.5,
      );
      expect(clamped, const Offset(1.0, 0.0));
    });

    test('MobileInputSettings persists per-device preferences cleanly', () async {
      SharedPreferences.setMockInitialValues({});
      final first = MobileInputSettings();
      first.update(() {
        first.immersiveMouse = false;
        first.mouseSensitivity = 1.8;
        first.keyboardLayout = ExternalKeyboardLayout.mac;
        first.androidRightCtrlAsMeta = false;
        first.androidRightAltAsEscape = true;
        first.fullKeyboardControl = true;
      });
      await Future<void>.delayed(Duration.zero);

      final second = MobileInputSettings();
      await second.load();
      expect(second.immersiveMouse, isFalse);
      expect(second.mouseSensitivity, closeTo(1.8, 0.001));
      expect(second.keyboardLayout, ExternalKeyboardLayout.mac);
      expect(second.androidRightCtrlAsMeta, isFalse);
      expect(second.androidRightAltAsEscape, isTrue);
      expect(second.fullKeyboardControl, isTrue);
    });
  });

  group('Peripherals UI & shared KeyboardSettings widgets', () {
    Future<void> openPeripherals(
      WidgetTester tester, {
      Map<String, Object?> capabilities = const {},
    }) async {
      SharedPreferences.setMockInitialValues({});
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(sessionChannel, (call) async {
        if (call.method == 'capabilities') return capabilities;
        return null;
      });
      tester.view.physicalSize = const Size(852, 393);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(
          theme: ORTheme.build(brightness: Brightness.dark),
          home: const PhoneSessionPage(
            deviceName: 'Test Mac',
            landscape: true,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.descendant(
          of: find.byType(ORSessionDock),
          matching: find.byIcon(AppIcons.tune),
        ),
      );
      await tester.pumpAndSettle();

      final controls = find.byKey(const ValueKey('session-panel-controls'));
      final peripherals = find.descendant(
        of: controls,
        matching: find.text('Peripherals'),
      );
      await tester.scrollUntilVisible(
        peripherals.hitTestable(),
        140,
        scrollable: find
            .descendant(of: controls, matching: find.byType(Scrollable))
            .first,
      );
      await tester.tap(peripherals);
      await tester.pumpAndSettle();
    }

    testWidgets(
      'shows empty states when no keyboard or mouse is connected on Android',
      (tester) async {
        await openPeripherals(tester);

        expect(find.text('None connected'), findsNWidgets(3)); // keyboard, mouse, controller
        expect(find.text('Microphone'), findsOneWidget);
        expect(find.text('Add to toolbar'), findsOneWidget);

        // Mouse sub-panel empty state + immersive mouse default ON + sensitivity slider.
        await tester.tap(find.text('Mouse'));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('peripherals-mouse-empty')),
          findsOneWidget,
        );
        expect(find.text('No external mouse'), findsOneWidget);
        expect(find.text('Immersive mouse'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('mouse-sensitivity-slider')),
          findsOneWidget,
        );

        // Back to Peripherals -> Keyboard sub-panel.
        await tester.tap(find.byTooltip('Back'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Keyboard').first);
        await tester.pumpAndSettle();

        final kbPanel = find.byKey(
          const ValueKey('session-panel-peripheralsKeyboard'),
        );
        final kbScroll = find
            .descendant(of: kbPanel, matching: find.byType(Scrollable))
            .first;

        expect(
          find.byKey(const ValueKey('peripherals-keyboard-empty')),
          findsOneWidget,
        );
        expect(find.text('No external keyboard'), findsOneWidget);

        await tester.scrollUntilVisible(
          find.text('Key mapping'),
          140,
          scrollable: kbScroll,
        );
        expect(find.text('Key mapping'), findsOneWidget);

        await tester.scrollUntilVisible(
          find.text('Right Alt → Esc'),
          140,
          scrollable: kbScroll,
        );
        expect(find.text('Right Alt → Esc'), findsOneWidget);

        await tester.scrollUntilVisible(
          find.text('Full keyboard control'),
          140,
          scrollable: kbScroll,
        );
        expect(find.text('Full keyboard control'), findsOneWidget);
        await tester.scrollUntilVisible(
          find.text('Off'),
          140,
          scrollable: kbScroll,
        );
        expect(find.text('Off'), findsOneWidget);

        // Tapping Full keyboard control opens privacy disclosure dialog before system settings.
        await tester.scrollUntilVisible(
          find.text('Full keyboard control').hitTestable(),
          -140,
          scrollable: kbScroll,
        );
        await tester.tap(find.text('Full keyboard control'));
        await tester.pumpAndSettle();
        expect(find.text('About Full Keyboard Control'), findsOneWidget);
        expect(find.text('Open System Settings'), findsOneWidget);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );

    testWidgets(
      'shows connected device names and hides Android accessibility on iOS',
      (tester) async {
        await openPeripherals(
          tester,
          capabilities: const {
            'keyboard': 'Apple Magic Keyboard',
            'mouse': 'Logitech MX Master 3',
            'keyboards': [
              {
                'id': 'gckb-0',
                'name': 'Apple Magic Keyboard',
                'layout': 'macos',
              },
            ],
            'mice': [
              {'id': 'gcm-0', 'name': 'Logitech MX Master 3'},
            ],
          },
        );

        expect(find.text('Apple Magic Keyboard'), findsOneWidget);
        expect(find.text('Logitech MX Master 3'), findsOneWidget);

        await tester.tap(find.text('Keyboard').first);
        await tester.pumpAndSettle();
        expect(find.text('Apple Magic Keyboard'), findsOneWidget);
        final kbPanel = find.byKey(
          const ValueKey('session-panel-peripheralsKeyboard'),
        );
        final kbScroll = find
            .descendant(of: kbPanel, matching: find.byType(Scrollable))
            .first;
        await tester.scrollUntilVisible(
          find.text('Key mapping'),
          140,
          scrollable: kbScroll,
        );
        expect(find.text('Key mapping'), findsOneWidget);
        // iOS hides Android-only Full keyboard control and Android substitutions.
        expect(find.text('Full keyboard control'), findsNothing);
        expect(find.text('Accessibility service'), findsNothing);
        expect(find.text('Right Alt → Esc'), findsNothing);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );

    testWidgets(
      'MobileKeyboardSettingsPage edits shared KeyboardSettings storage',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(420, 840);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final shared = KeyboardSettings();
        await tester.pumpWidget(
          MaterialApp(
            theme: ORTheme.build(brightness: Brightness.light),
            home: MobileKeyboardSettingsPage(settings: shared),
          ),
        );
        await tester.pumpAndSettle();

        // Desktop-only local/system shortcut groups are hidden on mobile.
        expect(find.text('This computer'), findsNothing);
        // Both cross-OS map groups are available on mobile.
        expect(find.text('External keyboard layout'), findsOneWidget);
        expect(
          find.text('Key mapping when controlling Windows'),
          findsOneWidget,
        );
        await tester.scrollUntilVisible(
          find.text('Key mapping when controlling a Mac'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        expect(find.text('Key mapping when controlling a Mac'), findsOneWidget);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );
  });
}
