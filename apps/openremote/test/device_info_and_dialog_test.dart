// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openremote_app/main.dart';
import 'package:openremote_app/assist_dialogs.dart';
import 'package:openremote_app/device_actions.dart';
import 'package:openremote_app/file_transfer/conflict_dialog.dart';
import 'package:openremote_app/file_transfer/file_common.dart';
import 'package:openremote_app/file_transfer/file_transfer_service.dart';
import 'package:openremote_app/mock.dart';
import 'package:openremote_app/pages/all_devices.dart';
import 'package:openremote_app/pages/device_detail.dart';
import 'package:openremote_app/pages/device_info.dart';
import 'package:openremote_app/state.dart';
import 'package:openremote_client/openremote_client.dart';
import 'package:openremote_ui/openremote_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'text_fonts.dart';

const _phone = Size(360, 792);

Future<void> _loadAppFonts() async {
  await loadTextFonts();
}

Future<void> _bootPhone(WidgetTester tester, {Size size = _phone}) async {
  SharedPreferences.setMockInitialValues({});
  AppState.demoMode = true;
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(const OpenRemoteApp());
  await tester.pumpAndSettle();
}

void _expectSingleLineText(WidgetTester tester, String label) {
  final finder = find.text(label);
  expect(finder, findsAtLeastNWidgets(1), reason: 'missing "$label"');
  for (final element in finder.evaluate()) {
    final paragraph = element.renderObject;
    if (paragraph is RenderParagraph) {
      final boxes = paragraph.getBoxesForSelection(
        TextSelection(baseOffset: 0, extentOffset: label.length),
      );
      expect(boxes, isNotEmpty, reason: 'no glyph boxes for "$label"');
      final firstTop = boxes.first.top;
      for (final box in boxes) {
        expect(
          box.top,
          closeTo(firstTop, 0.5),
          reason: '"$label" wrapped onto multiple lines',
        );
      }
    }
  }
}

