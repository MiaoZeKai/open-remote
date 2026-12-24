// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'package:flutter/foundation.dart' show kIsWeb, TargetPlatform, defaultTargetPlatform;
import 'package:material_ui/material_ui.dart';
import 'package:openremote_ui/openremote_ui.dart';

import '../logging/export_tile.dart';
import '../dialogs.dart' show showUpdateDialog;
import '../macos_app.dart';
import '../state.dart';
import '../strings.dart';
import 'keyboard_settings.dart';
import 'login.dart';
import 'macos_general_settings.dart';
import 'video_settings.dart';
import 'windows_general_settings.dart';

List<ORSegment<ThemeMode>> _themeOptions(S s) => [
  ORSegment(
    value: ThemeMode.system,
    label: s.followSystem,
    icon: Icons.brightness_auto_outlined,
  ),
  ORSegment(
    value: ThemeMode.light,
    label: s.light,
    icon: Icons.light_mode_outlined,
  ),
  ORSegment(
    value: ThemeMode.dark,
    label: s.dark,
    icon: Icons.dark_mode_outlined,
  ),
];

List<ORSegment<String>> _languageOptions(S s) => [
  ORSegment(value: 'system', label: s.followSystem),
  const ORSegment(value: 'zh', label: '中文'),
  const ORSegment(value: 'en', label: 'English'),
];

/// Theme mode, accent and language in the desktop settings window.
class AppearanceSection extends StatelessWidget {
  const AppearanceSection({
    super.key,
    required this.appearance,
    this.framed = true,
  });
  final ORAppearance appearance;
  final bool framed;

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final c = context.or.colors;
    Widget block(String title, Widget child) => Padding(
      padding: const EdgeInsets.all(ORSpace.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(title, style: context.or.text.body),
          const SizedBox(height: ORSpace.md),
          child,
        ],
      ),
    );
    return ListenableBuilder(
      listenable: appearance,
      builder: (context, _) => ORListGroup(
        header: framed ? s.appearance : null,
        children: [
          block(
            s.themeMode,
            ORSegmented<ThemeMode>(
              value: appearance.themeMode,
              onChanged: (v) => appearance.themeMode = v,
              segments: _themeOptions(s),
            ),
          ),
          block(
            s.accentColor,
            ORColorSwatchPicker(
              colors: [
                for (final a in ORAccent.values) a.resolve(c.brightness),
              ],
              selected: appearance.accent.index,
              onSelected: (i) => appearance.accent = ORAccent.values[i],
            ),
          ),
          block(
            s.language,
            ORSegmented<String>(
              value: appearance.locale?.languageCode ?? 'system',
              onChanged: (v) =>
                  appearance.locale = v == 'system' ? null : Locale(v),
              segments: _languageOptions(s),
            ),
          ),
        ],
      ),
    );
  }
}

/// Toggles that move the app between states (signed out, controlled ...).
class DemoSection extends StatelessWidget {
  const DemoSection({super.key});

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final g = AppScope.of(context);
    return ORListGroup(
      header: s.demo,
      footer: s.demoHint,
      children: [
        ORListRow(
          icon: AppIcons.person,
          title: s.demoLoggedIn,
          trailing: ORSwitch(
            value: g.loggedIn,
            onChanged: (v) => g.loggedIn = v,
          ),
        ),
        ORListRow(
          icon: AppIcons.screenShare,
          title: s.demoControlled,
          trailing: ORSwitch(
            value: g.controlled,
            onChanged: (v) => g.controlled = v,
          ),
        ),
        ORListRow(
          icon: AppIcons.connectedTv,
          title: s.demoControlling,
          trailing: ORSwitch(
            value: g.controllingId != null,
            onChanged: (v) => g.controllingId = v ? 'win-office' : null,
          ),
        ),
        ORListRow(
          icon: AppIcons.systemUpdate,
          title: s.demoUpdate,
          trailing: ORSwitch(
            value: g.updateAvailable,
            onChanged: (v) => g.updateAvailable = v,
          ),
        ),
      ],
    );
  }
}

final _settingsRoutes = Expando<Route<void>>();

