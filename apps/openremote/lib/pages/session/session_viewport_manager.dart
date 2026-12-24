// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'session_coordinator.dart';
import 'session_ipc_protocol.dart';
import 'session_ipc_transport.dart';
import '../../strings.dart';

/// Descriptor of a desired unified detached child window.
@immutable
class DesiredViewportWindow {
  const DesiredViewportWindow({
    required this.viewportId,
    required this.kind,
    required this.slot,
    required this.epoch,
    required this.streamToken,
    required this.title,
    required this.initialWidth,
    required this.initialHeight,
  });

  final String viewportId;
  final ViewportKind kind;
  final int slot;
  final int epoch;
  final String streamToken;
  final String title;
  final double initialWidth;
  final double initialHeight;
}

/// Handle returned by [ViewportWindowLauncher] for an open child window.
abstract class ViewportWindowHandle {
  String get windowId;
  SessionIpcTransport get transport;

  /// Routes an incoming `session.ipc` message from this child window.
  bool handleIncoming(Object? arguments);

  /// Sends a non-IPC window method (e.g. `appearance` or `close`).
  Future<void> invokeWindowMethod(String method, [Object? arguments]);

  /// Closes the child window cleanly.
  Future<void> close();
}

typedef ViewportWindowLauncher = Future<ViewportWindowHandle> Function(
  DesiredViewportWindow spec,
  Map<String, Object?> arguments,
);

class _MultiWindowViewportHandle implements ViewportWindowHandle {
  _MultiWindowViewportHandle(this._controller, this.transport);

  final WindowController _controller;

  @override
  final MultiWindowIpcTransport transport;

  @override
  String get windowId => _controller.windowId;

  @override
  bool handleIncoming(Object? arguments) => transport.handleIncoming(arguments);

  @override
  Future<void> invokeWindowMethod(String method, [Object? arguments]) async {
    try {
      await _controller.invokeMethod<void>(method, arguments);
    } on MissingPluginException {
      // Child window already torn down.
    } on PlatformException {
      // Child window already torn down.
    }
  }

  @override
  Future<void> close() => invokeWindowMethod('close');
}

class _OpenChildEntry {
  _OpenChildEntry({
    required this.spec,
    required this.handle,
    required this.openClock,
  });

  DesiredViewportWindow spec;
  final ViewportWindowHandle handle;
  final Stopwatch openClock;
  int? openLatencyMs;
}

/// Manages unified detached child windows (`display:*` and `window:*`) for a
/// [SessionCoordinator] on platforms with unified multi-window support (macOS).
///
/// Reconciles open child windows against native `streamTokens`, binds each
/// child's [SessionIpcTransport] into [SessionCoordinator.ipcHub], routes
/// incoming `session.ipc` messages, and tracks window open latency.
class SessionViewportManager {
  SessionViewportManager({
    required this.coordinator,
    this.mainWindowId,
    ViewportWindowLauncher? launcher,
  }) : _launcher = launcher ?? _defaultLauncher {
    coordinator.multiScreen.addListener(_onSourceChanged);
    coordinator.remoteWindows.addListener(_onSourceChanged);
    _syncEnabledFromSources();
  }

  final SessionCoordinator coordinator;
  String? mainWindowId;
  final ViewportWindowLauncher _launcher;

  final Map<String, _OpenChildEntry> _open = {};
  final Set<String> _opening = {};
  final Map<String, List<Object?>> _pendingIncoming = {};
  Map<String, Object?> _appearance = const {};
  bool _enabled = false;
  bool _disposed = false;
  int? _lastOpenLatencyMs;

  bool get enabled => _enabled;
  int get openCount => _open.length;
  Iterable<String> get openViewportIds => _open.keys;
  int? get lastOpenLatencyMs => _lastOpenLatencyMs;

  Map<String, Object?> get diagnostics => {
    'enabled': _enabled,
    'openCount': _open.length,
    'openViewports': _open.keys.toList(growable: false),
    'lastOpenLatencyMs': ?_lastOpenLatencyMs,
  };

  void setEnabled(bool value) {
    if (_enabled == value) return;
    _enabled = value;
    if (!_enabled) {
      unawaited(closeAll());
    } else {
      reconcile();
    }
  }

  void syncAppearance(Map<String, Object?> appearance) {
    if (mapEquals(_appearance, appearance)) return;
    _appearance = Map<String, Object?>.unmodifiable(appearance);
    for (final entry in _open.values.toList()) {
      unawaited(entry.handle.invokeWindowMethod('appearance', _appearance));
    }
  }

