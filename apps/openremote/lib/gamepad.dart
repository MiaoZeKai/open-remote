// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The controls of the standard (Xbox layout) pad sent to the remote computer.
enum GamepadControl {
  a(0x1000),
  b(0x2000),
  x(0x4000),
  y(0x8000),
  lb(0x0100),
  rb(0x0200),
  lt(0),
  rt(0),
  back(0x0020),
  start(0x0010),
  guide(0x0400),
  ls(0x0040),
  rs(0x0080),
  up(0x0001),
  down(0x0002),
  left(0x0004),
  right(0x0008),
  lx(0),
  ly(0),
  rx(0),
  ry(0);

  const GamepadControl(this.bit);

  /// XInput button bit, or 0 for triggers and stick axes.
  final int bit;

  bool get isTrigger => this == lt || this == rt;
  bool get isStick => this == lx || this == ly || this == rx || this == ry;
}

/// One physical input. Both platforms report Android key codes and axis
/// numbers, with stick axes pointing right and down.
@immutable
class GamepadSource {
  const GamepadSource.key(this.index) : isKey = true, sign = 1, fromRest = false;

  /// [sign] is the direction that counts as positive. [fromRest] is a trigger
  /// that rests at -1 instead of 0.
  const GamepadSource.axis(this.index, {this.sign = 1, this.fromRest = false})
    : isKey = false;

  final bool isKey;
  final int index;
  final int sign;
  final bool fromRest;

  static GamepadSource? parse(Object? text) {
    if (text is! String) return null;
    final match = RegExp(r'^(?:k(\d{1,4})|a(\d{1,3})([+\-r]))$').firstMatch(text);
    if (match == null) return null;
    if (match[1] case final key?) return GamepadSource.key(int.parse(key));
    return GamepadSource.axis(
      int.parse(match[2]!),
      sign: match[3] == '-' ? -1 : 1,
      fromRest: match[3] == 'r',
    );
  }

  double read(RawGamepad raw) {
    if (isKey) return raw.keys.contains(index) ? 1 : 0;
    final value = raw.axes[index];
    if (value == null) return 0;
    return fromRest ? (value + 1) / 2 : value * sign;
  }

  @override
  String toString() =>
      isKey ? 'k$index' : 'a$index${fromRest ? 'r' : (sign < 0 ? '-' : '+')}';

  @override
  bool operator ==(Object other) =>
      other is GamepadSource && other.toString() == toString();

  @override
  int get hashCode => toString().hashCode;
}

/// Everything held on the physical pad right now.
@immutable
class RawGamepad {
  const RawGamepad({this.keys = const {}, this.axes = const {}});
  final Set<int> keys;
  final Map<int, double> axes;

  static RawGamepad fromNative(Map<Object?, Object?> raw) => RawGamepad(
    keys: {
      if (raw['keys'] case final List<Object?> keys)
        for (final key in keys)
          if (key is int) key,
    },
    axes: {
      if (raw['axes'] case final Map<Object?, Object?> axes)
        for (final MapEntry(:key, :value) in axes.entries)
          if (key is int && value is num && value.isFinite)
            key: value.toDouble().clamp(-1.0, 1.0),
    },
  );
}

/// A connected controller. Many pads show up as a different device in each
/// of their modes, so [settingsKey] separates the modes too.
@immutable
class GamepadDevice {
  const GamepadDevice({
    required this.id,
    required this.name,
    required this.settingsKey,
    this.type = 'generic',
    this.axes = const {},
  });

  final String id;
  final String name;
  final String settingsKey;

  /// `xbox`, `playstation` or `generic`, as named in the protocol.
  final String type;
  final Set<int> axes;

  static GamepadDevice? fromNative(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id']?.toString() ?? '';
    if (id.isEmpty) return null;
    final name = (raw['name'] as String?)?.trim() ?? '';
    final vendor = (raw['vendor'] as num?)?.toInt() ?? 0;
    final product = (raw['product'] as num?)?.toInt() ?? 0;
    final type = raw['type'] as String?;
    return GamepadDevice(
      id: id,
      name: name.isEmpty ? 'Gamepad' : name,
      settingsKey: '$vendor:$product:$name',
      type: switch (type) {
        'xbox' || 'playstation' => type!,
        _ => switch (vendor) {
          0x045e => 'xbox',
          0x054c => 'playstation',
          _ => 'generic',
        },
      },
      axes: {
        if (raw['axes'] case final List<Object?> axes)
          for (final axis in axes)
            if (axis is int) axis,
      },
    );
  }
}

