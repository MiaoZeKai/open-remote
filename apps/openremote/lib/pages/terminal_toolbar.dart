// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openremote_ui/openremote_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../strings.dart';
import 'terminal_sessions.dart';

const _keys = [
  '↑',
  '↓',
  '←',
  '→',
  'Ctrl+C',
  'Ctrl+D',
  'Ctrl+Z',
  'Ctrl+L',
  '粘贴',
  'Ctrl',
  'Alt',
  'Esc',
  'Tab',
  'Home',
  'End',
  'PgUp',
  'PgDn',
  'F1',
  'F2',
  'F3',
  'F4',
  'F5',
  'F6',
  'F7',
  'F8',
  'F9',
  'F10',
  'F11',
  'F12',
];
const _arrows = {
  '↑': AppIcons.arrowUp,
  '↓': AppIcons.arrowDown,
  '←': AppIcons.back,
  '→': AppIcons.forward,
};
const _preference = 'terminal.shortcutOrder';
const _enterPreference = 'terminal.composerEnter';

enum _Enter { send, newline, submit }

class TerminalToolbar extends StatefulWidget {
  const TerminalToolbar({
    super.key,
    required this.sessions,
    required this.paste,
    required this.keyboardVisible,
    required this.confirmMultiline,
  });
  final TerminalSessions sessions;
  final VoidCallback paste;
  final bool keyboardVisible;
  final Future<bool> Function(String) confirmMultiline;
  @override
  State<TerminalToolbar> createState() => _TerminalToolbarState();
}