  void _syncEnabledFromSources() {
    final unified =
        coordinator.multiScreen.unifiedDetachedWindows ||
        coordinator.remoteWindows.unifiedDetachedWindows;
    if (unified && !_enabled) {
      _enabled = true;
    }
  }

  void _onSourceChanged() {
    if (_disposed) return;
    _syncEnabledFromSources();
    if (!_enabled) return;
    reconcile();
  }

  Map<String, DesiredViewportWindow> _computeDesired() {
    final desired = <String, DesiredViewportWindow>{};
    final ms = coordinator.multiScreen;
    if (ms.split) {
      for (final entry in ms.streamTokens.entries) {
        final slot = entry.key;
        final token = entry.value;
        if (token.isEmpty) continue;
        final tile = ms.tiles.where((t) => t.slot == slot).firstOrNull;
        final aspect = tile != null && tile.bounds.height > 0
            ? (tile.bounds.width / tile.bounds.height).clamp(0.5, 3.0)
            : 16.0 / 9.0;
        final contentW = math.min(960.0, math.max(560.0, 560.0 * aspect));
        final contentH = (contentW / aspect).clamp(320.0, 680.0);
        final id = 'display:$slot';
        final label = tile != null
            ? (ms.labels[tile.id] ?? S.ofSystem.screenNumber(slot + 1))
            : S.ofSystem.screenNumber(slot + 1);
        desired[id] = DesiredViewportWindow(
          viewportId: id,
          kind: ViewportKind.display,
          slot: slot,
          epoch: ms.epoch,
          streamToken: token,
          title: '${coordinator.deviceName} · $label',
          initialWidth: contentW.roundToDouble(),
          initialHeight: (contentH + 46).roundToDouble(),
        );
      }
    }

    final rw = coordinator.remoteWindows;
    for (final stream in rw.streams) {
      final token = rw.streamTokens[stream.slot];
      if (token == null || token.isEmpty) continue;
      final id = 'window:${stream.slot}';
      final canvas = stream.effectiveCanvasSize;
      final label = stream.title.isNotEmpty ? stream.title : stream.appName;
      desired[id] = DesiredViewportWindow(
        viewportId: id,
        kind: ViewportKind.appWindow,
        slot: stream.slot,
        epoch: stream.epoch,
        streamToken: token,
        title: '${coordinator.deviceName} · $label',
        initialWidth: canvas.width.clamp(360.0, 1280.0).roundToDouble(),
        initialHeight: (canvas.height.clamp(220.0, 820.0) + 46).roundToDouble(),
      );
    }
    return desired;
  }

  /// Reconciles currently open unified child windows against active native stream tokens.
  void reconcile() {
    if (_disposed || !_enabled) return;
    final desired = _computeDesired();

    // Update or open desired viewports.
    for (final spec in desired.values) {
      coordinator.setStreamToken(spec.viewportId, spec.streamToken);
      final existing = _open[spec.viewportId];
      if (existing != null) {
        existing.spec = spec;
      } else if (!_opening.contains(spec.viewportId)) {
        unawaited(_openViewport(spec));
      }
    }

    // Close viewports that are no longer desired.
    for (final vpId in _open.keys.toList()) {
      if (!desired.containsKey(vpId)) {
        unawaited(_closeViewport(vpId, reason: 'removed_by_host'));
      }
    }
  }

  Future<void> _openViewport(DesiredViewportWindow spec) async {
    if (_disposed || !_enabled || _opening.contains(spec.viewportId)) return;
    _opening.add(spec.viewportId);
    final clock = Stopwatch()..start();
    final args = <String, Object?>{
      'type': 'viewport',
      'sessionId': coordinator.sessionId,
      'viewportId': spec.viewportId,
      'kind': spec.kind.name,
      'slot': spec.slot,
      'epoch': spec.epoch,
      'streamToken': spec.streamToken,
      'title': spec.title,
      'name': coordinator.deviceName,
      'width': spec.initialWidth,
      'height': spec.initialHeight,
      'mainWindowId': ?mainWindowId,
      ..._appearance,
    };
    try {
      final handle = await _launcher(spec, args);
      if (_disposed || !_enabled || !_computeDesired().containsKey(spec.viewportId)) {
        unawaited(handle.close());
        handle.transport.dispose();
        return;
      }
      final entry = _OpenChildEntry(
        spec: spec,
        handle: handle,
        openClock: clock,
      );
      _open[spec.viewportId] = entry;
      coordinator.ipcHub.registerViewport(spec.viewportId, handle.transport);
      final buffered = _pendingIncoming.remove(spec.viewportId);
      if (buffered != null) {
        for (final msg in buffered) {
          entry.handle.handleIncoming(msg);
        }
      }
    } catch (_) {
      _pendingIncoming.remove(spec.viewportId);
      // Launcher failure (e.g. plugin unavailable in headless tests).
    } finally {
      _opening.remove(spec.viewportId);
    }
  }