/// The standard pad in XInput units (sticks up and right are positive).
@immutable
class GamepadState {
  const GamepadState({
    this.buttons = 0,
    this.lt = 0,
    this.rt = 0,
    this.lx = 0,
    this.ly = 0,
    this.rx = 0,
    this.ry = 0,
  });

  final int buttons, lt, rt, lx, ly, rx, ry;

  static const neutral = GamepadState();

  Map<String, Object> toJson() => {
    'buttons': buttons,
    'lt': lt,
    'rt': rt,
    'lx': lx,
    'ly': ly,
    'rx': rx,
    'ry': ry,
  };

  bool holds(GamepadControl control) => buttons & control.bit != 0;

  @override
  bool operator ==(Object other) =>
      other is GamepadState &&
      other.buttons == buttons &&
      other.lt == lt &&
      other.rt == rt &&
      other.lx == lx &&
      other.ly == ly &&
      other.rx == rx &&
      other.ry == ry;

  @override
  int get hashCode => Object.hash(buttons, lt, rt, lx, ly, rx, ry);
}

abstract final class _Axis {
  static const x = 0, y = 1, z = 11, rx = 12, ry = 13, rz = 14;
  static const hatX = 15, hatY = 16, lTrigger = 17, rTrigger = 18;
  static const gas = 22, brake = 23;
}

const _defaultKeys = {
  GamepadControl.a: 96,
  GamepadControl.b: 97,
  GamepadControl.x: 99,
  GamepadControl.y: 100,
  GamepadControl.lb: 102,
  GamepadControl.rb: 103,
  GamepadControl.ls: 106,
  GamepadControl.rs: 107,
  GamepadControl.start: 108,
  GamepadControl.back: 109,
  GamepadControl.guide: 110,
  GamepadControl.up: 19,
  GamepadControl.down: 20,
  GamepadControl.left: 21,
  GamepadControl.right: 22,
};

/// Where each control comes from on a pad with [axes]. Pads without a known
/// layout put the triggers on either Z/RZ or RX/RY; [rest], the first report
/// after connecting, tells them apart because a trigger rests at -1.
Map<GamepadControl, List<GamepadSource>> defaultGamepadSources(
  Set<int> axes, [
  RawGamepad rest = const RawGamepad(),
]) {
  bool has(int a, int b) => axes.contains(a) && axes.contains(b);
  bool resting(int a, int b) =>
      (rest.axes[a] ?? 0) <= -0.95 && (rest.axes[b] ?? 0) <= -0.95;
  final zPair = has(_Axis.z, _Axis.rz), rPair = has(_Axis.rx, _Axis.ry);
  (int, int)? stick = zPair
      ? (_Axis.z, _Axis.rz)
      : (rPair ? (_Axis.rx, _Axis.ry) : null);
  GamepadSource? left, right;
  if (axes.contains(_Axis.lTrigger) || axes.contains(_Axis.rTrigger)) {
    left = const GamepadSource.axis(_Axis.lTrigger);
    right = const GamepadSource.axis(_Axis.rTrigger);
  } else if (axes.contains(_Axis.brake) || axes.contains(_Axis.gas)) {
    left = const GamepadSource.axis(_Axis.brake);
    right = const GamepadSource.axis(_Axis.gas);
  } else if (zPair && rPair) {
    if (resting(_Axis.z, _Axis.rz)) {
      stick = (_Axis.rx, _Axis.ry);
      left = const GamepadSource.axis(_Axis.z, fromRest: true);
      right = const GamepadSource.axis(_Axis.rz, fromRest: true);
    } else if (resting(_Axis.rx, _Axis.ry)) {
      left = const GamepadSource.axis(_Axis.rx, fromRest: true);
      right = const GamepadSource.axis(_Axis.ry, fromRest: true);
    }
  }
  return {
    for (final MapEntry(:key, :value) in _defaultKeys.entries)
      key: [
        GamepadSource.key(value),
        ...switch (key) {
          GamepadControl.up => [const GamepadSource.axis(_Axis.hatY, sign: -1)],
          GamepadControl.down => [const GamepadSource.axis(_Axis.hatY)],
          GamepadControl.left => [const GamepadSource.axis(_Axis.hatX, sign: -1)],
          GamepadControl.right => [const GamepadSource.axis(_Axis.hatX)],
          _ => const <GamepadSource>[],
        },
      ],
    // Without an analog trigger the shoulder switch counts as a full pull.
    GamepadControl.lt: [left ?? const GamepadSource.key(104)],
    GamepadControl.rt: [right ?? const GamepadSource.key(105)],
    GamepadControl.lx: [const GamepadSource.axis(_Axis.x)],
    GamepadControl.ly: [const GamepadSource.axis(_Axis.y, sign: -1)],
    if (stick != null) GamepadControl.rx: [GamepadSource.axis(stick.$1)],
    if (stick != null)
      GamepadControl.ry: [GamepadSource.axis(stick.$2, sign: -1)],
  };
}

