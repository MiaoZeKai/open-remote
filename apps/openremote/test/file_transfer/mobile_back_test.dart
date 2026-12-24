// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openremote_app/file_transfer/file_transfer_service.dart';
import 'package:openremote_app/file_transfer/mobile_files_page.dart';
import 'package:openremote_app/pages/session/remote_models.dart';
import 'package:openremote_ui/openremote_ui.dart';

import '../text_fonts.dart';

class _Tree extends FileTransferService {
  _Tree()
    : super(
        const RemoteTarget(
          server: 'https://example.invalid',
          token: 'test',
          source: 'local',
          target: 'remote',
        ),
      ) {
    state = 'connected';
  }

  void loadTabletFolder() {
    remote.shortcuts = [
      for (final name in ['desktop', 'downloads', 'documents'])
        FileEntry({'name': name, 'specialType': name, 'path': '/$name', 'kind': 'dir'}),
      FileEntry({'name': 'Data', 'path': '/data', 'kind': 'drive'}),
    ];
    remote.entries = [
      for (final name in ['Design', 'Reports', 'Screenshots'])
        FileEntry({'name': name, 'path': '/remote/$name', 'kind': 'dir', 'modTime': 1764900000}),
      for (final name in ['Notes.txt', 'Release.zip', 'Preview.png'])
        FileEntry({
          'name': name,
          'path': '/remote/$name',
          'kind': 'file',
          'size': 15360,
          'modTime': 1765000000,
        }),
    ];
    notifyListeners();
  }

  @override
  Future<Map<String, dynamic>> request(
    String kind, [
    Map<String, Object?> params = const {},
  ]) async {
    final path = params['path'] as String;
    if (path == '/bad') throw StateError('unavailable');
    return {
      'list': <String, dynamic>{
        'path': path,
        'parentPath': path.substring(0, path.lastIndexOf('/')),
        'entries': [
          for (var i = 0; i < 40; i++)
            <String, dynamic>{'name': 'dir$i', 'kind': 'dir', 'path': '$path/dir$i'},
        ],
      },
    };
  }
}

Future<_Tree> _open(WidgetTester tester, {TargetPlatform platform = TargetPlatform.android}) async {
  final service = _Tree();
  addTearDown(service.dispose);
  await service.browse(service.remote, '/remote');
  final nav = GlobalKey<NavigatorState>();
  await tester.pumpWidget(
    MaterialApp(
      navigatorKey: nav,
      theme: ORTheme.build(brightness: Brightness.light).copyWith(platform: platform),
      home: const Scaffold(body: Text('outside')),
    ),
  );
  nav.currentState!.push(
    MaterialPageRoute<void>(
      builder: (_) => MobileFilesPage(service: service, deviceName: 'PC'),
    ),
  );
  await tester.pumpAndSettle();
  return service;
}

