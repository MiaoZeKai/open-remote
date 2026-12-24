// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openremote_client/openremote_client.dart';
import 'package:openremote_ui/openremote_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../device_tool_runtime.dart';
import '../mock.dart';
import '../state.dart';
import '../strings.dart';

const _loopback = '127.0.0.1';

Future<void> showPortMapping(BuildContext context, MockDevice target) async {
  final session = AppScope.of(context).client.session;
  if (session == null) return;
  await showOUDialog<void>(
    context,
    barrierDismissible: false,
    builder: (_) => _PortMappingDialog(target, session),
  );
}

typedef _Rule = ({String name, int local, int target});

bool _validPort(int? value) => value != null && value >= 1 && value <= 65535;

class _MappingRow {
  _MappingRow(this.rule);

  _Rule rule;
  DevicePortMapping? mapping;
  bool stopping = false;
  bool ended = false;
  String? error;
}

enum _RuleAction { edit, copy, delete }

class _PortMappingDialog extends StatefulWidget {
  const _PortMappingDialog(this.target, this.session);

  final MockDevice target;
  final StoredSession session;

  @override
  State<_PortMappingDialog> createState() => _PortMappingDialogState();
}

class _PortMappingDialogState extends State<_PortMappingDialog> {
  final _rows = <_MappingRow>[];
  late final _storageKey =
      'portMapping.rules.${jsonEncode([widget.session.server, widget.session.user, widget.target.id])}';
  SharedPreferences? _prefs;
  bool _loading = true;
  bool _saving = false;
  bool _saveFailed = false;
  _MappingRow? _starting;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString(_storageKey);
      final decoded = saved == null ? const [] : jsonDecode(saved) as List;
      final rules = <_MappingRow>[];
      for (final entry in decoded) {
        if (entry
            case {
              'name': final String name,
              'local': final int local,
              'target': final int target,
            }
            when name.trim().isNotEmpty &&
                (local == 0 || _validPort(local)) &&
                _validPort(target)) {
          rules.add(_MappingRow((name: name, local: local, target: target)));
        }
      }
      if (mounted) {
        setState(() {
          _prefs = prefs;
          _rows.addAll(rules);
        });
      }
    } catch (_) {
      // Keep editing unavailable if the saved list could not be read.
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<bool> _store(List<_Rule> rules) async {
    final prefs = _prefs;
    if (prefs == null || _saving) return false;
    setState(() {
      _saving = true;
      _saveFailed = false;
    });
    var saved = false;
    try {
      saved = await prefs.setString(
        _storageKey,
        jsonEncode([
          for (final rule in rules)
            {'name': rule.name, 'local': rule.local, 'target': rule.target},
        ]),
      );
    } catch (_) {
      // The current in-memory list is kept when the write fails.
    }
    if (!mounted) return false;
    setState(() {
      _saving = false;
      _saveFailed = !saved;
    });
    return saved;
  }

  MockDevice? _currentTarget(AppState state) {
    final session = state.client.session;
    if (session?.server != widget.session.server ||
        session?.token != widget.session.token) {
      return null;
    }
    return state.devices
        .where((device) => device.id == widget.target.id)
        .firstOrNull;
  }

  bool _available(MockDevice? device) =>
      device?.controllable == true &&
      device?.remote?.accepts == true &&
      device?.remote?.tools == true;

  Future<void> _edit({_MappingRow? row, _Rule? copy}) async {
    final state = AppScope.of(context);
    final enable = _available(_currentTarget(state)) && _starting == null;
    final s = S.of(context);
    final rule = await showOUDialog<_Rule>(
      context,
      builder: (_) => _PortRuleEditor(
        title: row == null ? s.portMappingAdd : s.portMappingEdit,
        initial: row?.rule ?? copy,
        enable: enable,
      ),
    );
    if (!mounted || rule == null) return;
    final next = [
      for (final item in _rows) identical(item, row) ? rule : item.rule,
      if (row == null) rule,
    ];
    if (!await _store(next) || !mounted) return;

    if (row == null) {
      final added = _MappingRow(rule);
      setState(() => _rows.add(added));
      if (enable) await _start(added);
      return;
    }

    final changedPorts =
        row.rule.local != rule.local || row.rule.target != rule.target;
    setState(() {
      row.rule = rule;
      row.error = null;
      row.ended = false;
    });
    if (changedPorts) await _stop(row);
    if (mounted && enable) await _start(row);
  }

  Future<void> _delete(_MappingRow row) async {
    if (!await _store([
          for (final item in _rows)
            if (!identical(item, row)) item.rule,
        ]) ||
        !mounted) {
      return;
    }
    setState(() => _rows.remove(row));
    await row.mapping?.close();
  }

  Future<void> _start(_MappingRow row) async {
    final state = AppScope.of(context);
    if (row.mapping != null ||
        !_rows.contains(row) ||
        _starting != null ||
        row.stopping ||
        !_available(_currentTarget(state))) {
      return;
    }
    final s = S.of(context);
    setState(() {
      _starting = row;
      row.error = null;
      row.ended = false;
    });
    try {
      final mapping = await state.deviceTools.openMapping(
        widget.target.id,
        row.rule.local,
        row.rule.target,
      );
      if (!mounted || !_available(_currentTarget(state))) {
        await mapping.close();
        return;
      }
      setState(() => row.mapping = mapping);
      unawaited(
        mapping.done.then((_) {
          if (!mounted || !identical(row.mapping, mapping)) return;
          setState(() {
            row.mapping = null;
            row.ended = true;
          });
        }),
      );
    } on ORClientFailure catch (error) {
      if (mounted) {
        setState(() => row.error = s.reason(error.message) ?? s.deviceToolFailed);
      }
    } catch (_) {
      if (mounted) setState(() => row.error = s.localPortInUse);
    } finally {
      if (mounted) setState(() => _starting = null);
    }
  }

  Future<void> _stop(_MappingRow row) async {
    final mapping = row.mapping;
    if (mapping == null) return;
    setState(() {
      row.mapping = null;
      row.stopping = true;
    });
    try {
      await mapping.close();
    } finally {
      if (mounted) setState(() => row.stopping = false);
    }
  }

  @override
  void dispose() {
    for (final row in _rows) {
      unawaited(row.mapping?.close());
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final device = _currentTarget(state);
    final online = device != null && device.presence != ORPresence.offline;
    final available = _available(device);
    final s = S.of(context);
    final c = context.or.colors;
    final t = context.or.text;
    return ORDialog(
      title: s.portMapping,
      closeTooltip: s.close,
      width: 700,
      scrollBody: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(AppIcons.computer, color: c.accent, size: 20),
              const SizedBox(width: ORSpace.sm),
              Flexible(
                child: Text(
                  device?.name ?? widget.target.name,
                  style: t.body,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: ORSpace.md),
              ORPresenceDot(
                presence: online ? ORPresence.online : ORPresence.offline,
              ),
              const SizedBox(width: ORSpace.xs),
              Text(online ? s.online : s.offline, style: t.caption),
            ],
          ),
          const SizedBox(height: ORSpace.md),
          const Divider(height: 1),
          const SizedBox(height: ORSpace.sm),
          Row(
            children: [
              Expanded(child: Text(s.portMappingRules, style: t.label)),
              ORButton(
                label: s.add,
                icon: AppIcons.add,
                size: ORButtonSize.small,
                onPressed: _prefs == null || _saving ? null : () => _edit(),
              ),
            ],
          ),
          const SizedBox(height: ORSpace.sm),
          Flexible(
            child: _loading
                ? ORLoadingState(
                    padding: const EdgeInsets.symmetric(vertical: ORSpace.lg),
                    message: s.loadingPortMappings,
                  )
                : _rows.isEmpty
                ? Padding(
                    padding: const EdgeInsets.symmetric(vertical: ORSpace.lg),
                    child: Text(
                      _prefs == null
                          ? s.portMappingReadFailed
                          : s.portMappingEmpty,
                      textAlign: TextAlign.center,
                      style: t.body.copyWith(color: c.textSecondary),
                    ),
                  )
                : ListView.separated(
                    primary: false,
                    shrinkWrap: true,
                    itemCount: _rows.length,
                    itemBuilder: (_, index) {
                      final row = _rows[index];
                      return KeyedSubtree(
                        key: ObjectKey(row),
                        child: _buildRow(context, row, available),
                      );
                    },
                    separatorBuilder: (_, _) =>
                        const SizedBox(height: ORSpace.sm),
                  ),
          ),
          if (_saveFailed) ...[
            const SizedBox(height: ORSpace.sm),
            Text(
              s.portMappingWriteFailed,
              style: t.caption.copyWith(color: c.danger),
            ),
          ],
          const SizedBox(height: ORSpace.sm),
          Text(
            online && !available
                ? s.deviceToolUnavailable
                : s.portMappingLifetime,
            style: t.caption,
          ),
        ],
      ),
    );
  }

  Widget _buildRow(BuildContext context, _MappingRow row, bool available) {
    final s = S.of(context);
    final c = context.or.colors;
    final t = context.or.text;
    final endpointStyle = t.caption.copyWith(color: c.textSecondary);
    final rule = row.rule;
    final mapping = row.mapping;
    final pending = identical(_starting, row);
    final busy = pending || row.stopping;
    final (status, statusColor) = switch ((
      pending,
      row.stopping,
      mapping != null,
      row.error != null,
    )) {
      (true, _, _, _) => (s.portMappingStarting, c.accent),
      (_, true, _, _) => (s.portMappingStopping, c.textSecondary),
      (_, _, true, _) =>
        available
            ? (s.portMappingEnabled, c.online)
            : (s.deviceToolUnavailable, c.warning),
      (_, _, _, true) => (s.portMappingFailed, c.danger),
      _ => (s.portMappingDisabled, c.textSecondary),
    };
    final local = mapping?.localPort ?? rule.local;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: c.surfaceMuted,
        borderRadius: BorderRadius.circular(ORRadius.md),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: ORSpace.md,
          vertical: ORSpace.sm,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Tooltip(
                    message: rule.name,
                    child: Text(
                      rule.name,
                      style: t.body,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
                const SizedBox(width: ORSpace.sm),
                Tooltip(
                  message: mapping == null
                      ? s.portMappingEnable
                      : s.portMappingDisable,
                  child: ORSwitch(
                    value: mapping != null,
                    onChanged:
                        _saving ||
                            busy ||
                            (mapping == null &&
                                (!available || _starting != null))
                        ? null
                        : (enable) => enable ? _start(row) : _stop(row),
                  ),
                ),
                PopupMenuButton<_RuleAction>(
                  tooltip: s.more,
                  enabled: !_saving && !busy,
                  onSelected: (action) {
                    switch (action) {
                      case _RuleAction.edit:
                        _edit(row: row);
                      case _RuleAction.copy:
                        _edit(
                          copy: (
                            name: s.portMappingCopyName(rule.name),
                            local: 0,
                            target: rule.target,
                          ),
                        );
                      case _RuleAction.delete:
                        _delete(row);
                    }
                  },
                  itemBuilder: (_) => [
                    PopupMenuItem(
                      value: _RuleAction.edit,
                      child: Text(s.portMappingEdit),
                    ),
                    PopupMenuItem(
                      value: _RuleAction.copy,
                      child: Text(s.portMappingCopy),
                    ),
                    PopupMenuItem(
                      value: _RuleAction.delete,
                      child: Text(s.delete),
                    ),
                  ],
                ),
              ],
            ),
            Wrap(
              spacing: ORSpace.md,
              runSpacing: ORSpace.xs,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                SelectableText(
                  '${s.localPort}  ${local == 0 ? s.portMappingAuto : '$_loopback:$local'}',
                  style: endpointStyle,
                ),
                const Icon(AppIcons.forward, size: 14),
                Text(
                  '${s.targetAddress}  $_loopback:${rule.target}',
                  style: endpointStyle,
                ),
                Text(status, style: t.label.copyWith(color: statusColor)),
              ],
            ),
            if (row.error != null || row.ended) ...[
              const SizedBox(height: ORSpace.xs),
              Text(
                row.error ?? s.portMappingEnded,
                style: t.caption.copyWith(
                  color: row.error == null ? c.textSecondary : c.danger,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _PortRuleEditor extends StatefulWidget {
  const _PortRuleEditor({
    required this.title,
    required this.initial,
    required this.enable,
  });

  final String title;
  final _Rule? initial;
  final bool enable;

  @override
  State<_PortRuleEditor> createState() => _PortRuleEditorState();
}

class _PortRuleEditorState extends State<_PortRuleEditor> {
  late final _name = TextEditingController(text: widget.initial?.name);
  late final _local = TextEditingController(
    text: widget.initial == null || widget.initial!.local == 0
        ? ''
        : widget.initial!.local.toString(),
  );
  late final _target = TextEditingController(
    text: widget.initial?.target.toString(),
  );

  @override
  void dispose() {
    _name.dispose();
    _local.dispose();
    _target.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final t = context.or.text;
    final name = _name.text.trim();
    final local = _local.text.isEmpty ? 0 : int.tryParse(_local.text);
    final target = int.tryParse(_target.text);
    final ready =
        name.isNotEmpty &&
        (local == 0 || _validPort(local)) &&
        _validPort(target);

    Widget portField(TextEditingController controller, String placeholder) =>
        ORTextField(
          controller: controller,
          placeholder: placeholder,
          keyboardType: TextInputType.number,
          inputFormatters: [
            FilteringTextInputFormatter.digitsOnly,
            LengthLimitingTextInputFormatter(5),
          ],
          onChanged: (_) => setState(() {}),
        );

    return ORDialog(
      title: widget.title,
      showClose: false,
      actions: [
        ORButton(
          label: s.cancel,
          variant: ORButtonVariant.secondary,
          onPressed: () => Navigator.pop(context),
        ),
        ORButton(
          label: widget.enable ? s.portMappingSaveEnable : s.save,
          onPressed: ready
              ? () => Navigator.pop(context, (
                  name: name,
                  local: local!,
                  target: target!,
                ))
              : null,
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(s.portMappingName, style: t.label),
          const SizedBox(height: ORSpace.xs),
          ORTextField(controller: _name, onChanged: (_) => setState(() {})),
          const SizedBox(height: ORSpace.sm),
          Text(s.localPort, style: t.label),
          const SizedBox(height: ORSpace.xs),
          portField(_local, s.localPortAutomatic),
          const SizedBox(height: ORSpace.sm),
          Text(s.targetAddress, style: t.label),
          const SizedBox(height: ORSpace.xs),
          Text(_loopback, style: t.body),
          const SizedBox(height: ORSpace.sm),
          Text(s.targetPort, style: t.label),
          const SizedBox(height: ORSpace.xs),
          portField(_target, '1–65535'),
        ],
      ),
    );
  }
}