/// Choices for one pad in one mode.
class GamepadProfile {
  static const defaultDeadZone = 0.05, maxDeadZone = 0.3;

  double deadZone = defaultDeadZone;
  bool swapFaceButtons = false;
  bool rumble = true;
  final Map<GamepadControl, GamepadSource> custom = {};

  Map<String, Object> toJson() => {
    'deadZone': deadZone,
    'swapFaceButtons': swapFaceButtons,
    'rumble': rumble,
    'custom': {
      for (final MapEntry(:key, :value) in custom.entries)
        key.name: value.toString(),
    },
  };

  static GamepadProfile fromJson(Object? raw) {
    final profile = GamepadProfile();
    if (raw is! Map) return profile;
    if (raw['deadZone'] case final num v when v.isFinite) {
      profile.deadZone = v.toDouble().clamp(0.0, maxDeadZone);
    }
    profile.swapFaceButtons = raw['swapFaceButtons'] == true;
    profile.rumble = raw['rumble'] != false;
    if (raw['custom'] case final Map<Object?, Object?> custom) {
      for (final control in GamepadControl.values) {
        if (GamepadSource.parse(custom[control.name]) case final source?) {
          profile.custom[control] = source;
        }
      }
    }
    return profile;
  }
}

/// Applies the layout, the user's changes and the dead zone.
GamepadState mapGamepad(
  RawGamepad raw,
  Map<GamepadControl, List<GamepadSource>> defaults,
  GamepadProfile profile,
) {
  double value(GamepadControl control) {
    final sources = switch (profile.custom[control]) {
      final source? => [source],
      null => defaults[control] ?? const <GamepadSource>[],
    };
    var best = 0.0;
    for (final source in sources) {
      final v = source.read(raw);
      if (v.abs() > best.abs()) best = v;
    }
    return best;
  }

  var buttons = 0;
  for (final control in GamepadControl.values) {
    if (control.bit != 0 && value(control) > 0.5) {
      final target = !profile.swapFaceButtons
          ? control
          : switch (control) {
              GamepadControl.a => GamepadControl.b,
              GamepadControl.b => GamepadControl.a,
              GamepadControl.x => GamepadControl.y,
              GamepadControl.y => GamepadControl.x,
              _ => control,
            };
      buttons |= target.bit;
    }
  }
  int trigger(GamepadControl control) =>
      (value(control).clamp(0.0, 1.0) * 255).round();
  // Radial, and rescaled so movement still starts from zero at the edge.
  (int, int) stick(GamepadControl h, GamepadControl v) {
    final x = value(h), y = value(v);
    final length = math.sqrt(x * x + y * y);
    if (length <= profile.deadZone || length == 0) return (0, 0);
    final scale =
        ((length - profile.deadZone) / (1 - profile.deadZone)) / length;
    int units(double n) => (n * scale * 32767).round().clamp(-32768, 32767);
    return (units(x), units(y));
  }

  final (lx, ly) = stick(GamepadControl.lx, GamepadControl.ly);
  final (rx, ry) = stick(GamepadControl.rx, GamepadControl.ry);
  return GamepadState(
    buttons: buttons,
    lt: trigger(GamepadControl.lt),
    rt: trigger(GamepadControl.rt),
    lx: lx,
    ly: ly,
    rx: rx,
    ry: ry,
  );
}