Future<void> openMobileSettings(BuildContext context, ORAppearance appearance) async {
  final navigator = Navigator.of(context);
  if (_settingsRoutes[navigator]?.isActive == true) return;
  final route = MaterialPageRoute<void>(
    builder: (_) => SettingsPage(appearance: appearance),
  );
  _settingsRoutes[navigator] = route;
  await navigator.push(route);
}

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key, required this.appearance});

  final ORAppearance appearance;

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final g = AppScope.of(context);
    final c = context.or.colors;
    return Scaffold(
      backgroundColor: c.background,
      appBar: ORTopBar.page(compact: true, title: Text(s.settings)),
      body: SafeArea(
        top: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(
                ORSpace.lg,
                ORSpace.lg,
                ORSpace.lg,
                ORSpace.xl,
              ),
              children: [
                _PhoneAppearance(appearance: appearance),
                const SizedBox(height: ORSpace.lg),
                const _GeneralGroup(),
                const VideoSettings(),
                if (g.updates.supported && !AppState.demoMode) ...[
                  const SizedBox(height: ORSpace.lg),
                  _SettingsGroup(
                    rows: [
                      ORListRow(
                        plainIcon: true,
                        icon: Icons.system_update_alt_rounded,
                        title: s.checkUpdate,
                        showChevron: true,
                        trailing: g.updateAvailable
                            ? Container(
                                key: const ValueKey('settings-update-dot'),
                                width: 8,
                                height: 8,
                                decoration: BoxDecoration(
                                  color: c.danger,
                                  shape: BoxShape.circle,
                                ),
                              )
                            : null,
                        onTap: () => showUpdateDialog(context),
                      ),
                    ],
                  ),
                ],

                if (AppState.demoMode) ...[
                  const SizedBox(height: ORSpace.xl),
                  const DemoSection(),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SettingsGroup extends StatelessWidget {
  const _SettingsGroup({this.header, required this.rows});

  final String? header;
  final List<Widget> rows;

  @override
  Widget build(BuildContext context) {
    final t = context.or.text;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (header != null)
          Padding(
            padding: const EdgeInsets.only(
              left: ORSpace.xs,
              bottom: ORSpace.sm,
            ),
            child: Semantics(
              header: true,
              child: Text(
                header!,
                style: t.label.copyWith(fontWeight: FontWeight.w400),
              ),
            ),
          ),
        Material(
          color: context.or.colors.surface,
          borderRadius: BorderRadius.circular(context.or.metrics.cardRadius),
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              for (var i = 0; i < rows.length; i++) ...[
                if (i > 0) const ORDivider(indent: ORListRow.plainIconIndent),
                rows[i],
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _PhoneAppearance extends StatelessWidget {
  const _PhoneAppearance({required this.appearance});

  final ORAppearance appearance;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: appearance,
      builder: (context, _) {
        final s = S.of(context);
        final accents = {
          for (final accent in ORAccent.values)
            accent: accent.resolve(context.or.colors.brightness),
        };
        return _SettingsGroup(
          header: s.appearance,
          rows: [
            _choiceRow(
              context,
              title: s.themeMode,
              icon: Icons.contrast_rounded,
              options: _themeOptions(s),
              selected: appearance.themeMode,
              onChanged: (value) => appearance.themeMode = value,
            ),
            _choiceRow(
              context,
              title: s.accentColor,
              icon: Icons.palette_outlined,
              options: [
                for (final accent in ORAccent.values)
                  ORSegment(value: accent, label: s.accentName(accent)),
              ],
              selected: appearance.accent,
              swatches: accents,
              onChanged: (value) => appearance.accent = value,
            ),
            _choiceRow(
              context,
              title: s.language,
              icon: Icons.translate_rounded,
              options: _languageOptions(s),
              selected: appearance.locale?.languageCode ?? 'system',
              onChanged: (value) =>
                  appearance.locale = value == 'system' ? null : Locale(value),
            ),
          ],
        );
      },
    );
  }

  Widget _choiceRow<T>(
    BuildContext context, {
    required String title,
    required IconData icon,
    required List<ORSegment<T>> options,
    required T selected,
    required ValueChanged<T> onChanged,
    Map<T, Color>? swatches,
  }) {
    final current = options.firstWhere(
      (option) => option.value == selected,
      orElse: () => options.first,
    );
    final t = context.or.text;
    return ORListRow(
      icon: icon,
      plainIcon: true,
      title: title,
      showChevron: true,
      trailing: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 120),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (swatches != null) ...[
              _ColorDot(color: swatches[current.value]!),
              const SizedBox(width: ORSpace.sm),
            ],
            Flexible(
              child: Text(
                current.label,
                style: t.label,
                textAlign: TextAlign.end,
              ),
            ),
          ],
        ),
      ),
      onTap: () async {
        final choice = await _showAppearanceChoices(
          context,
          title: title,
          options: options,
          selected: selected,
          swatches: swatches,
        );
        if (choice != null && context.mounted) onChanged(choice);
      },
    );
  }
}

Future<T?> _showAppearanceChoices<T>(
  BuildContext context, {
  required String title,
  required List<ORSegment<T>> options,
  required T selected,
  Map<T, Color>? swatches,
}) {
  final c = context.or.colors;
  final t = context.or.text;
  return showModalBottomSheet<T>(
    context: context,
    backgroundColor: c.surface,
    showDragHandle: true,
    useSafeArea: true,
    isScrollControlled: true,
    constraints: const BoxConstraints(maxWidth: 520),
    builder: (sheetContext) {
      Widget choiceTile(ORSegment<T> option) {
        final isSelected = option.value == selected;
        final color = swatches?[option.value];
        return ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: ORSpace.md),
          minTileHeight: 52,
          minLeadingWidth: 20,
          horizontalTitleGap: ORSpace.md,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(ORRadius.md),
          ),
          selected: isSelected,
          selectedTileColor: c.accentSoft,
          selectedColor: c.textPrimary,
          leading: color != null
              ? _ColorDot(color: color)
              : option.icon != null
              ? Icon(option.icon, size: 21)
              : null,
          title: Text(option.label, style: t.body),
          trailing: isSelected
              ? Icon(Icons.check_rounded, size: 20, color: c.accent)
              : null,
          onTap: () => Navigator.pop(sheetContext, option.value),
        );
      }

      return SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(
            ORSpace.lg,
            0,
            ORSpace.lg,
            ORSpace.lg,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  ORSpace.sm,
                  0,
                  ORSpace.sm,
                  ORSpace.md,
                ),
                child: Semantics(
                  header: true,
                  child: Text(title, style: t.title),
                ),
              ),
              LayoutBuilder(
                builder: (context, constraints) {
                  final width = constraints.maxWidth;
                  final twoColumns = swatches != null && width >= 304;
                  return Wrap(
                    spacing: ORSpace.sm,
                    runSpacing: ORSpace.xs,
                    children: [
                      for (final option in options)
                        SizedBox(
                          width: twoColumns ? (width - ORSpace.sm) / 2 : width,
                          child: choiceTile(option),
                        ),
                    ],
                  );
                },
              ),
            ],
          ),
        ),
      );
    },
  );
}