Future<void> tap(WidgetTester tester, Finder target) async {
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<void> back(WidgetTester tester) async {
  await tester.binding.handlePopRoute();
  await tester.pumpAndSettle();
}

Future<void> gesture(WidgetTester tester, String method, [double progress = 0]) async {
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    SystemChannels.backGesture.name,
    const StandardMethodCodec().encodeMethodCall(
      MethodCall(method, {
        'progress': progress,
        'swipeEdge': 0,
        'touchOffset': [0.0, 100.0],
      }),
    ),
    (_) {},
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('tablet locations follow window width without leaving the folder', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const out = String.fromEnvironment('TABLET_SCREENSHOTS');
    if (out.isNotEmpty) {
      await loadTextFonts();
      await (FontLoader(
        'MaterialIcons',
      )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
    }
    final tree = await _open(tester);
    tree.loadTabletFolder();
    for (final width in [390.0, 680.0, 800.0, 1024.0, 1366.0]) {
      tester.view.physicalSize = Size(width, 820);
      await tester.pumpAndSettle();
      expect(find.text('Preview.png'), findsOneWidget);
      if (out.isNotEmpty && width == 1366) {
        await expectLater(find.byType(MobileFilesPage), matchesGoldenFile('$out/tablet-files.png'));
      }
      expect(tree.remote.path, '/remote');
      expect(find.byType(ORListGroup), width >= 900 ? findsWidgets : findsNothing);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('selection, search, toolbar back, system back, then page exit', (
    tester,
  ) async {
    final pane = (await _open(tester)).remote;
    await tap(tester, find.text('dir0'));
    await tap(tester, find.text('dir1'));
    await tap(tester, find.byIcon(AppIcons.search));
    await tester.longPress(find.text('dir10'));
    await tester.pumpAndSettle();
    expect(pane.selected, isNotEmpty);
    await back(tester);
    expect(pane.selected, isEmpty);
    expect(find.byType(EditableText), findsOneWidget);
    await back(tester);
    expect(find.byType(EditableText), findsNothing);
    expect(pane.path, '/remote/dir0/dir1');
    await tap(tester, find.byTooltip('Back'));
    expect(pane.path, '/remote/dir0');
    await back(tester);
    expect(pane.path, '/remote');
    await back(tester);
    expect(find.text('outside'), findsOneWidget);
  });

  testWidgets(
    'predictive gesture fades only list, cancel preserves path, commit ascends',
    (tester) async {
      final pane = (await _open(tester)).remote;
      await tap(tester, find.text('dir0'));
      double opacity() => tester
          .widget<FadeTransition>(
            find
                .descendant(
                  of: find.byType(MobileFilesPage),
                  matching: find.byType(FadeTransition),
                )
                .first,
          )
          .opacity
          .value;
      await gesture(tester, 'startBackGesture');
      await gesture(tester, 'updateBackGestureProgress', 0.7);
      expect(opacity(), lessThan(1));
      await gesture(tester, 'cancelBackGesture');
      expect(opacity(), 1);
      expect(pane.path, '/remote/dir0');
      await gesture(tester, 'startBackGesture');
      await gesture(tester, 'commitBackGesture');
      expect(pane.path, '/remote');
      expect(find.byType(MobileFilesPage), findsOneWidget);
    },
  );

  testWidgets(
    'breadcrumb restores parent offset and selection and drops skipped visits',
    (tester) async {
      final service = await _open(tester);
      final pane = service.remote;
      final list = find.byType(ListView).last;
      await tester.drag(list, const Offset(0, -600));
      await tester.pumpAndSettle();
      final item = find.text('dir2');
      final y = tester.getTopLeft(item).dy;
      service.select(pane, ['/remote/dir3']);
      await tap(tester, item);
      await tap(tester, find.text('dir0'));
      await tap(tester, find.text('remote'));
      expect(pane.history, isEmpty);
      expect(pane.selected, {'/remote/dir3'});
      expect(tester.getTopLeft(item).dy, closeTo(y, 1));
      await back(tester);
      expect(pane.selected, isEmpty);
      await back(tester);
      expect(find.text('outside'), findsOneWidget);
    },
  );

  testWidgets('iOS edge drag cancels or ascends before route pop', (
    tester,
  ) async {
    final pane = (await _open(tester, platform: TargetPlatform.iOS)).remote;
    await tap(tester, find.text('dir0'));
    for (final dx in [110.0, 600.0, 600.0]) {
      await tester.timedDragFrom(
        const Offset(2, 300),
        Offset(dx, 0),
        const Duration(milliseconds: 600),
      );
      await tester.pumpAndSettle();
      if (dx == 110) {
        expect(pane.path, '/remote/dir0');
      } else {
        expect(pane.path, '/remote');
      }
    }
    expect(find.text('outside'), findsOneWidget);
  });

  test(
    'pane histories are independent and failed navigation leaves them intact',
    () async {
      final service = _Tree();
      addTearDown(service.dispose);
      for (final pane in [service.local, service.remote]) {
        await service.browse(pane, '/${pane.side}');
        await service.browse(pane, '/${pane.side}/dir0', mobile: true);
      }
      await service.browse(service.local, '/bad', mobile: true);
      expect(service.local.history, ['/local']);
      await service.browse(service.remote, '/remote', mobile: true);
      expect(service.remote.history, isEmpty);
      expect(service.local.path, '/local/dir0');
      expect(service.local.history, ['/local']);
    },
  );
}