/// The input the user just moved, compared with [before]; null while nothing
/// clear happened. Used to change a control.
GamepadSource? detectGamepadSource(
  GamepadControl control,
  RawGamepad before,
  RawGamepad now,
) {
  GamepadSource? axis;
  var furthest = 0.6;
  for (final MapEntry(:key, :value) in now.axes.entries) {
    final rest = before.axes[key] ?? 0;
    final moved = value - rest;
    // A trigger that rests at -1 travels twice as far.
    final fromRest = rest <= -0.9;
    final distance = moved.abs() / (fromRest ? 2 : 1);
    if (distance > furthest) {
      furthest = distance;
      axis = GamepadSource.axis(
        key,
        sign: moved < 0 ? -1 : 1,
        fromRest: fromRest && !control.isStick,
      );
    }
  }
  if (axis != null || control.isStick) return axis;
  final pressed = now.keys.difference(before.keys);
  if (pressed.isEmpty) return null;
  final key = pressed.first;
  // An analog trigger also clicks a switch early in its travel.
  if (control.isTrigger &&
      (key == 104 || key == 105) &&
      now.axes.keys.any(
        (a) =>
            a == _Axis.lTrigger ||
            a == _Axis.rTrigger ||
            a == _Axis.gas ||
            a == _Axis.brake,
      )) {
    return null;
  }
  return GamepadSource.key(key);
}

enum GamepadLink {
  /// The remote computer cannot take a controller (not Windows, or too old).
  unsupported,
  idle,
  connecting,
  driverMissing,
  installing,
  ready,
  failed,
}

/// Reads the phone's controllers and drives the virtual one on the remote
/// computer. The native side runs only between [start] and [dispose].
class GamepadController extends ChangeNotifier {
  GamepadController({required this.send});

  static const channel = MethodChannel('openremote/gamepad');
  static const prefsKey = 'mobile.gamepad.settings';
  static const _connectTimeout = Duration(seconds: 12);
  static const _installTimeout = Duration(minutes: 5);

  final void Function(Map<String, Object?> command) send;

  /// Changes with every report; listen to this instead of the controller for
  /// anything drawn live.
  final live = ValueNotifier<GamepadState>(GamepadState.neutral);

  bool enabled = true;
  final Map<String, GamepadProfile> _profiles = {};
  List<GamepadDevice> pads = const [];
  GamepadDevice? active;
  GamepadLink link = GamepadLink.unsupported;
  String? error;

  /// The control waiting for an input, on the page that changes buttons.
  GamepadControl? capturing;

  RawGamepad _raw = const RawGamepad();
  RawGamepad _captureBase = const RawGamepad();
  bool _used = false;
  bool _restKnown = false;
  Map<GamepadControl, List<GamepadSource>> _defaults = const {};
  static int _epochs = 0;
  int _epoch = 0;
  bool _allowed = false;
  bool _suspended = false;
  bool _started = false;
  bool _disposed = false;
  GamepadState _sent = GamepadState.neutral;
  Timer? _timeout;

  GamepadProfile get profile =>
      _profiles[active?.settingsKey] ?? GamepadProfile();

  /// The pad is in a mode without a right stick or analog triggers, which
  /// games need. Pads with several modes have both in their Xbox mode.
  bool get limited =>
      active != null &&
      (sourceOf(GamepadControl.rx) == null ||
          (sourceOf(GamepadControl.lt)?.isKey ?? true));

  /// What a control reads now, for the page that changes it.
  GamepadSource? sourceOf(GamepadControl control) =>
      profile.custom[control] ?? _defaults[control]?.first;

