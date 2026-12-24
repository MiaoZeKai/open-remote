// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openremote_ui/openremote_ui.dart';

import '../strings.dart';
import 'terminal_sessions.dart';
import 'terminal_toolbar.dart';

Future<bool> terminalConfirm(
  BuildContext context,
  String title,
  String detail, {
  String? destructiveLabel,
  bool desktop = false,
}) async =>
    await showOUDialog<bool>(
      context,
      builder: (c) => destructiveLabel != null && !desktop
          ? ORDialog(
              title: title,
              showClose: false,
              width: 360,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(detail, style: c.or.text.body),
                  const SizedBox(height: ORSpace.xl),
                  ORButton(
                    label: destructiveLabel,
                    variant: ORButtonVariant.dangerPrimary,
                    expand: true,
                    size: ORButtonSize.large,
                    onPressed: () => Navigator.pop(c, true),
                  ),
                  const SizedBox(height: ORSpace.sm),
                  ORButton(
                    label: S.of(context).cancel,
                    variant: ORButtonVariant.secondary,
                    expand: true,
                    size: ORButtonSize.large,
                    onPressed: () => Navigator.pop(c, false),
                  ),
                ],
              ),
            )
          : ORDialog(
              title: title,
              closeTooltip: S.of(context).cancel,
              actions: [
                ORButton(
                  label: S.of(context).cancel,
                  variant: ORButtonVariant.secondary,
                  onPressed: () => Navigator.pop(c, false),
                ),
                ORButton(
                  label: destructiveLabel ?? S.of(context).termConfirm,
                  variant: destructiveLabel == null
                      ? ORButtonVariant.primary
                      : ORButtonVariant.dangerPrimary,
                  onPressed: () => Navigator.pop(c, true),
                ),
              ],
              child: Text(detail, style: c.or.text.body),
            ),
    ) ??
    false;

class TerminalWorkspace extends StatefulWidget {
  const TerminalWorkspace({
    super.key,
    required this.sessions,
    required this.screen,
    required this.deviceName,
    this.sessionName,
    required this.paste,
    this.onDesktop,
    this.desktop = false,
    this.embedded = false,
    this.leadingInset = 0,
  });
  final TerminalSessions sessions;
  final Widget screen;
  final String deviceName;
  final String? sessionName;
  final VoidCallback paste;
  final VoidCallback? onDesktop;
  final bool desktop;
  final bool embedded;
  final double leadingInset;

  @override
  State<TerminalWorkspace> createState() => _TerminalWorkspaceState();
}

class _TerminalWorkspaceState extends State<TerminalWorkspace> {
  TerminalSessions get s => widget.sessions;
  final _collapsed = ValueNotifier(false);
  final _hardware = ValueNotifier(false);

  Future<void> _detectKeyboard() async {
    try {
      final caps = await const MethodChannel('openremote/session_window')
          .invokeMapMethod<String, Object?>('capabilities');
      if (!mounted) return;
      _hardware.value =
          (caps?['keyboards'] as List?)?.isNotEmpty == true ||
          (caps?['keyboard'] as String?)?.isNotEmpty == true;
    } on MissingPluginException {
      // No native input channel on web.
    } on PlatformException {
      // Keep the toolbar visible if device enumeration is unavailable.
    }
  }

  MaterialPageRoute<void>? _route;

  @override
  void initState() {
    super.initState();
    s.addListener(_navigation);
  }

