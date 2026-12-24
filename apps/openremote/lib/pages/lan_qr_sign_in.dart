// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openremote_client/openremote_client.dart';
import 'package:openremote_ui/openremote_ui.dart';

import '../host_name.dart';
import '../qr_pairing.dart';
import '../state.dart';
import '../strings.dart';

bool get canPairLoginQr =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.macOS ||
        defaultTargetPlatform == TargetPlatform.windows ||
        defaultTargetPlatform == TargetPlatform.linux);

class LanQrSignIn extends StatefulWidget {
  const LanQrSignIn({super.key, required this.onSignedIn});

  final VoidCallback onSignedIn;

  @override
  State<LanQrSignIn> createState() => _LanQrSignInState();
}

class _LanQrSignInState extends State<LanQrSignIn> {
  late final _state = AppScope.of(context);
  QrPairingListener? _listener;
  OpenRemoteClient? _client;
  QrTicket? _ticket;
  Timer? _poll;
  Timer? _expiry;
  Uri? _previousServer;
  String? _error;
  bool _expired = false;
  bool _checking = false;
  bool _claimed = false;
  int _attempt = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_start());
    });
  }

  bool _active(int attempt) => mounted && attempt == _attempt;

  Future<void> _start() async {
    _release();
    final attempt = _attempt;
    _previousServer = _state.client.server;
    setState(() {
      _error = null;
      _expired = false;
      _checking = false;
      _claimed = false;
    });
    try {
      final listener = await openQrPairing((server) => _issue(server, attempt));
      if (!_active(attempt)) {
        await listener.close();
        return;
      }
      setState(() => _listener = listener);
      _expiry = Timer(qrPairingLifetime, () {
        if (_active(attempt) && _ticket == null) _expire();
      });
    } catch (_) {
      if (_active(attempt)) {
        setState(() => _error = S.of(context).qrLanUnavailable);
      }
    }
  }

  Future<String> _issue(Uri server, int attempt) async {
    if (!_active(attempt) || _expired) throw StateError('Pairing ended');
    final device = _state.client.device;
    final client = OpenRemoteClient()..device = device;
    _client = client;
    _expiry?.cancel();
    try {
      client.setServer(server.toString());
      final ticket = await client.startQr(
        deviceName: device?.name ?? localDeviceName(),
        platform: device?.platform ?? localPlatform(),
      );
      if (!_active(attempt)) {
        await client.cancelQr(ticket);
        throw StateError('Pairing ended');
      }
      setState(() => _ticket = ticket);
      _poll = Timer.periodic(
        const Duration(seconds: 1),
        (_) => _claim(attempt),
      );
      return ticket.code;
    } on ORClientFailure catch (error) {
      if (_active(attempt)) {
        setState(
          () => _error = S.of(context).reason(error.message) ?? S.of(context).qrLanConnectFailed,
        );
      }
      rethrow;
    }
  }

  Future<void> _claim(int attempt) async {
    final client = _client;
    final ticket = _ticket;
    if (!_active(attempt) || _checking || client == null || ticket == null) {
      return;
    }
    if (ticket.expires <= DateTime.now().millisecondsSinceEpoch ~/ 1000) {
      _expire();
      return;
    }
    _checking = true;
    try {
      final account = await client.claimQr(ticket);
      if (account == null) return;
      if (!_active(attempt)) {
        await client.signOut();
        return;
      }
      _claimed = true;
      _poll?.cancel();
      await _state.acceptPairedQr(client.session!, _previousServer);
      if (_active(attempt)) widget.onSignedIn();
    } on ORClientFailure catch (error) {
      if (!_active(attempt)) return;
      if (error.code == ORClientFailure.expired) {
        _expire();
      } else if (error.code != ORClientFailure.network || _claimed) {
        _poll?.cancel();
        if (_claimed) unawaited(client.signOut());
        setState(() => _error = S.of(context).reason(error.message) ?? S.of(context).loginFailed);
      }
    } finally {
      if (_active(attempt)) _checking = false;
    }
  }

  void _expire() {
    _release();
    setState(() => _expired = true);
  }

  void _release() {
    _attempt++;
    _poll?.cancel();
    _expiry?.cancel();
    unawaited(_listener?.close());
    _listener = null;
    final client = _client;
    final ticket = _claimed ? null : _ticket;
    _client = null;
    _ticket = null;
    if (client != null) unawaited(_closeClient(client, ticket));
  }

  Future<void> _closeClient(OpenRemoteClient client, QrTicket? ticket) async {
    if (ticket != null) await client.cancelQr(ticket);
    client.close();
  }

  @override
  void dispose() {
    _release();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final c = context.or.colors;
    final t = context.or.text;
    final link = _listener?.code.link;
    final ticket = _ticket;
    final error = _error;
    final refresh = _expired || error != null;
    return Column(
      children: [
        if (link != null || refresh)
          ORPressable(
            onTap: refresh ? _start : null,
            semanticLabel: s.refresh,
            builder: (_, _) => ORQrPlaceholder(
              size: 212,
              data: link?.toString(),
              expired: refresh,
              expiredLabel: error == null ? s.qrExpired : s.refresh,
            ),
          )
        else
          SizedBox(
            height: 212,
            child: ORLoadingState(message: s.loadingQrCode),
          ),
        if (error != null) ...[
          const SizedBox(height: ORSpace.sm),
          Text(
            error,
            style: t.caption.copyWith(color: c.danger),
            textAlign: TextAlign.center,
          ),
        ] else if (ticket != null) ...[
          const SizedBox(height: ORSpace.sm),
          Text(
            '${s.qrCheck}  ${ticket.check}',
            style: t.caption.copyWith(letterSpacing: 1),
          ),
          const SizedBox(height: ORSpace.xs),
          Text(
            ticket.link.origin,
            style: t.caption,
            textAlign: TextAlign.center,
          ),
          Text(
            s.qrLanWaitingApproval,
            style: t.caption,
            textAlign: TextAlign.center,
          ),
        ],
      ],
    );
  }
}