  Future<void> _closeViewport(String viewportId, {required String reason}) async {
    final entry = _open.remove(viewportId);
    coordinator.setStreamToken(viewportId, null);
    if (entry == null) return;
    try {
      await entry.handle.transport.send(
        SessionIpcEnvelope(
          sessionId: coordinator.sessionId,
          seq: 0,
          type: 'session.closed',
          payload: {'reason': reason},
        ),
      );
    } catch (_) {}
    coordinator.ipcHub.unregisterViewport(viewportId);
    await entry.handle.close();
  }

  /// Called by [SessionCoordinator] when a child viewport sends `viewport.attach`.
  void handleViewportAttached(
    String viewportId,
    ViewportKind kind,
    int slot,
    int epoch,
  ) {
    final entry = _open[viewportId];
    if (entry == null || entry.openLatencyMs != null) return;
    entry.openClock.stop();
    final ms = entry.openClock.elapsedMilliseconds;
    entry.openLatencyMs = ms;
    _lastOpenLatencyMs = ms;
  }

  /// Called by [SessionCoordinator] when a child viewport detaches (dock button,
  /// drag-to-dock drop, or red traffic light close).
  void handleViewportDetached(String viewportId, String reason) {
    _open.remove(viewportId);
    coordinator.setStreamToken(viewportId, null);
    if (viewportId.startsWith('display:')) {
      final slot = int.tryParse(viewportId.substring('display:'.length));
      if (slot != null) {
        final tile = coordinator.multiScreen.tiles
            .where((t) => t.slot == slot)
            .firstOrNull;
        if (tile != null) {
          coordinator.multiScreen.dock(tile.id);
        }
      }
    } else if (viewportId.startsWith('window:')) {
      final slot = int.tryParse(viewportId.substring('window:'.length));
      if (slot != null) {
        final stream = coordinator.remoteWindows.streamForSlot(slot);
        if (stream != null) {
          coordinator.remoteWindows.closeWindow(stream.slot, stream.epoch);
        }
      }
    }
  }

  /// Routes an incoming `session.ipc` method call on the main window to the
  /// corresponding child viewport's [SessionIpcTransport].
  bool handleWindowMethod(String method, Object? arguments) {
    if (method != 'session.ipc') return false;
    final sender = MultiWindowIpcTransport.senderOf(arguments);
    if (sender != null) {
      final entry = _open[sender];
      if (entry != null) return entry.handle.handleIncoming(arguments);
      if (_opening.contains(sender)) {
        (_pendingIncoming[sender] ??= []).add(arguments);
        return true;
      }
    }
    // Fallback: route to the sole open child if sender tag was omitted.
    if (_open.length == 1) {
      return _open.values.first.handle.handleIncoming(arguments);
    }
    return false;
  }

  Future<void> closeAll({String reason = 'main_closed'}) async {
    _pendingIncoming.clear();
    final ids = _open.keys.toList();
    for (final id in ids) {
      await _closeViewport(id, reason: reason);
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    coordinator.multiScreen.removeListener(_onSourceChanged);
    coordinator.remoteWindows.removeListener(_onSourceChanged);
    unawaited(closeAll(reason: 'manager_disposed'));
  }

  static Future<ViewportWindowHandle> _defaultLauncher(
    DesiredViewportWindow spec,
    Map<String, Object?> arguments,
  ) async {
    final controller = await WindowController.create(
      WindowConfiguration(
        hiddenAtLaunch: true,
        arguments: jsonEncode(arguments),
      ),
    );
    final transport = MultiWindowIpcTransport(
      peerWindowId: controller.windowId,
      senderId: 'main',
    );
    return _MultiWindowViewportHandle(controller, transport);
  }
}
