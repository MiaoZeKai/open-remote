// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:openremote_native/openremote_native.dart';
import 'package:openremote_ui/openremote_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../strings.dart';

enum CloseAction { tray, quit }

abstract final class WinApp {
  static bool get supported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;
}

/// Closing the main window on Windows and Linux. macOS keeps its own setting.
abstract final class CloseToTray {
  static const _hintKey = 'desktop.trayHintShown';

  static bool get supported =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.windows ||
          defaultTargetPlatform == TargetPlatform.linux);

  static String get _key => '${defaultTargetPlatform.name}.closeAction';

  static Future<CloseAction> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getString(_key) == CloseAction.quit.name) return CloseAction.quit;
    } catch (_) {}
    return CloseAction.tray;
  }

  /// Applies the saved choice to the window on startup.
  static Future<void> sync() async {
    if (!supported) return;
    final action = await load();
    try {
      await OpenRemoteNative.setCloseAction(action.name);
    } catch (_) {}
  }

  static Future<void> save(CloseAction action) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, action.name);
    await OpenRemoteNative.setCloseAction(action.name);
  }

  /// Explains the first hidden window, once.
  static Future<void> hint(S s) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool(_hintKey) == true) return;
      await prefs.setBool(_hintKey, true);
      await OpenRemoteNative.showTrayHint(s.trayHintTitle, s.trayHintBody);
    } catch (_) {}
  }
}

class DesktopGeneralSettings extends StatefulWidget {
  const DesktopGeneralSettings({
    super.key,
    this.header,
    this.extraRows = const [],
  });

  final String? header;
  final List<Widget> extraRows;

  @override
  State<DesktopGeneralSettings> createState() => _DesktopGeneralSettingsState();
}

class _DesktopGeneralSettingsState extends State<DesktopGeneralSettings> {
  bool _launchAtLogin = false;
  CloseAction _closeAction = CloseAction.tray;
  bool _loaded = false;
  bool _busy = false;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final savedClose = await CloseToTray.load();
    final native = await OpenRemoteNative.winPreferences();
    if (!mounted) return;
    setState(() {
      _launchAtLogin = native?['launchAtLogin'] == true;
      _closeAction = savedClose;
      _loaded = true;
    });
  }

  Future<void> _mutate(Future<void> Function() op) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _failed = false;
    });
    var failed = false;
    try {
      await op();
    } catch (_) {
      failed = true;
    }
    final native = await OpenRemoteNative.winPreferences();
    final savedClose = await CloseToTray.load();
    if (!mounted) return;
    setState(() {
      if (native != null) _launchAtLogin = native['launchAtLogin'] == true;
      _closeAction = savedClose;
      _failed = failed;
      _busy = false;
    });
  }

  Widget _select<T extends Object>(
    Map<T, String> labels,
    T value,
    Future<void> Function(T) save,
  ) => Builder(
    builder: (anchor) => ORSelectField(
      value: labels[value]!,
      onTap: _busy
          ? null
          : () async {
              final selected = await showOUPopover<T>(
                anchor,
                builder: (context) => ORMenuPanel(
                  width: 220,
                  entries: [
                    for (final entry in labels.entries)
                      ORMenuItem(
                        label: entry.value,
                        checked: entry.key == value,
                        onTap: () => Navigator.pop(context, entry.key),
                      ),
                  ],
                ),
              );
              if (!mounted || selected == null || selected == value) return;
              await _mutate(() => save(selected));
            },
    ),
  );

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final labels = {
      CloseAction.tray: s.minimizeToTray,
      CloseAction.quit: s.macQuitWindow,
    };
    return ORListGroup(
      header: widget.header,
      children: [
        if (_loaded) ...[
          if (WinApp.supported)
            ORListRow(
              title: s.launchAtLogin,
            trailing: ORSwitch(
              value: _launchAtLogin,
              onChanged: _busy
                  ? null
                  : (enabled) => _mutate(() async {
                        await OpenRemoteNative.winSetLaunchAtLogin(enabled);
                      }),
            ),
          ),
          ORListRow(
            title: s.closeWindow,
            subtitle: _closeAction == CloseAction.quit
                ? s.closeQuitsHint
                : WinApp.supported
                ? s.closeToTrayHint
                : s.closeToTrayHintLinux,
            trailing: _select(
              labels,
              _closeAction,
              (selected) => CloseToTray.save(selected),
            ),
          ),
          if (_failed)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                ORSpace.lg,
                0,
                ORSpace.lg,
                ORSpace.md,
              ),
              child: Text(
                s.saveFailed,
                style: context.or.text.label.copyWith(
                  color: context.or.colors.danger,
                ),
              ),
            ),
        ],
        ...widget.extraRows,
      ],
    );
  }
}
