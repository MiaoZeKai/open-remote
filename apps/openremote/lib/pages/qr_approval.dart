// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:openremote_client/openremote_client.dart';
import 'package:openremote_ui/openremote_ui.dart';

import '../qr_pairing.dart';
import '../state.dart';
import '../strings.dart';
import 'login.dart' show describeFailure;

bool get canScanQr =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS);

Future<void> openQrScanner(BuildContext context) =>
    Navigator.of(context)
        .push<void>(MaterialPageRoute(builder: (_) => const QrApprovalPage()));

/// Pairing and sign-in use the same camera, but only sign-in can access the
/// account. A LAN code supplies an address, never a decision to trust a peer.
class QrApprovalPage extends StatefulWidget {
  const QrApprovalPage({super.key});

  @override
  State<QrApprovalPage> createState() => _QrApprovalPageState();
}

class _QrApprovalPageState extends State<QrApprovalPage> {
  late final _client = AppScope.of(context).client;
  StoredSession? _account;
  String? _code;
  QrRequest? _request;
  String? _error;
  bool _busy = false;
  bool _approved = false;
  int _cameraAttempt = 0;

  void _onDetect(BarcodeCapture capture) {
    if (_busy || _request != null || _error != null || _approved) return;
    for (final barcode in capture.barcodes) {
      if (barcode.rawValue case final String value
          when barcode.format == BarcodeFormat.qrCode) {
        unawaited(_scan(value));
        break;
      }
    }
  }