  Future<void> start() async {
    if (_started) return;
    _started = true;
    channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'pads':
          applyPads(call.arguments);
        case 'input':
          if (call.arguments is Map) applyInput(call.arguments as Map);
      }
    });
    await load();
    try {
      final pads = await channel.invokeListMethod<Object?>('start');
      if (!_disposed) applyPads(pads);
    } on MissingPluginException {
      // Widget tests and previews have no controllers.
    } on PlatformException {
      // Leave the list empty.
    }
  }

  Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final text = prefs.getString(prefsKey);
      if (text == null || _disposed) return;
      final raw = jsonDecode(text);
      if (raw is! Map) return;
      enabled = raw['enabled'] != false;
      if (raw['pads'] case final Map<Object?, Object?> saved) {
        for (final MapEntry(:key, :value) in saved.entries) {
          if (key is String) _profiles[key] = GamepadProfile.fromJson(value);
        }
      }
      _refresh();
      notifyListeners();
    } catch (_) {
      // Missing storage or a corrupt value: keep the defaults.
    }
  }

  void update(void Function(GamepadProfile profile) change) {
    final key = active?.settingsKey;
    if (key == null) return;
    change(_profiles.putIfAbsent(key, GamepadProfile.new));
    _save();
  }

  void setEnabled(bool value) {
    enabled = value;
    _save();
  }

  void _save() {
    final text = jsonEncode({
      'enabled': enabled,
      'pads': {
        for (final MapEntry(:key, :value) in _profiles.entries)
          key: value.toJson(),
      },
    });
    unawaited(
      SharedPreferences.getInstance().then(
        (prefs) => prefs.setString(prefsKey, text),
        onError: (Object _) => false,
      ),
    );
    _refresh();
    notifyListeners();
  }

  void applyPads(Object? raw) {
    if (_disposed) return;
    pads = List.unmodifiable([
      if (raw is List)
        for (final item in raw) ?GamepadDevice.fromNative(item),
    ]);
    final current = pads.where((p) => p.id == active?.id).firstOrNull;
    if (current == null || current.settingsKey != active?.settingsKey) {
      // Unplugged or switched to another mode: let go before anything else.
      _activate(current ?? pads.firstOrNull);
    } else {
      active = current;
    }
    _refresh();
    notifyListeners();
  }

  void _activate(GamepadDevice? pad) {
    _unplug();
    active = pad;
    capturing = null;
    _raw = const RawGamepad();
    _used = _restKnown = false;
    _defaults = pad == null ? const {} : defaultGamepadSources(pad.axes);
  }

  void applyInput(Map<Object?, Object?> raw) {
    final id = raw['id']?.toString();
    if (_disposed || active == null) return;
    if (id != active!.id) {
      // With several pads, the first one used wins until it is unplugged.
      final other = pads.where((p) => p.id == id).firstOrNull;
      if (other == null || _used) return;
      _activate(other);
      notifyListeners();
    }
    _raw = RawGamepad.fromNative(raw);
    _used = true;
    if (!_restKnown && _raw.axes.isNotEmpty) {
      _restKnown = true;
      _defaults = defaultGamepadSources(active!.axes, _raw);
      notifyListeners();
    }
    if (capturing case final control?) {
      final source = detectGamepadSource(control, _captureBase, _raw);
      if (source != null) {
        capturing = null;
        update((p) => p.custom[control] = source);
      }
    }
    _refresh();
  }

  void capture(GamepadControl? control) {
    capturing = control;
    _captureBase = _raw;
    notifyListeners();
  }

  void resetControls() => update((p) => p.custom.clear());

  /// [allowed]: this session may control and is in the foreground.
  /// [suspended]: the pad is being tested or set up on the phone.
  void setSession({required bool allowed, required bool suspended}) {
    if (_allowed == allowed && _suspended == suspended) return;
    _allowed = allowed;
    _suspended = suspended;
    if (!suspended) capturing = null;
    _refresh();
  }

  /// A new or closed connection: the remote side starts from nothing.
  void resetLink() {
    _timeout?.cancel();
    _epoch = 0;
    _sent = GamepadState.neutral;
    _setLink(GamepadLink.unsupported);
  }

  void retry({bool install = false}) {
    if (link == GamepadLink.unsupported) return;
    _unplug();
    _connect(install: install);
  }

  /// Returns true for the first notice that the driver is missing.
  bool onRemoteEvent(Map<Object?, Object?> event) {
    switch (event['kind']) {
      case 'gamepad-available':
        _setLink(GamepadLink.idle);
        _refresh();
      case 'gamepad-unavailable':
        resetLink();
      case 'gamepad-setup' when _isCurrent(event):
        _expire(_installTimeout);
        _setLink(GamepadLink.installing);
      case 'gamepad-ready' when _isCurrent(event):
        _timeout?.cancel();
        _setLink(GamepadLink.ready);
      case 'gamepad-error' when _isCurrent(event):
        _timeout?.cancel();
        _epoch = 0;
        error = event['error'] as String?;
        final missing = error == 'gamepad-driver-missing';
        _setLink(missing ? GamepadLink.driverMissing : GamepadLink.failed);
        return missing;
      case 'gamepad-rumble' when _isCurrent(event):
        _rumble(
          (event['low'] as num?)?.toInt() ?? 0,
          (event['high'] as num?)?.toInt() ?? 0,
        );
    }
    return false;
  }

  bool _isCurrent(Map<Object?, Object?> event) =>
      _epoch != 0 && (event['epoch'] as num?)?.toInt() == _epoch;

  void _setLink(GamepadLink next) {
    if (next != GamepadLink.failed && next != GamepadLink.driverMissing) {
      error = null;
    }
    if (link == next) return;
    link = next;
    if (!_disposed) notifyListeners();
  }

  void _expire(Duration after) {
    _timeout?.cancel();
    _timeout = Timer(after, () {
      _unplug();
      error = 'gamepad-timeout';
      _setLink(GamepadLink.failed);
    });
  }

  void _connect({bool install = false}) {
    final pad = active;
    if (pad == null || !enabled || !_allowed) return;
    _epoch = ++_epochs;
    _sent = GamepadState.neutral;
    _expire(install ? _installTimeout : _connectTimeout);
    _setLink(GamepadLink.connecting);
    send({
      'kind': 'gamepad-connect',
      'epoch': _epoch,
      'padType': pad.type,
      if (install) 'installDriver': true,
    });
    _refresh();
  }

  void _unplug() {
    _timeout?.cancel();
    if (_epoch != 0) {
      send({'kind': 'gamepad-disconnect', 'epoch': _epoch});
      _rumble(0, 0);
    }
    _epoch = 0;
    _sent = GamepadState.neutral;
    if (link != GamepadLink.unsupported) _setLink(GamepadLink.idle);
  }

  void _refresh() {
    if (_disposed) return;
    final state = active == null
        ? GamepadState.neutral
        : mapGamepad(_raw, _defaults, profile);
    live.value = state;
    if (active == null || !enabled) {
      if (_epoch != 0 || link == GamepadLink.failed || link == GamepadLink.driverMissing) {
        _unplug();
      }
      return;
    }
    if (link == GamepadLink.idle && _allowed) return _connect();
    if (_epoch == 0) return;
    // Hidden, view only or being set up: the remote pad stays plugged in with
    // nothing held.
    final next = _allowed && !_suspended ? state : GamepadState.neutral;
    if (next == _sent) return;
    _sent = next;
    send({'kind': 'gamepad-state', 'epoch': _epoch, 'gamepad': next.toJson()});
  }

  void _rumble(int low, int high) {
    if (!_started || active == null) return;
    final on = _allowed && profile.rumble;
    // The remote side repeats a running motor twice a second, so a lost stop
    // ends by itself.
    unawaited(
      channel
          .invokeMethod<void>('rumble', {
            'id': active!.id,
            'low': on ? low.clamp(0, 255) : 0,
            'high': on ? high.clamp(0, 255) : 0,
            'milliseconds': 1000,
          })
          .catchError((Object _) {}),
    );
  }

  @override
  void dispose() {
    _disposed = true;
    _unplug();
    _timeout?.cancel();
    if (_started) {
      channel.setMethodCallHandler(null);
      unawaited(channel.invokeMethod<void>('stop').catchError((Object _) {}));
    }
    live.dispose();
    super.dispose();
  }
}