  bool _initializedSize = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_initializedSize) return;
    _initializedSize = true;
    if (!widget.desktop && MediaQuery.sizeOf(context).shortestSide < 600) {
      s.appearance['size'] = 11;
    }
  }

  @override
  void dispose() {
    _hardware.dispose();
    _collapsed.dispose();
    s.removeListener(_navigation);
    super.dispose();
  }

  void _navigation() {
    if (widget.desktop) return;
    final route = _route;
    if (s.active == null) {
      if (route != null && route.isActive) {
        Navigator.of(context).removeRoute(route);
      }
    } else if (route == null) {
      _detectKeyboard();
      _route = MaterialPageRoute<void>(
        builder: (context) => ListenableBuilder(
          listenable: Listenable.merge([s, _hardware, _collapsed]),
          builder: (context, _) => _console(context),
        ),
      );
      Navigator.of(context).push(_route!).then((_) {
        if (!mounted) return;
        _route = null;
        s.leave();
      });
    }
  }

  Future<void> _rename(TerminalSession item) async {
    final value = widget.desktop
        ? await showOUDialog<String>(
            context,
            builder: (_) => _RenameSheet(name: item.name, desktop: true),
          )
        : await showOUSheet<String>(
            context,
            builder: (context) => _RenameSheet(name: item.name),
          );
    if (mounted && value != null && s.online) {
      s.send({'kind': 'rename', 'id': item.id, 'name': value});
    }
  }

  Future<void> _close(TerminalSession item) async {
    if (await terminalConfirm(
          context,
          item.ended
              ? S.of(context).termDeleteHistoryTitle
              : S.of(context).termCloseTitle,
          item.ended
              ? S.of(context).termDeleteHistoryHint(item.name)
              : S.of(context).termCloseHint(item.name),
          desktop: widget.desktop,
          destructiveLabel: item.ended
              ? S.of(context).termDeleteHistory
              : S.of(context).termClose,
        ) &&
        mounted &&
        s.online) {
      await s.closeSession(item);
    }
  }

  Widget _more(TerminalSession? item, {bool console = false}) => Builder(
    builder: (anchor) => ORIconButton(
      tooltip: console
          ? S.of(context).termActions
          : S.of(context).termMore(item!.name),
      icon: AppIcons.moreHoriz,
      size: 42,
      onPressed: () => showOUPopover<void>(
        anchor,
        builder: (menu) {
          ORMenuItem action(
            String label,
            IconData icon,
            VoidCallback call, {
            bool destructive = false,
          }) => ORMenuItem(
            label: label,
            icon: icon,
            destructive: destructive,
            onTap: () {
              Navigator.pop(menu);
              call();
            },
          );
          return ORMenuPanel(
            scrollable: true,
            width: 208,
            entries: [
              if (console) ...[
                action(
                  S.of(context).termCopySelection,
                  AppIcons.copy,
                  () => s.render({'kind': 'copy'}),
                ),
                if (s.writable)
                  action(S.of(context).termPaste, AppIcons.paste, widget.paste),
                action(S.of(context).termFind, AppIcons.search, s.find),
                action(
                  S.of(context).termAppearance,
                  AppIcons.textFields,
                  () => _appearance(anchor),
                ),
                const ORMenuDivider(),
              ],
              if (item != null && s.online) ...[
                action(
                  S.of(context).termRename,
                  AppIcons.edit,
                  () => _rename(item),
                ),
                if (!console && !item.ended)
                  action(
                    S.of(context).termViewHistory,
                    AppIcons.history,
                    () => s.open(item, true),
                  ),
                if (!console || !s.history)
                  action(
                    item.ended
                        ? S.of(context).termDeleteHistory
                        : S.of(context).termClose,
                    item.ended ? AppIcons.delete : AppIcons.stop,
                    () => _close(item),
                    destructive: true,
                  ),
              ],
            ],
          );
        },
      ),
    ),
  );

  Future<void> _appearance(BuildContext context) async {
    Widget content(BuildContext context) => StatefulBuilder(
      builder: (context, update) {
        void change(String key, dynamic value) {
          update(() => s.changeAppearance(key, value));
        }

        Widget choices(String title, String key, Map<Object, String> values) =>
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: context.or.text.label),
                const SizedBox(height: ORSpace.xs),
                Wrap(
                  spacing: ORSpace.xs,
                  runSpacing: ORSpace.xs,
                  children: [
                    for (final choice in values.entries)
                      ORButton(
                        label: choice.value,
                        size: ORButtonSize.small,
                        variant: s.appearance[key] == choice.key
                            ? ORButtonVariant.primary
                            : ORButtonVariant.secondary,
                        onPressed: () => change(key, choice.key),
                      ),
                  ],
                ),
                const SizedBox(height: ORSpace.md),
              ],
            );
        return SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!widget.desktop) ...[
                Text(
                  S.of(context).termAppearance,
                  style: context.or.text.title,
                ),
                const SizedBox(height: ORSpace.md),
              ],
              choices(S.of(context).termTheme, 'theme', {
                'night': S.of(context).termThemeNight,
                'light': S.of(context).termThemeLight,
                'black': S.of(context).termThemeBlack,
              }),
              choices(S.of(context).termCursor, 'cursor', {
                'block': S.of(context).termCursorBlock,
                'bar': S.of(context).termCursorBar,
                'underline': S.of(context).termCursorUnderline,
              }),
              choices(S.of(context).termFontSize, 'size', {
                for (final n in {
                  10,
                  11,
                  12,
                  14,
                  16,
                  18,
                  20,
                  24,
                  s.appearance['size'] as int,
                }.toList()..sort())
                  n: '$n',
              }),
              choices(S.of(context).termFont, 'font', {
                'JetBrains': 'JetBrains Mono',
                'monospace': S.of(context).termFontSystem,
                for (final f in s.fonts) f: f,
              }),
              ORListRow(
                title: S.of(context).termLigatures,
                trailing: ORSwitch(
                  value: s.appearance['liga'] as bool,
                  onChanged: (v) => change('liga', v),
                ),
              ),
            ],
          ),
        );
      },
    );
    if (widget.desktop) {
      await showOUDialog<void>(
        context,
        builder: (context) => ORDialog(
          title: S.of(context).termAppearance,
          closeTooltip: S.of(context).close,
          width: 500,
          scrollBody: false,
          child: content(context),
        ),
      );
    } else {
      await showOUSheet<void>(context, builder: content);
    }
  }

  Widget _notice(BuildContext context, String text, List<Widget> actions) =>
      Semantics(
        liveRegion: true,
        child: ORCard(
          padding: const EdgeInsets.symmetric(
            horizontal: ORSpace.md,
            vertical: ORSpace.xs,
          ),
          child: Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: ORSpace.sm,
            children: [
              Text(text, style: context.or.text.label),
              ...actions,
            ],
          ),
        ),
      );

  Widget _connection(BuildContext context) => ORInfoBanner(
    title: s.disconnected
        ? S.of(context).termDisconnected
        : S.of(context).said(s.error!),
    message: s.disconnected && s.error != null
        ? S.of(context).said(s.error!)
        : null,
    action: s.disconnected
        ? ORButton(
            label: S.of(context).fileReconnect,
            size: ORButtonSize.small,
            onPressed: s.retry,
          )
        : null,
    onClose: s.disconnected ? null : s.dismissError,
  );

  Widget _desktopBar(
    BuildContext context,
    String title, [
    List<Widget> actions = const [],
  ]) {
    return ORWindowDragArea(
      header: true,
      child: Container(
        height: 36,
        padding: EdgeInsets.only(
          left: widget.leadingInset + ORSpace.lg,
          right: ORSpace.xs,
        ),
        decoration: BoxDecoration(
          color: context.or.colors.surface,
          border: Border(bottom: BorderSide(color: context.or.colors.divider)),
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: context.or.text.bodyStrong,
              ),
            ),
            ...actions,
            if (ORWindowChrome.captionButtons)
              const ORWindowCaptionButtons(size: 30, maximize: true),
          ],
        ),
      ),
    );
  }

  Widget _desktopSessionRow(TerminalSession item) {
    final open = s.ready ? () => s.open(item) : null;
    return ORCard(
      padding: EdgeInsets.zero,
      clip: true,
      child: ORListRow(
        title: item.name,
        subtitle: _timestamp(item),
        onTap: open,
        trailing: _more(item),
      ),
    );
  }

  Widget _embeddedDesktopList(BuildContext context) {
    final create = s.ready ? () => s.open() : null;
    final c = context.or.colors;
    final t = context.or.text;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Icon(AppIcons.terminal, color: c.accent, size: 20),
            const SizedBox(width: ORSpace.sm),
            Flexible(
              child: Tooltip(
                message: widget.deviceName,
                child: Text(
                  widget.deviceName,
                  style: t.body,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
            const SizedBox(width: ORSpace.md),
            if (s.online && s.listReady) ...[
              const ORPresenceDot(presence: ORPresence.online),
              const SizedBox(width: ORSpace.xs),
              Text(S.of(context).termConnected, style: t.caption),
            ] else if (s.disconnected) ...[
              const ORPresenceDot(presence: ORPresence.offline),
              const SizedBox(width: ORSpace.xs),
              Text(S.of(context).termOffline, style: t.caption),
            ] else ...[
              Text(S.of(context).termConnecting, style: t.caption),
            ],
          ],
        ),
        const SizedBox(height: ORSpace.md),
        const Divider(height: 1),
        const SizedBox(height: ORSpace.sm),
        Row(
          children: [
            Expanded(child: Text(S.of(context).termSessions, style: t.label)),
            ORButton(
              label: S.of(context).termCreate,
              icon: AppIcons.add,
              size: ORButtonSize.small,
              onPressed: create,
            ),
          ],
        ),
        if (s.error != null && !s.disconnected) ...[
          const SizedBox(height: ORSpace.sm),
          _connection(context),
        ],
        const SizedBox(height: ORSpace.sm),
        Flexible(
          child: s.disconnected
              ? SingleChildScrollView(
                  child: OREmptyState(
                    title: S.of(context).termDisconnected,
                    message: s.error == null
                        ? null
                        : S.of(context).said(s.error!),
                    icon: AppIcons.linkOff,
                    action: ORButton(
                      label: S.of(context).fileReconnect,
                      onPressed: s.retry,
                    ),
                  ),
                )
              : !s.listReady
              ? ORLoadingState(
                  padding: const EdgeInsets.symmetric(vertical: ORSpace.xl),
                  message: s.reconnecting
                      ? S.of(context).termReconnecting
                      : S.of(context).termOpening,
                )
              : s.items.isEmpty
              ? SingleChildScrollView(
                  child: OREmptyState(
                    title: S.of(context).termEmpty,
                    icon: AppIcons.terminal,
                  ),
                )
              : ListView.separated(
                  primary: false,
                  shrinkWrap: true,
                  itemCount: s.items.length,
                  separatorBuilder: (_, _) =>
                      const SizedBox(height: ORSpace.sm),
                  itemBuilder: (_, i) => _desktopSessionRow(s.items[i]),
                ),
        ),
      ],
    );
  }

  Widget _desktopList(BuildContext context) {
    final create = s.ready ? () => s.open() : null;
    final t = context.or.text;
    return Column(
      children: [
        _desktopBar(context, S.of(context).termRemote),
        Padding(
          padding: const EdgeInsets.fromLTRB(
            ORSpace.xl,
            ORSpace.lg,
            ORSpace.xl,
            ORSpace.md,
          ),
          child: Row(
            children: [
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: Tooltip(
                        message: widget.deviceName,
                        child: Text(
                          widget.deviceName,
                          style: t.headline,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                    if (s.online && s.listReady) ...[
                      const SizedBox(width: ORSpace.md),
                      const ORPresenceDot(presence: ORPresence.online),
                      const SizedBox(width: ORSpace.xs),
                      Text(S.of(context).termConnected, style: t.caption),
                    ] else if (!s.disconnected) ...[
                      const SizedBox(width: ORSpace.md),
                      Text(S.of(context).termConnecting, style: t.caption),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: ORSpace.md),
              ORButton(
                label: S.of(context).termCreate,
                size: ORButtonSize.small,
                variant: ORButtonVariant.secondary,
                onPressed: create,
              ),
            ],
          ),
        ),
        if (s.error != null && !s.disconnected)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              ORSpace.xl,
              0,
              ORSpace.xl,
              ORSpace.md,
            ),
            child: _connection(context),
          ),
        Expanded(
          child: s.disconnected
              ? SingleChildScrollView(
                  child: OREmptyState(
                    title: S.of(context).termDisconnected,
                    message: s.error == null
                        ? null
                        : S.of(context).said(s.error!),
                    icon: AppIcons.linkOff,
                    action: ORButton(
                      label: S.of(context).fileReconnect,
                      onPressed: s.retry,
                    ),
                  ),
                )
              : !s.listReady
              ? ORLoadingState(
                  message: s.reconnecting
                      ? S.of(context).termReconnecting
                      : S.of(context).termOpening,
                )
              : s.items.isEmpty
              ? OREmptyState(
                  title: S.of(context).termEmpty,
                  icon: AppIcons.terminal,
                )
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(
                    ORSpace.xl,
                    0,
                    ORSpace.xl,
                    ORSpace.lg,
                  ),
                  itemCount: s.items.length,
                  separatorBuilder: (_, _) =>
                      const SizedBox(height: ORSpace.sm),
                  itemBuilder: (context, i) => _desktopSessionRow(s.items[i]),
                ),
        ),
      ],
    );
  }

  String _timestamp(TerminalSession item) {
    final d = item.created;
    String two(int v) => v.toString().padLeft(2, '0');
    return '${item.ended ? S.of(context).termEndedPrefix : ""}${d.year}-${two(d.month)}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
  }

  Widget _list(BuildContext context) {
    final create = s.ready ? () => s.open() : null;
    final compact = MediaQuery.textScalerOf(context).scale(14) > 20;
    final header = ORTopBar(
      centerTitle: true,
      backTooltip: S.of(context).termBackToDevice,
      onBack: () => Navigator.maybePop(context),
      title: Text(
        widget.deviceName,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        textAlign: TextAlign.center,
      ),
      actions: [
        if (compact)
          ORIconButton(
            tooltip: S.of(context).termCreate,
            icon: AppIcons.add,
            onPressed: create,
            size: 42,
          )
        else
          ORButton(
            label: S.of(context).termCreate,
            variant: create == null
                ? ORButtonVariant.secondary
                : ORButtonVariant.ghost,
            onPressed: create,
          ),
      ],
    );
    return Column(
      children: [
        Padding(
          padding: EdgeInsets.only(left: widget.leadingInset),
          child: header,
        ),
        if (s.showProgress && s.listReady && s.busy)
          ORLoadingState(
            padding: EdgeInsets.symmetric(vertical: ORSpace.md),
            size: 22,
            strokeWidth: 2,
            message: S.of(context).termLaunching,
          ),
        Expanded(
          child: ORPullToRefresh(
            onRefresh: s.refreshList,
            child: CustomScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              slivers: [
                if (s.disconnected)
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: OREmptyState(
                      icon: AppIcons.error,
                      title: S.of(context).termFailed,
                      message: s.error == null
                          ? null
                          : S.of(context).said(s.error!),
                      action: ORButton(
                        label: S.of(context).retry,
                        onPressed: s.retry,
                      ),
                    ),
                  )
                else if (!s.listReady && s.showProgress)
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: ORLoadingState(
                      message: s.reconnecting
                          ? S.of(context).termReconnecting
                          : S.of(context).termOpening,
                    ),
                  )
                else if (s.error != null)
                  SliverPadding(
                    padding: const EdgeInsets.all(ORSpace.sm),
                    sliver: SliverToBoxAdapter(child: _connection(context)),
                  ),
                if (s.online && s.listReady && s.items.isEmpty)
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: OREmptyState(
                      icon: AppIcons.terminal,
                      title: S.of(context).termEmpty,
                      action: ORButton(
                        label: S.of(context).termNew,
                        onPressed: create,
                      ),
                    ),
                  ),
                SliverPadding(
                  padding: const EdgeInsets.all(ORSpace.lg),
                  sliver: SliverList.separated(
                    itemCount: s.online && s.listReady ? s.items.length : 0,
                    separatorBuilder: (_, _) =>
                        const SizedBox(height: ORSpace.sm),
                    itemBuilder: (context, i) {
                      final item = s.items[i];
                      return Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 720),
                          child: ORCard(
                            padding: EdgeInsets.zero,
                            clip: true,
                            child: ORListRow(
                              title: item.name,
                              prominent: true,
                              subtitle: _timestamp(item),
                              onTap: create == null ? null : () => s.open(item),
                              trailing: create == null ? null : _more(item),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _console(BuildContext desktopContext) => Theme(
    data: ORTheme.build(
      brightness: s.appearance['theme'] == 'light'
          ? Brightness.light
          : Brightness.dark,
    ),
    child: Builder(
      builder: (context) {
        final c = context.or.colors;
        final item = s.current;
        final mobile = !widget.desktop;
        // Scaffold removes the inset from its resized body.
        final keyboardVisible = MediaQuery.viewInsetsOf(context).bottom > 0;
        final title = s.showProgress && s.reconnecting
            ? S.of(context).termReconnectingShort
            : item?.name ?? widget.sessionName ?? S.of(context).terminal;
        final screenBg = s.appearance['theme'] == 'black'
            ? Colors.black
            : c.background;
        final showLoading = s.consoleLoading;
        final showFailed = s.consoleFailed;
        final showOverlay = showLoading || showFailed;
        final canCollapse = _hardware.value && !keyboardVisible && s.writable;
        final header = mobile
            ? ORTopBar(
                useGlass: false,
                onBack: () => Navigator.maybePop(context),
                backTooltip: S.of(context).termBackToSessions,
                centerTitle: true,
                title: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                actions: [
                  if (canCollapse)
                    ORIconButton(
                      tooltip: _collapsed.value
                          ? S.of(context).termShowBar
                          : S.of(context).termHideBar,
                      icon: Icons.keyboard_alt_outlined,
                      size: 44,
                      onPressed: () => _collapsed.value = !_collapsed.value,
                    ),
                  ORIconButton(
                    tooltip: S.of(context).termToDesktop,
                    icon: AppIcons.cast,
                    size: 44,
                    onPressed: widget.onDesktop,
                  ),
                  if (s.active != null) _more(item, console: true),
                ],
              )
            : Theme(
                data: Theme.of(desktopContext),
                child: _desktopBar(desktopContext, title, [
                  if (s.active != null) _more(item, console: true),
                ]),
              );
        Widget command(String label, String kind) => ORButton(
          label: label,
          size: ORButtonSize.small,
          variant: kind == 'deny'
              ? ORButtonVariant.secondary
              : ORButtonVariant.primary,
          onPressed: () => s.send({'kind': kind, 'id': s.active}),
        );
        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: c.brightness == Brightness.light
              ? SystemUiOverlayStyle.dark
              : SystemUiOverlayStyle.light,
          child: Scaffold(
            backgroundColor: screenBg,
            body: SafeArea(
              bottom: !keyboardVisible,
              child: LayoutBuilder(
                builder: (context, box) {
                  final controls = <Widget>[
                    if (s.active != null &&
                        !showFailed &&
                        (s.disconnected || s.error != null))
                      Padding(
                        padding: const EdgeInsets.fromLTRB(
                          ORSpace.md,
                          ORSpace.sm,
                          ORSpace.md,
                          ORSpace.xs,
                        ),
                        child: _connection(context),
                      ),
                    if (s.pending)
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: ORSpace.md,
                          vertical: ORSpace.xs,
                        ),
                        child: _notice(context, S.of(context).termTakeRequest, [
                          command(S.of(context).deny, 'deny'),
                          command(S.of(context).termAllow, 'allow'),
                        ]),
                      ),
                    if (s.searching) _SearchBar(sessions: s),
                  ];
                  final showHeader =
                      !mobile || box.maxHeight >= 180 || !keyboardVisible;
                  final vertical = box.maxHeight < 180
                      ? ORSpace.xs
                      : ORSpace.md;
                  final bottom = keyboardVisible ? ORSpace.xs : vertical;
                  final toolbarRoom =
                      box.maxHeight -
                      (showHeader ? 56 : 0) -
                      (controls.isEmpty ? 0 : box.maxHeight * .35) -
                      vertical -
                      bottom;
                  return Column(
                    children: [
                      if (showHeader) header,
                      if (s.active != null && s.ready && !s.writable)
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: ORSpace.md,
                            vertical: ORSpace.xs,
                          ),
                          child: _notice(
                            context,
                            s.ended
                                ? S.of(context).termEndedHistory
                                : s.history
                                ? S.of(context).termViewHistory
                                : S.of(context).termReadOnly,
                            [
                              if (!s.ended && !s.history)
                                command(S.of(context).termTake, 'take'),
                            ],
                          ),
                        ),
                      if (controls.isNotEmpty)
                        ConstrainedBox(
                          constraints: BoxConstraints(
                            maxHeight: box.maxHeight * .35,
                          ),
                          child: SingleChildScrollView(
                            child: Column(children: controls),
                          ),
                        ),
                      Expanded(
                        child: s.active == null
                            ? const SizedBox.shrink()
                            : Stack(
                                fit: StackFit.expand,
                                children: [
                                  IgnorePointer(
                                    ignoring: showOverlay,
                                    child: Opacity(
                                      opacity: showOverlay ? 0 : 1,
                                      child: Semantics(
                                        label: S.of(context).termOutput,
                                        child: SizedBox.expand(
                                          child: mobile
                                              ? _PinchFontSize(
                                                  sessions: s,
                                                  child: widget.screen,
                                                )
                                              : _TerminalResizeObserver(
                                                  onResize: () => s.render({
                                                    'kind': 'resize',
                                                  }),
                                                  child: widget.screen,
                                                ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  if (showFailed)
                                    ColoredBox(
                                      color: screenBg,
                                      child: Center(
                                        child: SingleChildScrollView(
                                          child: OREmptyState(
                                            icon: AppIcons.error,
                                            title: S.of(context).termFailed,
                                            message: s.error == null
                                                ? null
                                                : S.of(context).said(s.error!),
                                            action: ORButton(
                                              label: S.of(context).retry,
                                              onPressed: s.retry,
                                            ),
                                          ),
                                        ),
                                      ),
                                    )
                                  else if (showLoading)
                                    ColoredBox(
                                      color: screenBg,
                                      child: ORLoadingState(
                                        message: s.history || s.ended
                                            ? S.of(context).termLoadingHistory
                                            : S.of(context).termOpening,
                                      ),
                                    ),
                                ],
                              ),
                      ),
                      if (mobile &&
                          s.writable &&
                          !s.searching &&
                          !(canCollapse && _collapsed.value) &&
                          toolbarRoom >= 60)
                        Padding(
                          padding: EdgeInsets.fromLTRB(
                            ORSpace.lg,
                            vertical,
                            ORSpace.lg,
                            bottom,
                          ),
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              maxWidth: 720,
                              maxHeight: toolbarRoom,
                            ),
                            child: TerminalToolbar(
                              key: ValueKey(s.active),
                              sessions: s,
                              paste: widget.paste,
                              keyboardVisible: keyboardVisible,
                              confirmMultiline: (text) => terminalConfirm(
                                context,
                                S.of(context).termMultilineWarning,
                                text,
                              ),
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),
            ),
          ),
        );
      },
    ),
  );

  @override
  Widget build(BuildContext context) {
    if (widget.desktop && widget.embedded) {
      return ListenableBuilder(
        listenable: s,
        builder: (context, _) => _embeddedDesktopList(context),
      );
    }
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: Theme.of(context).brightness == Brightness.dark
          ? SystemUiOverlayStyle.light
          : SystemUiOverlayStyle.dark,
      child: Scaffold(
        body: SafeArea(
          top: widget.desktop,
          child: ListenableBuilder(
            listenable: s,
            builder: (context, _) {
              if (!widget.desktop) return _list(context);
              return s.active != null || widget.sessionName != null
                  ? _console(context)
                  : _desktopList(context);
            },
          ),
        ),
      ),
    );
  }
}

class _TerminalResizeObserver extends StatefulWidget {
  const _TerminalResizeObserver({required this.onResize, required this.child});
  final VoidCallback onResize;
  final Widget child;

  @override
  State<_TerminalResizeObserver> createState() =>
      _TerminalResizeObserverState();
}

class _TerminalResizeObserverState extends State<_TerminalResizeObserver> {
  Size? _lastSize;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final size = Size(constraints.maxWidth, constraints.maxHeight);
      if (_lastSize != null && _lastSize != size) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) widget.onResize();
        });
      }
      _lastSize = size;
      return widget.child;
    },
  );
}

// Observe touches without taking single-finger scrolling or selection away
// from the platform view.
class _PinchFontSize extends StatefulWidget {
  const _PinchFontSize({required this.sessions, required this.child});
  final TerminalSessions sessions;
  final Widget child;

  @override
  State<_PinchFontSize> createState() => _PinchFontSizeState();
}

class _PinchFontSizeState extends State<_PinchFontSize> {
  final _points = <int, Offset>{};
  double? _start;
  int _size = 0;

  void _track(PointerEvent event) {
    if (event is PointerUpEvent || event is PointerCancelEvent) {
      _points.remove(event.pointer);
    } else {
      _points[event.pointer] = event.position;
    }
    if (_points.length != 2) {
      _start = null;
      return;
    }
    final distance = (_points.values.first - _points.values.last).distance;
    final sessions = widget.sessions;
    if (_start == null) {
      if (distance < 1) return;
      _start = distance;
      _size = sessions.appearance['size'] as int;
      return;
    }
    final size = (_size * distance / _start!).round().clamp(10, 24);
    if (sessions.appearance['size'] != size) {
      sessions.changeAppearance('size', size);
    }
  }

  @override
  Widget build(BuildContext context) => Listener(
    behavior: HitTestBehavior.translucent,
    onPointerDown: _track,
    onPointerMove: _track,
    onPointerUp: _track,
    onPointerCancel: _track,
    child: widget.child,
  );
}

class _RenameSheet extends StatefulWidget {
  const _RenameSheet({required this.name, this.desktop = false});
  final bool desktop;
  final String name;
  @override
  State<_RenameSheet> createState() => _RenameSheetState();
}

class _RenameSheetState extends State<_RenameSheet> {
  late final _name = TextEditingController.fromValue(
    TextEditingValue(
      text: widget.name,
      selection: TextSelection(
        baseOffset: widget.desktop ? 0 : widget.name.length,
        extentOffset: widget.name.length,
      ),
    ),
  );
  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _save() {
    if (_name.text.trim().isNotEmpty) Navigator.pop(context, _name.text.trim());
  }

  @override
  Widget build(BuildContext context) {
    final t = context.or.text;
    final count = '${_name.text.characters.length}/40';
    final counterStyle = t.caption.copyWith(
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    if (widget.desktop) {
      return ORDialog(
        title: S.of(context).termRenameTitle,
        width: 400,
        scrollBody: false,
        closeTooltip: S.of(context).cancel,
        actions: [
          ORButton(
            label: S.of(context).cancel,
            variant: ORButtonVariant.secondary,
            onPressed: () => Navigator.pop(context),
          ),
          ORButton(
            label: S.of(context).save,
            onPressed: _name.text.trim().isEmpty ? null : _save,
          ),
        ],
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(S.of(context).termRenameHint, style: t.label),
            const SizedBox(height: ORSpace.md),
            ORTextField(
              controller: _name,
              placeholder: S.of(context).termName,
              prefixIcon: AppIcons.edit,
              autofocus: true,
              inputFormatters: [LengthLimitingTextInputFormatter(40)],
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _save(),
            ),
            const SizedBox(height: ORSpace.sm),
            Row(
              children: [
                Expanded(
                  child: Text(S.of(context).termNameLimit, style: t.caption),
                ),
                Text(count, style: counterStyle),
              ],
            ),
          ],
        ),
      );
    }
    return SingleChildScrollView(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(S.of(context).termRenameTitle, style: t.title),
              ),
              ORButton(
                label: S.of(context).cancel,
                variant: ORButtonVariant.ghost,
                onPressed: () => Navigator.pop(context),
              ),
            ],
          ),
          const SizedBox(height: ORSpace.sm),
          ORTextField(
            controller: _name,
            placeholder: S.of(context).termName,
            prefixIcon: AppIcons.edit,
            autofocus: true,
            inputFormatters: [LengthLimitingTextInputFormatter(40)],
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) => _save(),
          ),
          const SizedBox(height: ORSpace.sm),
          Row(
            children: [
              Expanded(
                child: Text(S.of(context).termNameLimit, style: t.caption),
              ),
              Text(count, style: counterStyle),
            ],
          ),
          const SizedBox(height: ORSpace.md),
          ORButton(
            label: S.of(context).save,
            expand: true,
            onPressed: _name.text.trim().isEmpty ? null : _save,
          ),
        ],
      ),
    );
  }
}

class _SearchBar extends StatefulWidget {
  const _SearchBar({required this.sessions});
  final TerminalSessions sessions;
  @override
  State<_SearchBar> createState() => _SearchBarState();
}

class _SearchBarState extends State<_SearchBar> {
  String query = '';
  void _search(bool previous) => widget.sessions.render({
    'kind': 'search',
    'text': query,
    'previous': previous,
  });
  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(
        child: ORTextField(
          autofocus: true,
          placeholder: S.of(context).termFindHint,
          onChanged: (v) => query = v,
          onSubmitted: (_) => _search(false),
        ),
      ),
      ORIconButton(
        tooltip: S.of(context).termPrevious,
        icon: AppIcons.chevronUp,
        onPressed: () => _search(true),
      ),
      ORIconButton(
        tooltip: S.of(context).termNext,
        icon: AppIcons.chevronDown,
        onPressed: () => _search(false),
      ),
      ORIconButton(
        tooltip: S.of(context).termCloseFind,
        icon: AppIcons.close,
        onPressed: widget.sessions.find,
      ),
    ],
  );
}
