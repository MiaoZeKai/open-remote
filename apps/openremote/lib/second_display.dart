// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openremote_client/openremote_client.dart';
import 'package:openremote_native/openremote_native.dart';

import 'pages/video_settings.dart' show VideoChoice;
import 'strings.dart';

const _displayMode = 'second-display';
const _viewOnlyEvent = 'second-display-view-only';

enum SecondDisplayQuality {
  high('uhd'),
  balanced('balanced'),
  smooth('smooth');

  const SecondDisplayQuality(this.profile);
  final String profile;
}

enum SecondDisplayPhase { connecting, connected, disconnecting }

const secondDisplayResolutions = [
  (1920, 1080),
  (1600, 900),
  (1366, 768),
  (1280, 720),
];

class SecondDisplay extends ChangeNotifier {
  SecondDisplay(this.client);

  final OpenRemoteClient client;

  static bool get canReceive =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  (int, int) resolution = secondDisplayResolutions.first;
  bool portrait = false;
  SecondDisplayQuality quality = SecondDisplayQuality.high;
  SecondDisplayPhase? phase;
  String? targetId, targetName, hostError;

  void clearHostError() {
    if (hostError == null) return;
    hostError = null;
    _notify();
  }
  ORRemoteHost? _host;
  Completer<void>? _hostEnded;
  Timer? _hostTimeout;
  int _hostAttempt = 0;
  bool? _hostViewOnly;
  bool _changingViewOnly = false;

  bool get hostViewOnly => _hostViewOnly ?? false;
  bool get canSetHostViewOnly =>
      phase == SecondDisplayPhase.connected &&
      _hostViewOnly != null &&
      !_changingViewOnly;

  bool foreground = true;
  SecondDisplayInvite? invite;
  ORRemoteViewer? viewer;
  Size? videoSize;
  bool inputReady = false;
  bool videoReady = false;
  bool receiverViewOnly = false;
  String? receiverError;
  Timer? _receiverTimeout;
  int _receiverAttempt = 0;
  bool _disposed = false;

  Future<void> connect(RemoteDevice target) async {
    final session = client.session, device = client.device;
    if (_disposed ||
        phase != null ||
        !target.displayReady ||
        session == null ||
        device == null) {
      return;
    }
    final attempt = ++_hostAttempt;
    _hostEnded = Completer<void>();
    targetId = target.id;
    targetName = target.name;
    phase = SecondDisplayPhase.connecting;
    hostError = null;
    notifyListeners();
    try {
      final (width, height) = resolution;
      final host = await ORRemoteHost.start(
        server: session.server,
        token: session.token,
        device: device.id,
        name: device.name,
        secondDisplay: {
          'target': target.id,
          'profile': quality.profile,
          'width': portrait ? height : width,
          'height': portrait ? width : height,
        },
      );
      _host = host;
      host.events.listen(
        (event) {
          if (_host != host) return;
          switch (event['kind']) {
            case 'request':
              if (phase == SecondDisplayPhase.connecting) {
                unawaited(_answerDisplay(host));
              }
            case 'connected':
              if (phase != SecondDisplayPhase.connecting) return;
              _hostTimeout?.cancel();
              phase = SecondDisplayPhase.connected;
              _notify();
            case _viewOnlyEvent when event['viewOnly'] is bool:
              _hostViewOnly = event['viewOnly'] as bool;
              _changingViewOnly = false;
              _notify();
            case 'error':
              hostError = event['error'] as String? ?? 'second-display-failed';
              _notify();
            case 'ended':
              if (phase == SecondDisplayPhase.connecting) {
                hostError ??= 'second-display-failed';
              }
              _finishHosting();
          }
        },
        onDone: () {
          if (_host == host) _finishHosting();
        },
      );
      if (_disposed ||
          attempt != _hostAttempt ||
          client.session?.token != session.token ||
          phase == SecondDisplayPhase.disconnecting) {
        await host.stop();
        return;
      }
      _hostTimeout = Timer(const Duration(seconds: 80), () {
        hostError = 'second-display-timeout';
        unawaited(disconnect());
      });
    } on PlatformException catch (error) {
      hostError = error.code;
      _finishHosting();
    } on MissingPluginException {
      hostError = 'unsupported';
      _finishHosting();
    }
  }

  Future<void> _answerDisplay(ORRemoteHost host) async {
    try {
      await host.answer(_displayMode);
    } on PlatformException catch (error) {
      hostError = error.code;
      await disconnect();
    }
  }

  Future<void> setHostViewOnly(bool value) async {
    final host = _host;
    if (host == null || !canSetHostViewOnly || hostViewOnly == value) return;
    _changingViewOnly = true;
    hostError = null;
    _notify();
    final queued = await host
        .setSecondDisplayViewOnly(value)
        .onError<PlatformException>((_, _) => false)
        .onError<MissingPluginException>((_, _) => false);
    if (queued || host != _host) return;
    _changingViewOnly = false;
    hostError = 'second-display-failed';
    _notify();
  }

