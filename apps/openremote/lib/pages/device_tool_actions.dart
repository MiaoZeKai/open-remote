// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:openremote_client/openremote_client.dart';
import 'package:openremote_ui/openremote_ui.dart';

import '../mock.dart';
import '../state.dart';
import '../strings.dart';
import 'device_tools.dart';

Future<bool> askDeviceToolApproval(
  BuildContext anchor,
  IncomingDeviceTool request,
) async {
  final navigator = Navigator.of(anchor, rootNavigator: true);
  Route<bool>? route;
  final timer = Timer(
    DateTime.fromMillisecondsSinceEpoch(request.expires! * 1000)
        .difference(DateTime.now()),
    () {
      if (navigator.mounted && route?.isActive == true) {
        navigator.removeRoute(route!, false);
      }
    },
  );
  try {
    return await showOUDialog<bool>(
          anchor,
          builder: (context) {
            route = ModalRoute.of<bool>(context);
            final s = S.of(context);
            final from = request.from ?? s.unknownDevice;
            final mapping = request.operation == 'map';
            final tool = request.operation == 'restart'
                ? s.restartDevice
                : s.shutdownDevice;
            return ORDialog(
              title: mapping ? s.portMapping : tool,
              closeTooltip: s.deny,
              actions: [
                ORButton(
                  label: s.deny,
                  variant: ORButtonVariant.secondary,
                  onPressed: () => Navigator.pop(context, false),
                ),
                ORButton(
                  label: s.accept,
                  variant: mapping
                      ? ORButtonVariant.primary
                      : ORButtonVariant.danger,
                  onPressed: () => Navigator.pop(context, true),
                ),
              ],
              child: Text(
                mapping
                    ? s.incomingPortMapping(from, request.port!)
                    : s.incomingPowerTool(from, tool),
                style: context.or.text.body,
              ),
            );
          },
        ) ??
        false;
  } finally {
    timer.cancel();
  }
}

Future<void> runDeviceTool(
  BuildContext context,
  MockDevice target,
  DeviceTool tool,
) async {
  final s = S.of(context);
  final state = AppScope.of(context);
  final session = state.client.session;
  final peer = state.localServices(target.id) ? state.lan.paired[target.id] : null;
  if (session == null && peer == null) return;
  if (tool != DeviceTool.wake) {
    final action = tool.label(s);
    final confirmed = await showOUDialog<bool>(
      context,
      builder: (dialogContext) => ORDialog(
        title: action,
        closeTooltip: s.cancel,
        actions: [
          ORButton(
            label: s.cancel,
            variant: ORButtonVariant.secondary,
            onPressed: () => Navigator.pop(dialogContext, false),
          ),
          ORButton(
            label: action,
            variant: ORButtonVariant.danger,
            onPressed: () => Navigator.pop(dialogContext, true),
          ),
        ],
        child: Text(s.requestPowerTool(target.name, action)),
      ),
    );
    if (confirmed != true ||
        !context.mounted ||
        (peer == null
            ? !_sameSession(state, session!)
            : state.lan.paired[target.id] != peer)) {
      return;
    }
  }
  void message(String text) {
    if (context.mounted) showOUToast(context, text);
  }

  message(tool == DeviceTool.wake ? s.sendingWake : s.waitingDeviceTool);
  try {
    if (peer != null) {
      await state.lan.call(target.id, tool.name);
    } else {
      await state.client.requestDeviceTool(target.id, tool.name);
    }
    message(tool == DeviceTool.wake ? s.wakePacketSent : s.deviceToolSent);
  } on ORClientFailure catch (error) {
    message(s.reason(error.message) ?? s.deviceToolFailed);
  }
}

bool _sameSession(AppState state, StoredSession expected) {
  final current = state.client.session;
  return current?.server == expected.server && current?.token == expected.token;
}