  Future<void> _scan(String raw) async {
    final s = S.of(context);
    final g = AppScope.of(context);
    final uri = Uri.tryParse(raw);
    if (uri != null && uri.scheme == 'openremote' && uri.host == 'lan') {
      if (!g.supportsLan || !g.lan.ready) {
        setState(() => _error = s.lanFailure);
        return;
      }
      final invite = LanInvite.parse(uri);
      if (invite == null || !g.lan.addInvite(invite)) {
        setState(() => _error = s.lanInvalidAddress);
        return;
      }
      _busy = true;
      showOUToast(context, s.lanConnecting(g.lan.connecting));
      Navigator.of(context).pop();
      return;
    }
    final direct = QrScan.parse(raw);
    final pairing = direct == null ? QrPairingCode.parse(raw) : null;
    if (direct == null && pairing == null) {
      setState(() => _error = s.qrInvalid);
      return;
    }
    final account = _client.session;
    final server = _client.server;
    if (account == null || server == null) {
      setState(() => _error = s.qrSignInFirst);
      return;
    }
    if (direct != null && direct.server != server) {
      setState(() => _error = s.qrWrongServer);
      return;
    }

    setState(() => _busy = true);
    try {
      final code = direct?.code ?? await joinQrPairing(pairing!, server);
      if (!mounted) return;
      if (_client.session?.token != account.token) {
        setState(() => _error = s.qrSignInFirst);
        return;
      }
      final request = await _client.qrInfo(code);
      if (!mounted) return;
      setState(() {
        if (request.approved) {
          _error = s.qrAlreadyApproved;
        } else {
          _account = account;
          _code = code;
          _request = request;
        }
      });
    } on ORClientFailure catch (e) {
      if (mounted) setState(() => _error = _failure(s, e));
    } on StateError {
      if (mounted) setState(() => _error = s.qrLanConnectFailed);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _approve() async {
    final request = _request;
    final code = _code;
    final clientSession = _client.session;
    if (_busy || request == null || code == null) return;
    final s = S.of(context);
    if (clientSession == null || clientSession.token != _account?.token) {
      setState(() {
        _request = null;
        _error = s.qrSignInFirst;
      });
      return;
    }
    if (request.expires <= DateTime.now().millisecondsSinceEpoch ~/ 1000) {
      setState(() {
        _request = null;
        _error = s.qrRequestExpired;
      });
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await _client.approveQr(code);
      if (mounted) setState(() => _approved = true);
    } on ORClientFailure catch (e) {
      if (!mounted) return;
      setState(() {
        _error = _failure(s, e);
        if (e.code == ORClientFailure.expired ||
            e.code == ORClientFailure.notAuthenticated ||
            e.code == 'http_409') {
          _request = null;
        }
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _failure(S s, ORClientFailure e) => switch (e.code) {
    ORClientFailure.expired => s.qrRequestExpired,
    ORClientFailure.notAuthenticated => s.qrSignInFirst,
    'http_409' => s.qrAlreadyApproved,
    _ => describeFailure(s, e),
  };

  void _scanAgain() {
    setState(() {
      _account = null;
      _code = null;
      _request = null;
      _error = null;
      _cameraAttempt++;
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final c = context.or.colors;
    return Scaffold(
      backgroundColor: c.background,
      appBar: ORTopBar.page(title: Text(s.scanQr)),
      body: SafeArea(
        top: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.all(ORSpace.xl),
              children: _content(context, s),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _content(BuildContext context, S s) {
    final t = context.or.text;
    final c = context.or.colors;
    final request = _request;
    final error = _error;
    if (_approved) {
      return [
        Icon(
          AppIcons.checkCircle,
          size: 44,
          opticalSize: AppIcons.opticalSizeFor(44),
          color: c.online,
        ),
        const SizedBox(height: ORSpace.lg),
        Text(s.qrApproved, textAlign: TextAlign.center, style: t.title),
        const SizedBox(height: ORSpace.xl),
        ORButton(
          label: s.done,
          expand: true,
          onPressed: () => Navigator.pop(context),
        ),
      ];
    }
    if (request != null) {
      final device = s.platformLabel(request.platform);
      return [
        Text(request.deviceName, style: t.title),
        Text(device, style: t.caption.copyWith(color: c.textSecondary)),
        const SizedBox(height: ORSpace.md),
        Text('${s.myAccount}  ${_account?.user ?? ''}', style: t.body),
        const SizedBox(height: ORSpace.xl),
        Text(s.qrCheck, style: t.label),
        const SizedBox(height: ORSpace.xs),
        Text(
          request.check,
          style: t.mono.copyWith(fontSize: 26, letterSpacing: 4),
        ),
        const SizedBox(height: ORSpace.sm),
        Text(s.qrCompareCode, style: t.body),
        if (error != null) ...[
          const SizedBox(height: ORSpace.md),
          Text(error, style: t.caption.copyWith(color: c.danger)),
        ],
        const SizedBox(height: ORSpace.xl),
        ORButton(
          label: s.qrApprove,
          expand: true,
          onPressed: _busy ? null : _approve,
        ),
        const SizedBox(height: ORSpace.sm),
        ORButton(
          label: s.cancel,
          expand: true,
          variant: ORButtonVariant.ghost,
          onPressed: _busy ? null : () => Navigator.pop(context),
        ),
      ];
    }
    if (_busy) return [ORLoadingState(message: s.loadingQrLogin)];
    final canPair = AppScope.of(context).supportsLan;
    if (error != null || (!canPair && _client.session == null)) {
      return [
        Text(
          error ?? s.qrSignInFirst,
          textAlign: TextAlign.center,
          style: t.body,
        ),
        if (canPair || _client.session != null) ...[
          const SizedBox(height: ORSpace.xl),
          ORButton(label: s.qrScanAgain, expand: true, onPressed: _scanAgain),
        ],
      ];
    }
    return [
      ClipRRect(
        borderRadius: BorderRadius.circular(ORRadius.lg),
        child: AspectRatio(
          aspectRatio: 1,
          child: MobileScanner(
            key: ValueKey(_cameraAttempt),
            onDetect: _onDetect,
            overlayBuilder: (_, _) => const FractionallySizedBox(
              widthFactor: 0.68,
              heightFactor: 0.68,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    border: Border.fromBorderSide(
                      BorderSide(color: Colors.white70, width: 2),
                    ),
                    borderRadius: BorderRadius.all(Radius.circular(14)),
                  ),
                ),
              ),
            ),
            errorBuilder: (_, error) => ColoredBox(
              color: c.surface,
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(ORSpace.lg),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        error.errorCode ==
                                MobileScannerErrorCode.permissionDenied
                            ? s.qrCameraDenied
                            : s.qrCameraFailed,
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: ORSpace.md),
                      ORButton(label: s.refresh, onPressed: _scanAgain),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
      const SizedBox(height: ORSpace.lg),
      Text(
        canPair ? s.lanScanHint : s.scanDesktopQr,
        textAlign: TextAlign.center,
        style: t.body,
      ),
    ];
  }
}