  void _finishHosting() {
    _hostTimeout?.cancel();
    _host = null;
    _hostViewOnly = null;
    _changingViewOnly = false;
    phase = null;
    targetId = targetName = null;
    _hostEnded?.complete();
    _hostEnded = null;
    _notify();
  }

  Future<void> disconnect() async {
    if (phase == null) return;
    if (phase != SecondDisplayPhase.disconnecting) {
      ++_hostAttempt;
      _hostTimeout?.cancel();
      phase = SecondDisplayPhase.disconnecting;
      _notify();
      try {
        await _host?.stop();
      } on PlatformException catch (error) {
        hostError = error.code;
        _notify();
      }
    }
    await _hostEnded?.future.timeout(
      const Duration(seconds: 8),
      onTimeout: () {},
    );
  }

  void setForeground(bool active) {
    if (!canReceive || foreground == active) return;
    foreground = active;
    client.setSecondDisplayReady(active);
    if (!active) stopReceiving();
  }

  Future<void> receive(SecondDisplayInvite request) async {
    final session = client.session, device = client.device;
    if (_disposed ||
        !foreground ||
        invite != null ||
        session == null ||
        device == null ||
        !request.expires.isAfter(DateTime.now())) {
      return;
    }
    final attempt = ++_receiverAttempt;
    invite = request;
    receiverError = null;
    _notify();
    _receiverTimeout = Timer(
      const Duration(seconds: 75),
      () => _receiveFailed('second-display-timeout'),
    );
    try {
      final running = await ORRemoteViewer.start(
        server: session.server,
        token: session.token,
        source: device.id,
        target: request.host,
        mode: _displayMode,
        displayId: request.id,
        profile: request.profile,
        softwareDecode: await VideoChoice.softwareDecode(),
      );
      if (_disposed ||
          attempt != _receiverAttempt ||
          client.session?.token != session.token) {
        await running.stop();
        return;
      }
      viewer = running;
      running.events.listen(
        (event) {
          if (viewer != running) return;
          switch (event['kind']) {
            case 'channel' when event['channel'] == 'input-v1':
              inputReady = true;
            case _viewOnlyEvent when event['viewOnly'] is bool:
              receiverViewOnly = event['viewOnly'] as bool;
            case 'video-size':
              final width = event['width'], height = event['height'];
              if (width is num && height is num && width > 0 && height > 0) {
                videoSize = Size(width.toDouble(), height.toDouble());
              }
            case 'video-output-first':
              // Native emits this when a decoder has actually output a frame.
              videoReady = true;
              _receiverTimeout?.cancel();
            case 'error':
              _receiveFailed(
                event['error'] as String? ?? 'second-display-failed',
              );
              return;
            case 'ended':
              if (videoReady) {
                stopReceiving();
              } else {
                _receiveFailed('second-display-failed');
              }
              return;
          }
          _notify();
        },
        onDone: () {
          if (viewer == running) stopReceiving();
        },
      );
      _notify();
    } on PlatformException catch (error) {
      if (attempt == _receiverAttempt) _receiveFailed(error.code);
    } on MissingPluginException {
      if (attempt == _receiverAttempt) _receiveFailed('unsupported');
    }
  }

  void _receiveFailed(String error) {
    receiverError = error;
    _clearViewer();
    _notify();
  }

  void stopReceiving() {
    if (invite == null) return;
    invite = null;
    receiverError = null;
    _clearViewer();
    _notify();
  }

  void _clearViewer() {
    ++_receiverAttempt;
    _receiverTimeout?.cancel();
    final running = viewer;
    viewer = null;
    videoSize = null;
    videoReady = inputReady = false;
    receiverViewOnly = false;
    if (running != null) {
      running.releaseAll();
      unawaited(running.stop());
    }
  }

  void endSessions() {
    unawaited(disconnect());
    stopReceiving();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    endSessions();
    super.dispose();
  }
}

String secondDisplayError(S strings, String error) => switch (error) {
  'permission-screen' => strings.secondDisplayScreenPermission,
  'permission-input' => strings.secondDisplayInputPermission,
  'second-display-driver' => strings.secondDisplayDriver,
  'second-display-create-failed' => strings.secondDisplayCreateFailed,
  'second-display-lost' => strings.secondDisplayLost,
  'second-display-cleanup-failed' => strings.secondDisplayCleanupFailed,
  'second-display-timeout' => strings.secondDisplayTimeout,
  'second-display-failed' ||
  'unsupported' ||
  'helper_missing' ||
  'start_failed' ||
  'invalid_request' ||
  '' => strings.secondDisplayFailed,
  _ => error,
};