void _expectEllipsizedBoldName(WidgetTester tester, String name) {
  final finder = find.text(name);
  expect(finder, findsOneWidget, reason: 'missing "$name"');
  final widget = tester.widget<Text>(finder);
  expect(widget.maxLines, 1);
  expect(widget.overflow, TextOverflow.ellipsis);
  expect(
    (widget.style?.fontWeight?.value ?? 0),
    greaterThanOrEqualTo(FontWeight.w600.value),
  );
  final paragraph = tester.renderObject<RenderParagraph>(finder);
  expect(paragraph.getBoxesForSelection(const TextSelection(baseOffset: 0, extentOffset: 1)), isNotEmpty);
  // Single line height even when ellipsized.
  final firstLineHeight = paragraph
      .getBoxesForSelection(const TextSelection(baseOffset: 0, extentOffset: 1))
      .first
      .bottom;
  expect(paragraph.size.height, lessThanOrEqualTo(firstLineHeight * 1.4));
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await _loadAppFonts();
  });

  group('phone DeviceInfoPage open device home', () {
    testWidgets('from AllDevices enters online and offline device homes', (
      tester,
    ) async {
      await _bootPhone(tester);
      await tester.tap(find.text('全部设备'));
      await tester.pumpAndSettle();
      expect(find.byType(AllDevicesPage), findsOneWidget);

      for (final name in ['WIN-OFFICE-PC', 'HOME-GAMING']) {
        final row = find.widgetWithText(ORDeviceRow, name);
        await tester.ensureVisible(row);
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(of: row, matching: find.byTooltip('设备信息')),
        );
        await tester.pumpAndSettle();
        expect(find.byType(DeviceInfoPage), findsOneWidget);
        expect(find.text('进入设备主页'), findsOneWidget);

        await tester.tap(find.text('进入设备主页'));
        await tester.pumpAndSettle();
        expect(find.byType(DeviceDetailPage), findsOneWidget);
        expect(find.byType(DeviceInfoPage), findsNothing);
        expect(find.byType(ORDeviceHeroCard), findsOneWidget);
        expect(find.text(name), findsWidgets);

        await tester.tap(find.byTooltip('返回').last);
        await tester.pumpAndSettle();
        expect(find.byType(AllDevicesPage), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('from DeviceDetail top-right menu pops back to DeviceDetail', (
      tester,
    ) async {
      await _bootPhone(tester);
      // Expand offline group and verify offline device card -> detail -> info -> back to detail.
      final offlineGroup = find.byKey(const ValueKey('offline-devices'));
      await tester.scrollUntilVisible(
        offlineGroup,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('离线设备').first);
      await tester.pumpAndSettle();
      final offlineCard = find.text('HOME-GAMING').first;
      await tester.scrollUntilVisible(
        offlineCard,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(offlineCard);
      await tester.pumpAndSettle();
      expect(find.byType(DeviceDetailPage), findsOneWidget);

      await tester.tap(find.byTooltip('更多'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('设备详情'));
      await tester.pumpAndSettle();
      expect(find.byType(DeviceInfoPage), findsOneWidget);

      await tester.tap(find.text('进入设备主页'));
      await tester.pumpAndSettle();
      expect(find.byType(DeviceDetailPage), findsOneWidget);
      expect(find.byType(DeviceInfoPage), findsNothing);
      expect(find.text('HOME-GAMING'), findsWidgets);
      expect(tester.takeException(), isNull);
    });

    testWidgets('stacked above DeviceDetail (deep link shape) returns to DeviceDetail', (
      tester,
    ) async {
      AppState.demoMode = true;
      final state = AppState(appearance: ORAppearance());
      addTearDown(state.dispose);
      final dev = mockDevices.firstWhere((d) => d.id == 'win-office');
      final nav = GlobalKey<NavigatorState>();
      tester.view.physicalSize = _phone;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: nav,
          locale: const Locale('zh'),
          supportedLocales: const [Locale('zh')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          theme: ORTheme.build(brightness: Brightness.light),
          builder: (context, child) => AppScope(state: state, child: child!),
          home: const Scaffold(body: Text('root')),
        ),
      );
      nav.currentState!.push(
        MaterialPageRoute<void>(
          builder: (ctx) => Scaffold(
            body: DeviceDetailPage(
              device: dev,
              onBack: () => Navigator.pop(ctx),
            ),
          ),
        ),
      );
      nav.currentState!.push(
        MaterialPageRoute<void>(builder: (_) => DeviceInfoPage(device: dev)),
      );
      await tester.pumpAndSettle();
      expect(find.byType(DeviceInfoPage), findsOneWidget);

      await tester.tap(find.text('进入设备主页'));
      await tester.pumpAndSettle();
      expect(find.byType(DeviceDetailPage), findsOneWidget);
      expect(find.byType(DeviceInfoPage), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('phone dialog titles and buttons do not break awkwardly', () {
    Future<BuildContext> pumpHost(
      WidgetTester tester, {
      Size size = _phone,
      double textScale = 1.0,
    }) async {
      AppState.demoMode = true;
      final state = AppState(appearance: ORAppearance());
      addTearDown(state.dispose);
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      late BuildContext hostContext;
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('zh'),
          supportedLocales: const [Locale('zh')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          theme: ORTheme.build(brightness: Brightness.light),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(textScale)),
            child: AppScope(state: state, child: child!),
          ),
          home: Builder(
            builder: (context) {
              hostContext = context;
              return const Scaffold(body: SizedBox.shrink());
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      return hostContext;
    }

    testWidgets('delete device dialog uses short title, bold ellipsized name and single-line buttons', (
      tester,
    ) async {
      final ctx = await pumpHost(tester);
      for (final name in [
        'Example-Design-Notebook',
        'Example-Design-Notebook-Super-Long-Device-Name-For-Ellipsis-Check',
      ]) {
        final dev = MockDevice(
          id: 'demo-notebook',
          name: name,
          platform: ORDevicePlatform.macos,
          presence: ORPresence.online,
          os: 'macOS 26.5.1',
        );
        showDeleteDeviceDialog(ctx, dev);
        await tester.pumpAndSettle();

        _expectSingleLineText(tester, '删除设备？');
        _expectEllipsizedBoldName(tester, name);
        expect(
          tester.getTopLeft(find.text(name)).dy,
          lessThan(tester.getTopLeft(find.textContaining('设备会从此账号移除')).dy),
        );
        _expectSingleLineText(tester, '取消');
        _expectSingleLineText(tester, '删除');
        expect(tester.takeException(), isNull);

        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();
      }
    });

    testWidgets('remove favorite, rename, file delete and 3-button dialogs stay single-line', (
      tester,
    ) async {
      final ctx = await pumpHost(tester, size: const Size(320, 720), textScale: 1.2);
      const fav = FavoriteDevice(
        assistId: '123456789',
        alias: 'Example-Design-Notebook-Ultra-Long-Favorite-Name',
        name: 'Example-Design-Notebook-Ultra-Long-Favorite-Name',
        platform: 'macos',
        online: true,
        busy: false,
        acceptsAssist: true,
        hasSavedCode: false,
      );
      showRemoveFavoriteDialog(ctx, fav);
      await tester.pumpAndSettle();
      _expectSingleLineText(tester, '移除收藏？');
      _expectEllipsizedBoldName(tester, fav.displayName);
      expect(
        tester.getTopLeft(find.text(fav.displayName)).dy,
        lessThan(tester.getTopLeft(find.textContaining('移除后仅从收藏列表删除')).dy),
      );
      _expectSingleLineText(tester, '取消');
      _expectSingleLineText(tester, '移除');
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();

      showRenameDeviceDialog(ctx, mockDevices[1]);
      await tester.pumpAndSettle();
      _expectSingleLineText(tester, '取消');
      _expectSingleLineText(tester, '保存');
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();

      askName(ctx, title: '重命名', initial: 'report.pdf');
      await tester.pumpAndSettle();
      _expectSingleLineText(tester, '取消');
      _expectSingleLineText(tester, '好');
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();

      showOUDialog<void>(
        ctx,
        builder: (dCtx) => ORDialog(
          title: '确认',
          actions: [
            ORButton(
              label: '取消',
              variant: ORButtonVariant.secondary,
              onPressed: () => Navigator.pop(dCtx),
            ),
            ORButton(
              label: '确定',
              onPressed: () => Navigator.pop(dCtx),
            ),
            ORButton(
              label: '重命名',
              variant: ORButtonVariant.secondary,
              onPressed: () => Navigator.pop(dCtx),
            ),
          ],
          child: const Text('测试按钮不换行'),
        ),
      );
      await tester.pumpAndSettle();
      _expectSingleLineText(tester, '取消');
      _expectSingleLineText(tester, '确定');
      _expectSingleLineText(tester, '重命名');
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();

      confirmDelete(ctx, '永久删除远端的 1 个项目？');
      await tester.pumpAndSettle();
      _expectSingleLineText(tester, '取消');
      _expectSingleLineText(tester, '删除');
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();

      showOUDialog<ConflictAnswer>(
        ctx,
        builder: (_) => ConflictDialog(
          folder: 'Desktop',
          incoming: FileEntry(const {
            'path': '/a.txt',
            'name': 'a.txt',
            'kind': 'file',
            'size': 12,
            'modTime': 1700000000,
          }),
          existing: FileEntry(const {
            'path': '/a.txt',
            'name': 'a.txt',
            'kind': 'file',
            'size': 24,
            'modTime': 1700000000,
          }),
          remaining: 1,
        ),
      );
      await tester.pumpAndSettle();
      _expectSingleLineText(tester, '跳过');
      _expectSingleLineText(tester, '保留两者');
      _expectSingleLineText(tester, '替换');
      expect(tester.takeException(), isNull);
    });
  });
}
