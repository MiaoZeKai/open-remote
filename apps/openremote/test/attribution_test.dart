// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openremote_app/attribution.dart';
import 'package:openremote_app/dialogs/update_about_dialogs.dart';
import 'package:openremote_ui/openremote_ui.dart';

void main() {
  testWidgets(
    'bundled license texts include both original work and third parties',
    (tester) async {
      final texts = <String, String>{};
      final entries = await tester.runAsync(() => bundledLicenses().toList());
      for (final license in entries!) {
        texts[license.packages.single] = license.paragraphs
            .map((p) => p.text)
            .join(' ');
      }
      expect(texts['OpenRemote'], contains('GNU GENERAL PUBLIC LICENSE'));
      expect(texts['OpenRemote'], contains('Version 3, 29 June 2007'));
      expect(texts['OpenRemote'], contains('GPL-3.0-only'));
      expect(texts['OpenRemote'], contains('GPLv3 section 7(b)'));
      expect(texts['OpenRemote'], contains(attributionCopyright));
      expect(texts['AirHand'], contains('sqlpxc'));
      expect(texts['Snug'], contains('AoyamaShou'));
      expect(texts['openuur'], contains('Jel1ySpot'));
      final native = texts['Go, Pion, MttVDD & ViGEm'];
      expect(native, contains('github.com/pion/webrtc'));
      expect(native, contains('ViGEmBus 1.22.0'));
      expect(texts['JetBrains Mono'], contains('SIL Open Font License'));
      expect(texts['xterm.js'], contains('Christopher Jeffrey'));
      expect(
        texts['FFmpeg (LGPL-2.1-or-later)'],
        contains('GNU LESSER GENERAL PUBLIC LICENSE'),
      );
    },
  );

  for (final platform in [
    TargetPlatform.android,
    TargetPlatform.iOS,
    TargetPlatform.macOS,
    TargetPlatform.windows,
  ]) {
    testWidgets(
      'About opens the original license list with the correct header on $platform',
      (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        final phone =
            platform == TargetPlatform.android ||
            platform == TargetPlatform.iOS;
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = phone
            ? const Size(390, 844)
            : const Size(844, 574);
        addTearDown(() {
          debugDefaultTargetPlatformOverride = null;
          tester.view.reset();
        });
        await tester.pumpWidget(
          MaterialApp(
            theme: ORTheme.build(
              brightness: phone ? Brightness.light : Brightness.dark,
            ),
            home: phone
                ? const AboutPage()
                : const Scaffold(body: AboutContent()),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text(attributionPhrase), findsOneWidget);
        expect(find.text(phone ? 'GPLv3' : '·  GPLv3'), findsOneWidget);
        expect(find.textContaining('GPL-3.0-only'), findsNothing);
        expect(find.text('GitHub'), findsOneWidget);
        expect(find.textContaining(sourceUrl), findsNothing);
        if (phone) {
          expect(find.text(attributionCopyright), findsOneWidget);
        } else {
          expect(
            find.widgetWithText(ORButton, 'Licenses and credits'),
            findsOneWidget,
          );
        }
        await tester.ensureVisible(find.text('Licenses and credits'));
        await tester.tap(find.text('Licenses and credits'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 550));
        final page = find.byType(LicensePage);
        expect(page, findsOneWidget);
        final header = tester.widget<LicensePage>(page).applicationLegalese;
        expect(header, contains('\nGPLv3\n'));
        expect(header, isNot(contains('GPL-3.0-only')));
        expect(header, contains(sourceUrl));
        expect(header, isNot(contains('fonts')));
        final bar = find.descendant(of: page, matching: find.byType(AppBar));
        expect(tester.getSize(bar).height, phone ? ORHeaderSize.compact : 56);
        expect(Theme.of(tester.element(bar)).appBarTheme.centerTitle, isTrue);
        if (phone) {
          expect(find.byType(ORDialog), findsNothing);
          await tester.tap(find.byType(BackButton));
        } else {
          expect(
            find.ancestor(of: page, matching: find.byType(ORDialog)),
            findsOneWidget,
          );
          expect(find.byType(BackButton), findsNothing);
          expect(tester.getTopLeft(bar).dy, greaterThan(40));
          await tester.tap(find.byTooltip('Close'));
        }
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 550));
        expect(page, findsNothing);
        expect(find.byType(AboutContent), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
