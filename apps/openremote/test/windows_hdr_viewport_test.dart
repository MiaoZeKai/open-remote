// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openremote_app/pages/session/windows_hdr_viewport.dart';
import 'package:openremote_native/openremote_native.dart';

void main() {
  testWidgets(
    'Windows HDR viewport tracks physical bounds and Flutter overlays',
    (tester) async {
      const channel = MethodChannel('openremote_native/remote');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final viewports = <Map<Object?, Object?>>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'viewerStart') {
          return {'id': 'windows-hdr-viewport', 'textureId': 7};
        }
        if (call.method == 'viewerHdrViewport') {
          viewports.add((call.arguments as Map).cast<Object?, Object?>());
        }
        return null;
      });
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final viewer = await ORRemoteViewer.start(
        server: 'http://127.0.0.1',
        token: 'fixture',
        source: 'viewer',
        target: 'host',
      );
      final overlay = GlobalKey();
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          home: Stack(
            children: [
              Positioned(
                top: 10,
                left: 20,
                width: 160,
                height: 120,
                child: WindowsHdrViewport(
                  viewer: viewer,
                  visible: true,
                  exclusions: [overlay],
                  child: const Tooltip(
                    message: 'tip',
                    child: SizedBox.expand(),
                  ),
                ),
              ),
              Positioned(
                top: 100,
                left: 90,
                width: 160,
                height: 60,
                child: SizedBox.expand(key: overlay),
              ),
            ],
          ),
        ),
      );
      expect(viewports.last, {
        'id': viewer.id,
        'left': 40,
        'top': 20,
        'right': 360,
        'bottom': 260,
        'exclude': [
          {'left': 180, 'top': 200, 'right': 360, 'bottom': 260},
        ],
      });

      // A toast: in the overlay, centred in a strip across the window.
      final toast = OverlayEntry(
        builder: (_) => const Positioned(
          left: 0,
          right: 0,
          top: 20,
          child: Center(
            child: DecoratedBox(
              decoration: BoxDecoration(color: Colors.black),
              child: SizedBox(width: 1100, height: 30),
            ),
          ),
        ),
      );
      navigator.currentState!.overlay!.insert(toast);
      await tester.pump();
      await tester.pump();
      expect(viewports.last['exclude'], [
        {'left': 180, 'top': 200, 'right': 360, 'bottom': 260},
        {'left': 100, 'top': 40, 'right': 360, 'bottom': 100},
      ]);
      toast.remove();
      // A tooltip: an overlay child of this very page.
      final tooltip = tester.state<TooltipState>(find.byType(Tooltip));
      tooltip.ensureTooltipVisible();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
      expect(viewports.last['exclude'], hasLength(2));
      Tooltip.dismissAllToolTips();
      await tester.pumpAndSettle();
      await tester.pump();
      await tester.pump();
      expect(viewports.last['exclude'], hasLength(1));

      navigator.currentState!.push(
        DialogRoute<void>(
          context: navigator.currentContext!,
          builder: (_) => const SizedBox(),
        ),
      );
      await tester.pumpAndSettle();
      expect(viewports.last, {'id': viewer.id});
      navigator.currentState!.pop();
      await tester.pumpAndSettle();
      expect(viewports.last['right'], 360);

      // A picture larger than its area keeps its size; the rest is cut off.
      final area = GlobalKey();
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Stack(
            children: [
              Positioned(
                top: 10,
                left: 20,
                width: 160,
                height: 120,
                child: Stack(
                  key: area,
                  children: [
                    Positioned(
                      top: -5.5,
                      left: -30,
                      width: 300.5,
                      height: 200,
                      child: WindowsHdrViewport(
                        viewer: viewer,
                        visible: true,
                        exclusions: const [],
                        clip: area,
                        child: const SizedBox.expand(),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
      await tester.pump();
      expect(viewports.last, {
        'id': viewer.id,
        'left': -20,
        'top': 9,
        'right': 581,
        'bottom': 409,
        'exclude': [
          {'left': -20, 'top': 9, 'right': 581, 'bottom': 20},
          {'left': -20, 'top': 260, 'right': 581, 'bottom': 409},
          {'left': -20, 'top': 9, 'right': 40, 'bottom': 409},
          {'left': 360, 'top': 9, 'right': 581, 'bottom': 409},
        ],
      });
      await tester.pumpWidget(const SizedBox());
      expect(viewports.last, {'id': viewer.id});
    },
  );
}
