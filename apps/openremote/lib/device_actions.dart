// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'package:material_ui/material_ui.dart';
import 'package:openremote_client/openremote_client.dart';
import 'package:openremote_ui/openremote_ui.dart';

import 'mock.dart';
import 'state.dart';
import 'strings.dart';

/// Rename dialog for an account device. Returns true when renamed.
Future<bool> showRenameDeviceDialog(BuildContext context, MockDevice device) async {
  final g = AppScope.of(context);
  final controller = TextEditingController(text: device.name);
  String? error;
  var busy = false;
  final done = await showOUDialog<bool>(context, builder: (context) => StatefulBuilder(builder: (context, setState) {
    final s = S.of(context);
    Future<void> save() async {
      final name = controller.text.trim();
      if (busy || name.isEmpty || name.runes.length > 48) return;
      setState(() => busy = true);
      try {
        await g.renameDevice(device, name);
        if (context.mounted) Navigator.pop(context, true);
      } on ORClientFailure catch (e) {
        setState(() {
          busy = false;
          error = s.reason(e.message) ?? s.operationFailed;
        });
      }
    }

    return ORDialog(
      title: s.renameDevice,
      width: 400,
      closeTooltip: s.cancel,
      actions: [
        ORButton(label: s.cancel, variant: ORButtonVariant.secondary, onPressed: () => Navigator.pop(context, false)),
        ORButton(label: s.save, onPressed: busy ? null : save),
      ],
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        Text(s.deviceNameHint, style: context.or.text.label),
        const SizedBox(height: ORSpace.md),
        ORTextField(controller: controller, placeholder: device.name, prefixIcon: AppIcons.edit),
        if (error != null) ...[
          const SizedBox(height: ORSpace.sm),
          Text(error!, style: context.or.text.caption.copyWith(color: context.or.colors.danger)),
        ],
      ]),
    );
  }));
  controller.dispose();
  return done ?? false;
}

/// Confirms and removes an account device. Returns true when removed.
Future<bool> showDeleteDeviceDialog(BuildContext context, MockDevice device) async {
  final g = AppScope.of(context);
  String? error;
  var busy = false;
  final done = await showOUDialog<bool>(context, builder: (context) => StatefulBuilder(builder: (context, setState) {
    final s = S.of(context);
    Future<void> remove() async {
      if (busy) return;
      setState(() => busy = true);
      try {
        await g.removeDevice(device);
        if (context.mounted) Navigator.pop(context, true);
      } on ORClientFailure catch (e) {
        setState(() {
          busy = false;
          error = s.reason(e.message) ?? s.operationFailed;
        });
      }
    }

    return ORDialog(
      title: s.deleteDeviceConfirm,
      width: 400,
      closeTooltip: s.cancel,
      actions: [
        ORButton(label: s.cancel, variant: ORButtonVariant.secondary, onPressed: () => Navigator.pop(context, false)),
        ORButton(label: s.delete, variant: ORButtonVariant.danger, onPressed: busy ? null : remove),
      ],
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        Text(
          device.name,
          style: context.or.text.bodyStrong,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        const SizedBox(height: ORSpace.sm),
        Text(s.deleteDeviceHint, style: context.or.text.label),
        if (error != null) ...[
          const SizedBox(height: ORSpace.md),
          Text(error!, style: context.or.text.caption.copyWith(color: context.or.colors.danger)),
        ],
      ]),
    );
  }));
  return done ?? false;
}