class _ColorDot extends StatelessWidget {
  const _ColorDot({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 16,
      height: 16,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    );
  }
}

class _GeneralGroup extends StatelessWidget {
  const _GeneralGroup();

  @override
  Widget build(BuildContext context) {
    final g = AppScope.of(context);
    final s = S.of(context);
    final c = context.or.colors;
    final t = context.or.text;
    final server = ORListRow(
      icon: AppIcons.dns,
      plainIcon: true,
      title: s.server,
      subtitle: serverLabel(s, g),
      showChevron: !g.serverLocked,
      onTap: g.serverLocked ? null : () => editServer(context),
    );
    if (MacApp.supported) {
      return MacGeneralSettings(header: s.general, extraRows: [server, const ExportTile()]);
    }
    if (WinApp.supported) {
      return DesktopGeneralSettings(header: s.general, extraRows: [server, const ExportTile()]);
    }

    return ListTileTheme(
      data: ListTileThemeData(
        minTileHeight: context.or.metrics.listRowHeight,
        minLeadingWidth: 20,
        horizontalTitleGap: ORSpace.md,
      ),
      child: _SettingsGroup(
        header: s.general,
        rows: [
          if (g.loggedIn || !g.supportsLan)
            if (ORGlassBarScope.enabled(context))
            ORListRow(
              icon: Icons.alt_route_rounded,
              plainIcon: true,
              title: s.preferRelay,
              onTap: () => g.preferRelay = !g.preferRelay,
              trailing: ORSwitch(
                value: g.preferRelay,
                onChanged: (value) => g.preferRelay = value,
              ),
            )
          else
            SwitchListTile.adaptive(
              title: Text(s.preferRelay, style: t.body.copyWith(fontSize: 15)),
              secondary: Icon(Icons.alt_route_rounded, size: 20, color: c.textPrimary),
              contentPadding: const EdgeInsets.symmetric(horizontal: 14),
              activeThumbColor: c.onAccent,
              activeTrackColor: c.accent,
              value: g.preferRelay,
              onChanged: (value) => g.preferRelay = value,
            ),
          if (defaultTargetPlatform == TargetPlatform.android ||
              defaultTargetPlatform == TargetPlatform.iOS)
            ORListRow(
              icon: Icons.keyboard_alt_outlined,
              plainIcon: true,
              title: s.keyboard,
              showChevron: true,
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const MobileKeyboardSettingsPage(),
                ),
              ),
            ),
          server,
          if (!kIsWeb) const ExportTile(),
        ],
      ),
    );
  }
}
