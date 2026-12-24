// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'package:flutter/foundation.dart'
    show kIsWeb, LicenseEntry, LicenseEntryWithLineBreaks, LicenseRegistry;
import 'package:flutter/services.dart' show AssetManifest, rootBundle;
import 'package:material_ui/material_ui.dart';
import 'package:openremote_ui/openremote_ui.dart';

import 'strings.dart';

const licenseDisplayName = 'GPLv3';
const attributionPhrase = 'Powered by OpenRemote';
const attributionCopyright = 'Copyright (c) 2026 pepedd864';
const sourceUrl = 'https://github.com/pepedd864/open-remote';

/// Flutter supplies its own package notices. Add bundled non-Dart dependencies.
Stream<LicenseEntry> bundledLicenses() async* {
  final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
  for (final path in manifest.listAssets().toList()..sort()) {
    if (!(path.startsWith('assets/legal/') && path.endsWith('.txt')) &&
        !(path.startsWith('assets/terminal/') &&
            path.endsWith('-LICENSE.txt'))) {
      continue;
    }
    final name = path
        .split('/')
        .last
        .replaceFirst(RegExp(r'(-LICENSE)?\.txt$'), '');
    final label = switch (name) {
      'font' => 'JetBrains Mono',
      'LGPL-2.1' => 'FFmpeg (LGPL-2.1-or-later)',
      'Go' => 'Go, Pion, MttVDD & ViGEm',
      'xterm' => 'xterm.js',
      _ => name,
    };
    yield LicenseEntryWithLineBreaks([
      label,
    ], await rootBundle.loadString(path));
  }
}

bool _registered = false;

void showOpenRemoteLicenses(BuildContext context, {required bool phone}) {
  if (!_registered) {
    LicenseRegistry.addLicense(bundledLicenses);
    _registered = true;
  }
  if (phone) {
    Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => const _Licenses(phone: true)),
    );
    return;
  }

  showOUDialog<void>(
    context,
    builder: (context) => ORDialog(
      width: 600,
      closeTooltip: S.of(context).close,
      scrollBody: false,
      padding: EdgeInsets.zero,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(ORRadius.xl),
        // The first route has no back arrow. LicensePage still manages its
        // own detail routes and the dialog supplies the close button.
        child: Navigator(
          onGenerateRoute: (_) => MaterialPageRoute<void>(
            builder: (_) => const _Licenses(phone: false),
          ),
        ),
      ),
    ),
  );
}

class _Licenses extends StatelessWidget {
  const _Licenses({required this.phone});

  final bool phone;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = context.or.colors;
    final t = context.or.text;
    final glass = phone && ORGlassBarScope.enabled(context);
    // LicensePage owns both AppBars. Scope the compact page header style
    // to this route, including the package detail and its back navigation.
    return Theme(
      data: theme.copyWith(
        appBarTheme: theme.appBarTheme.copyWith(
          toolbarHeight: phone ? ORHeaderSize.compact : 56,
          centerTitle: true,
          elevation: 0,
          scrolledUnderElevation: 0,
          surfaceTintColor: Colors.transparent,
          backgroundColor: phone
              ? c.background
              : Color.lerp(c.surface, c.surfaceRaised, c.darkFactor),
          foregroundColor: c.textPrimary,
          leadingWidth: phone
              ? ORGlassBarButton.leadingWidth(context) ?? 40
              : 56,
          titleTextStyle: phone
              ? t.title.copyWith(
                  fontSize: 17,
                  height: 22 / 17,
                  fontWeight: FontWeight.w400,
                )
              : t.headline,
        ),
        actionIconTheme: glass
            ? ActionIconThemeData(
                backButtonIconBuilder: (iconContext) {
                  final back = iconContext
                      .findAncestorWidgetOfExactType<BackButton>();
                  return ORGlassBarButton(
                    label: S.of(iconContext).back,
                    symbol: 'chevron.backward',
                    onPressed:
                        back?.onPressed ??
                        () => Navigator.of(iconContext).maybePop(),
                    fallback: const Icon(AppIcons.backIos, size: 20),
                  );
                },
              )
            : theme.actionIconTheme,
        iconButtonTheme: glass
            ? IconButtonThemeData(
                style: IconButton.styleFrom(
                  padding: EdgeInsets.zero,
                  fixedSize: const Size.square(44),
                ),
              )
            : theme.iconButtonTheme,
      ),
      child: LicensePage(
        applicationName: 'OpenRemote',
        applicationIcon: const ORBrandMark(size: 48),
        applicationLegalese:
            '$attributionCopyright\n$licenseDisplayName\n$sourceUrl${kIsWeb ? '\n\n${S.of(context).webFontNotice}' : ''}',
      ),
    );
  }
}