class _TerminalToolbarState extends State<TerminalToolbar> {
  final _draft = TextEditingController();
  bool _compose = false, _collapsed = false;
  _Enter _enter = _Enter.send;
  final _editor = FocusNode();
  List<String> _order = _keys;
  TerminalSessions get sessions => widget.sessions;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs
        .getStringList(_preference)
        ?.where(_keys.contains)
        .toSet()
        .toList();
    if (!mounted) return;
    final action = prefs.getString(_enterPreference);
    setState(() {
      if (saved != null && saved.isNotEmpty) _order = saved;
      _enter = _Enter.values.firstWhere(
        (e) => e.name == action,
        orElse: () => _Enter.send,
      );
    });
  }

  @override
  void dispose() {
    _editor.dispose();
    _draft.dispose();
    super.dispose();
  }

  Future<void> _customize() async {
    final chosen = [..._order];
    var enter = _enter;
    final result = await showOUSheet<List<String>>(
      context,
      builder: (context) => StatefulBuilder(
        builder: (context, change) => SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                S.of(context).termInputSettings,
                style: context.or.text.title,
              ),
              const SizedBox(height: ORSpace.md),
              Text(
                S.of(context).termReturnKey,
                style: context.or.text.bodyStrong,
              ),
              const SizedBox(height: ORSpace.sm),
              ORSegmented<_Enter>(
                segments: [
                  ORSegment(value: _Enter.send, label: S.of(context).termSend),
                  ORSegment(
                    value: _Enter.newline,
                    label: S.of(context).termNewline,
                  ),
                  ORSegment(
                    value: _Enter.submit,
                    label: S.of(context).termSubmit,
                  ),
                ],
                value: enter,
                onChanged: (mode) => change(() => enter = mode),
              ),
              const SizedBox(height: ORSpace.sm),
              Text(switch (enter) {
                _Enter.send => S.of(context).termSendHint,
                _Enter.newline => S.of(context).termNewlineHint,
                _Enter.submit => S.of(context).termSubmitHint,
              }, style: context.or.text.label),
              const SizedBox(height: ORSpace.lg),
              Text(
                S.of(context).termShortcuts,
                style: context.or.text.bodyStrong,
              ),
              const SizedBox(height: ORSpace.sm),
              Text(
                S.of(context).termShortcutsHint,
                style: context.or.text.label,
              ),
              const SizedBox(height: ORSpace.md),
              Wrap(
                spacing: ORSpace.xs,
                runSpacing: ORSpace.xs,
                children: [
                  for (final key in [
                    ...chosen,
                    ..._keys.where((k) => !chosen.contains(k)),
                  ])
                    ORShortcutKey(
                      key: ValueKey(key),
                      label: key == '粘贴' ? S.of(context).termPaste : key,
                      tooltip: _arrows.containsKey(key)
                          ? S.of(context).termArrow(key)
                          : null,
                      icon: _arrows[key],
                      selected: chosen.contains(key),
                      onTap: () => change(() {
                        if (!chosen.remove(key)) chosen.add(key);
                      }),
                    ),
                ],
              ),
              const SizedBox(height: ORSpace.md),
              Row(
                children: [
                  ORButton(
                    label: S.of(context).termReset,
                    variant: ORButtonVariant.ghost,
                    onPressed: () => change(
                      () => chosen
                        ..clear()
                        ..addAll(_keys),
                    ),
                  ),
                  const Spacer(),
                  ORButton(
                    label: S.of(context).save,
                    onPressed: chosen.isEmpty
                        ? null
                        : () => Navigator.pop(context, chosen),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    if (!mounted || result == null) return;
    setState(() {
      _order = result;
      _enter = enter;
    });
    sessions.setModifiers(control: false, alternate: false);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_preference, result);
    await prefs.setString(_enterPreference, enter.name);
  }

  void _press(String key) {
    switch (key) {
      case 'Ctrl':
        sessions.setModifiers(control: !sessions.ctrl);
      case 'Alt':
        sessions.setModifiers(alternate: !sessions.alt);
      case '粘贴':
        widget.paste();
      default:
        sessions.render({'kind': 'key', 'label': key});
    }
  }

  void _keyboard(bool show) {
    sessions.render({'kind': 'focus', 'show': show});
    // Showing is owned by the focused WebView, never by a stale Flutter client.
    if (!show) SystemChannels.textInput.invokeMethod<void>('TextInput.hide');
  }

  // Insert into the draft only. Selecting a phrase never runs a command.
  Future<void> _phrases(BuildContext anchor) async {
    final theme = Theme.of(anchor);
    final text = await showOUDialog<String>(
      anchor,
      builder: (menu) => Theme(
        data: theme,
        child: ORDialog(
          title: S.of(context).termPhrases,
          actions: [
            ORButton(
              label: S.of(context).termInputSettings,
              variant: ORButtonVariant.ghost,
              onPressed: () => Navigator.pop(menu, ''),
            ),
          ],
          closeTooltip: S.of(context).cancel,
          child: Wrap(
            spacing: ORSpace.sm,
            runSpacing: ORSpace.sm,
            children: [
              for (final phrase in [
                'pwd',
                'cd ..',
                'ls -la',
                'git status',
                'dir',
              ])
                ORButton(
                  label: phrase,
                  variant: ORButtonVariant.secondary,
                  onPressed: () => Navigator.pop(menu, phrase),
                ),
            ],
          ),
        ),
      ),
    );
    if (!mounted || text == null) return;
    if (text.isEmpty) {
      // The sheet can restore focus before the new action reaches EditableText.
      // Reconnect the IME only after the updated draft field has been laid out.
      _editor.canRequestFocus = false;
      await _customize();
      await WidgetsBinding.instance.endOfFrame;
      if (mounted) {
        _editor.canRequestFocus = true;
        _editor.requestFocus();
      }
      return;
    }
    _editor.requestFocus();
    final value = _draft.value;
    final selection = value.selection;
    final start = selection.isValid ? selection.start : value.text.length;
    final end = selection.isValid ? selection.end : start;
    _draft.value = TextEditingValue(
      text: value.text.replaceRange(start, end, text),
      selection: TextSelection.collapsed(offset: start + text.length),
    );
  }

  bool get _composing =>
      _draft.value.composing.isValid && !_draft.value.composing.isCollapsed;

  bool get _canSend =>
      sessions.writable && !_composing && _draft.text.isNotEmpty;

  Future<void> _send({bool submit = false}) async {
    if (!_canSend) return;
    // Multiline text can execute even without a trailing Enter in a shell
    // without bracketed paste. Keep the terminal's existing paste safeguard.
    final text = _draft.text;
    if (text.contains('\n')) {
      final id = sessions.active;
      if (!await widget.confirmMultiline(text) ||
          !mounted ||
          !_canSend ||
          sessions.active != id ||
          _draft.text != text) {
        return;
      }
    }
    sessions.render({
      'kind': 'paste',
      'text': text,
      if (submit) 'submit': true,
    });
    _draft.clear();
    setState(() => _compose = false);
  }

  void _onReturn() {
    if (_enter != _Enter.newline) _send(submit: _enter == _Enter.submit);
  }

  void _edit() {
    sessions.render({'kind': 'focus', 'show': false});
    setState(() => _compose = true);
  }

  Widget _composer(BuildContext context) {
    final c = context.or.colors;
    return ORShortcutSurface(
      expanded: true,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: ORSpace.xs),
              child: Focus(
                canRequestFocus: false,
                onKeyEvent: (_, event) {
                  if (_composing ||
                      _enter == _Enter.newline ||
                      HardwareKeyboard.instance.isShiftPressed ||
                      (event.logicalKey != LogicalKeyboardKey.enter &&
                          event.logicalKey != LogicalKeyboardKey.numpadEnter)) {
                    return KeyEventResult.ignored;
                  }
                  if (event is KeyDownEvent) _onReturn();
                  return KeyEventResult.handled;
                },
                child: TextField(
                  key: ValueKey(_enter),
                  controller: _draft,
                  focusNode: _editor,
                  autofocus: true,
                  keyboardType: TextInputType.multiline,
                  textInputAction: _enter == _Enter.newline
                      ? TextInputAction.newline
                      : TextInputAction.send,
                  minLines: 1,
                  maxLines: 5,
                  textAlignVertical: TextAlignVertical.top,
                  style: context.or.text.body.copyWith(
                    fontSize: 16,
                    color: c.textPrimary,
                  ),
                  cursorColor: c.accent,
                  autocorrect: false,
                  enableIMEPersonalizedLearning: false,
                  smartDashesType: SmartDashesType.disabled,
                  smartQuotesType: SmartQuotesType.disabled,
                  decoration: const InputDecoration(
                    isCollapsed: true,
                    filled: false,
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    contentPadding: EdgeInsets.symmetric(vertical: ORSpace.xs),
                  ),
                  inputFormatters: [
                    FilteringTextInputFormatter.deny(
                      RegExp(r'[\x00-\x09\x0B-\x1F\x7F]'),
                    ),
                    LengthLimitingTextInputFormatter(65536),
                  ],
                  // Flutter's default editing completion clears the composing
                  // range before onSubmitted. Inspect it while it is still live.
                  onEditingComplete: _onReturn,
                ),
              ),
            ),
          ),
          const SizedBox(height: ORSpace.xs),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              ORShortcutAction(
                icon: AppIcons.close,
                tooltip: S.of(context).termCancelEdit,
                onPressed: () => setState(() => _compose = false),
              ),
              ORShortcutAction(
                icon: AppIcons.notes,
                tooltip: S.of(context).termPhrases,
                onPressed: () => _phrases(context),
              ),
              ValueListenableBuilder<TextEditingValue>(
                valueListenable: _draft,
                builder: (context, _, _) => ORShortcutAction(
                  icon: AppIcons.send,
                  tooltip: S.of(context).termSendText,
                  primary: true,
                  onPressed: _canSend ? () => _send() : null,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final visible = widget.keyboardVisible;
    if (_collapsed) {
      return Align(
        alignment: Alignment.centerRight,
        heightFactor: 1,
        child: ORShortcutSurface(
          child: ORShortcutAction(
            icon: AppIcons.chevronUp,
            tooltip: S.of(context).termExpandKeys,
            onPressed: () => setState(() => _collapsed = false),
          ),
        ),
      );
    }
    if (_compose) return _composer(context);
    return LayoutBuilder(
      builder: (context, box) {
        // Reserve the fade after Ctrl+C, plus a clear gap before fixed controls.
        const interruptWidth = 54.0;
        const reserved =
            ORSpace.sm * 3 + interruptWidth + ORShortcutBar.fadeWidth;
        final cell = ((box.maxWidth - reserved) / 7).clamp(24.0, 36.0);
        return ORShortcutBar(
          keys: [
            for (final key in _order)
              ORShortcutKey(
                label: key == '粘贴' ? S.of(context).termPaste : key,
                width: _arrows.containsKey(key)
                    ? cell
                    : key == 'Ctrl+C'
                    ? interruptWidth
                    : null,
                tooltip: _arrows.containsKey(key)
                    ? S.of(context).termArrow(key)
                    : null,
                icon: _arrows[key],
                selected:
                    key == 'Ctrl' && sessions.ctrl ||
                    key == 'Alt' && sessions.alt,
                onTap: () => _press(key),
              ),
          ],
          actions: [
            const SizedBox(width: ORSpace.sm),
            ORShortcutAction(
              icon: AppIcons.sms,
              tooltip: S.of(context).termCompose,
              size: cell,
              onPressed: _edit,
              onLongPress: () {
                _edit();
                _phrases(context);
              },
            ),
            ORShortcutAction(
              icon: visible ? AppIcons.keyboardHide : AppIcons.keyboardAlt,
              tooltip: visible
                  ? S.of(context).termHideKeyboard
                  : S.of(context).termShowKeyboard,
              size: cell,
              onPressed: () => _keyboard(!visible),
              onLongPress: _customize,
            ),
            ORShortcutAction(
              icon: AppIcons.chevronDown,
              tooltip: S.of(context).termCollapseKeys,
              size: cell,
              onPressed: () => setState(() => _collapsed = true),
            ),
          ],
        );
      },
    );
  }
}
