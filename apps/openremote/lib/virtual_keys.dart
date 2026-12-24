// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'dart:convert';
import 'dart:math' as math;

import 'package:shared_preferences/shared_preferences.dart';

/// What a virtual control does when touched.
enum VKType {
  /// One keyboard key.
  key,

  /// Two to four keys or mouse buttons pressed in order, released in reverse.
  combo,

  /// One mouse button.
  mouse,

  /// Left and right mouse buttons as the two halves of one capsule.
  mousePair,

  /// Vertical scroll strip.
  wheel,

  /// Four-direction stick that holds W/A/S/D or the arrow keys.
  dpad,

  /// Drag to move the remote pointer, tap to click. Pointer mode only.
  cursor,

  /// Brings back the hidden toolbar. Every layout has exactly one.
  handle;

  /// Controls the editor can add from the palette.
  static const addable = [key, combo, mouse, mousePair, wheel, dpad, cursor];

  bool get deletable => this != handle;
  bool get resizable => this != handle;
}

enum VKTrigger {
  /// Pressed while the finger is down.
  hold,

  /// One short press on touch.
  tap,

  /// First touch presses, the next touch releases.
  toggle,
}

enum VKDpad { wasd, arrows }

/// Mouse buttons use these names inside `inputs`, next to keyboard codes.
const vkMouseInputs = ['MouseLeft', 'MouseRight', 'MouseMiddle'];

/// Remote button number for a mouse input name.
int? vkMouseButton(String input) => switch (input) {
  'MouseLeft' => 0,
  'MouseMiddle' => 1,
  'MouseRight' => 2,
  _ => null,
};

/// Where a control sits and how big it is in one orientation.
class VKPlace {
  const VKPlace(this.cx, this.cy, [this.scale = 1]);
  final double cx, cy, scale;

  Map<String, Object?> toJson() => {
    'cx': _round(cx),
    'cy': _round(cy),
    if (scale != 1) 'scale': _round(scale),
  };

  static VKPlace? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final cx = raw['cx'], cy = raw['cy'], scale = raw['scale'];
    if (cx is! num || cy is! num || !_unit(cx) || !_unit(cy)) return null;
    return VKPlace(
      cx.toDouble(),
      cy.toDouble(),
      scale is num && scale.isFinite
          ? scale.toDouble().clamp(VKControl.minScale, VKControl.maxScale)
          : 1,
    );
  }
}

class VKControl {
  const VKControl({
    required this.id,
    required this.type,
    required this.cx,
    required this.cy,
    this.scale = 1,
    this.speed = 1,
    this.inputs = const [],
    this.trigger = VKTrigger.hold,
    this.dpad = VKDpad.wasd,
    this.label,
    this.portrait,
  });

  final String id;
  final VKType type;

  /// Center, as a fraction of the area the controls float over.
  final double cx, cy;
  final double scale;

  /// Scroll speed of a [VKType.wheel], shared by both orientations.
  final double speed;
  final List<String> inputs;
  final VKTrigger trigger;
  final VKDpad dpad;

  /// Text shown instead of the generated key name.
  final String? label;

  /// Place in portrait. [cx], [cy] and [scale] are the landscape place, and
  /// portrait falls back to them until it is arranged on its own. The
  /// binding, trigger and label are shared by both orientations.
  final VKPlace? portrait;

  /// This control as placed in the given orientation.
  VKControl at({required bool portrait}) {
    final place = this.portrait;
    if (!portrait || place == null) return this;
    return copyWith(cx: place.cx, cy: place.cy, scale: place.scale);
  }

  /// Stores [edited], a copy of this control as placed by [at], back into
  /// the place for that orientation.
  VKControl store(VKControl edited, {required bool portrait}) => portrait
      ? edited.copyWith(
          cx: cx,
          cy: cy,
          scale: scale,
          portrait: VKPlace(edited.cx, edited.cy, edited.scale),
        )
      : edited.copyWith(portrait: this.portrait);

  static const minScale = 0.6, maxScale = 2.0;
  static const minSpeed = 0.5, maxSpeed = 3.0;

  /// Size at scale 1, in logical pixels.
  ({double width, double height}) get baseSize => switch (type) {
    VKType.dpad => (width: 132, height: 132),
    VKType.cursor => (width: 46, height: 46),
    VKType.mouse => (width: 46, height: 46),
    VKType.mousePair => (width: 112, height: 52),
    VKType.wheel => (width: 26, height: 106),
    VKType.handle => (width: 40, height: 40),
    VKType.combo => (width: 76, height: 52),
    _ => (width: 56, height: 56),
  };

  double get width => baseSize.width * scale;
  double get height => baseSize.height * scale;

  VKControl copyWith({
    double? cx,
    double? cy,
    double? scale,
    double? speed,
    List<String>? inputs,
    VKTrigger? trigger,
    VKDpad? dpad,
    String? label,
    bool clearLabel = false,
    VKPlace? portrait,
  }) => VKControl(
    id: id,
    type: type,
    cx: cx ?? this.cx,
    cy: cy ?? this.cy,
    scale: scale ?? this.scale,
    speed: speed ?? this.speed,
    inputs: inputs ?? this.inputs,
    trigger: trigger ?? this.trigger,
    dpad: dpad ?? this.dpad,
    label: clearLabel ? null : label ?? this.label,
    portrait: portrait ?? this.portrait,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'type': type.name,
    'cx': _round(cx),
    'cy': _round(cy),
    if (scale != 1) 'scale': _round(scale),
    if (type == VKType.wheel && speed != 1) 'speed': _round(speed),
    if (inputs.isNotEmpty) 'inputs': inputs,
    if (trigger != VKTrigger.hold) 'trigger': trigger.name,
    if (type == VKType.dpad) 'dpad': dpad.name,
    'label': ?label,
    if (portrait case final place?) 'portrait': place.toJson(),
  };

  static VKControl? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'], cx = raw['cx'], cy = raw['cy'];
    final type = _enum(VKType.values, raw['type']);
    if (id is! String || id.isEmpty || id.length > 40 || type == null) {
      return null;
    }
    if (cx is! num || cy is! num || !_unit(cx) || !_unit(cy)) return null;
    final rawInputs = raw['inputs'] ?? const [];
    if (rawInputs is! List || rawInputs.any((input) => input is! String)) {
      return null;
    }
    final inputs = List<String>.unmodifiable(rawInputs.cast<String>());
    if (!vkInputsValid(type, inputs)) return null;
    final scale = raw['scale'], speed = raw['speed'];
    final label = raw['label'];
    return VKControl(
      id: id,
      type: type,
      cx: cx.toDouble(),
      cy: cy.toDouble(),
      scale: scale is num && scale.isFinite
          ? scale.toDouble().clamp(minScale, maxScale)
          : 1,
      speed: speed is num && speed.isFinite
          ? speed.toDouble().clamp(minSpeed, maxSpeed)
          : 1,
      inputs: inputs,
      trigger: _enum(VKTrigger.values, raw['trigger']) ?? VKTrigger.hold,
      dpad: _enum(VKDpad.values, raw['dpad']) ?? VKDpad.wasd,
      label: label is String && label.trim().isNotEmpty && label.length <= 12
          ? label.trim()
          : null,
      portrait: VKPlace.fromJson(raw['portrait']),
    );
  }
}

/// Whether [inputs] fits a control of [type].
bool vkInputsValid(VKType type, List<String> inputs) {
  bool known(String input) =>
      vkKeyLabels.containsKey(input) || vkMouseInputs.contains(input);
  return switch (type) {
    VKType.key => inputs.length == 1 && vkKeyLabels.containsKey(inputs.single),
    VKType.mouse => inputs.length == 1 && vkMouseInputs.contains(inputs.single),
    VKType.combo =>
      inputs.length >= 2 &&
          inputs.length <= 4 &&
          inputs.every(known) &&
          inputs.toSet().length == inputs.length,
    _ => inputs.isEmpty,
  };
}

class VKLayout {
  VKLayout({
    required this.id,
    required this.name,
    required List<VKControl> controls,
    this.builtIn = false,
    this.updatedAt = 0,
  }) : controls = List.unmodifiable(_withHandle(controls));

  final String id, name;
  final bool builtIn;
  final List<VKControl> controls;

  /// Milliseconds since the epoch.
  final int updatedAt;

  static const maxControls = 60;

  VKLayout copyWith({
    String? id,
    String? name,
    List<VKControl>? controls,
    bool? builtIn,
    int? updatedAt,
  }) => VKLayout(
    id: id ?? this.id,
    name: name ?? this.name,
    controls: controls ?? this.controls,
    builtIn: builtIn ?? this.builtIn,
    updatedAt: updatedAt ?? this.updatedAt,
  );

  Map<String, Object?> toJson() => {
    'v': 2,
    'id': id,
    'name': name,
    'updatedAt': updatedAt,
    'controls': [for (final control in controls) control.toJson()],
  };

  static VKLayout? fromJson(Object? raw) {
    if (raw is! Map || raw['v'] != 2) return null;
    final id = raw['id'], name = raw['name'], list = raw['controls'];
    if (id is! String || id.isEmpty || id.length > 40) return null;
    if (name is! String || name.trim().isEmpty || name.length > 40) return null;
    if (list is! List || list.length > maxControls + 1) return null;
    final controls = <VKControl>[];
    final ids = <String>{};
    for (final item in list) {
      final control = VKControl.fromJson(item);
      if (control == null || !ids.add(control.id)) return null;
      controls.add(control);
    }
    final updatedAt = raw['updatedAt'];
    return VKLayout(
      id: id,
      name: name.trim(),
      controls: controls,
      updatedAt: updatedAt is int ? updatedAt : 0,
    );
  }

  /// The layout with every control placed for the given orientation.
  VKLayout resolved({required bool portrait}) => portrait
      ? copyWith(controls: [for (final c in controls) c.at(portrait: true)])
      : this;

  /// A fresh id for a control added to this layout.
  String nextControlId() {
    var n = controls.length;
    while (controls.any((control) => control.id == 'c$n')) {
      n++;
    }
    return 'c$n';
  }

  static List<VKControl> _withHandle(List<VKControl> controls) {
    final handles = controls.where((c) => c.type == VKType.handle).toList();
    if (handles.length == 1) return controls;
    return [
      ...controls.where((c) => c.type != VKType.handle),
      handles.firstOrNull ??
          const VKControl(id: 'handle', type: VKType.handle, cx: .98, cy: 0.5),
    ];
  }
}

/// Names of the built-in layouts, supplied by the localized strings.
typedef VKBuiltInNames = ({
  String standard,
  String wasd,
  String arrows,
  String empty,
});

const vkStandardId = 'builtin-standard';

List<VKLayout> vkBuiltInLayouts(VKBuiltInNames names) {
  // Each control has a landscape place and a portrait place; in portrait the
  // controls gather in the free space under the picture.
  VKControl key(
    String code,
    (double, double) land,
    (double, double) port, [
    double scale = 1,
  ]) => VKControl(
    id: code,
    type: VKType.key,
    cx: land.$1,
    cy: land.$2,
    scale: scale,
    inputs: [code],
    portrait: VKPlace(port.$1, port.$2, scale),
  );
  VKControl mouse(
    String id,
    String input,
    (double, double) land,
    (double, double) port,
  ) => VKControl(
    id: id,
    type: VKType.mouse,
    cx: land.$1,
    cy: land.$2,
    inputs: [input],
    portrait: VKPlace(port.$1, port.$2),
  );
  return [
    VKLayout(
      id: vkStandardId,
      name: names.standard,
      builtIn: true,
      controls: [
        const VKControl(
          id: 'cursor',
          type: VKType.cursor,
          cx: .85,
          cy: .56,
          portrait: VKPlace(.66, .86),
        ),
        const VKControl(
          id: 'wheel',
          type: VKType.wheel,
          cx: .91,
          cy: .56,
          portrait: VKPlace(.86, .86),
        ),
        mouse('left', 'MouseLeft', (.46, .84), (.16, .86)),
        mouse('right', 'MouseRight', (.54, .84), (.36, .86)),
      ],
    ),
    VKLayout(
      id: 'builtin-wasd',
      name: names.wasd,
      builtIn: true,
      controls: [
        const VKControl(
          id: 'stick',
          type: VKType.dpad,
          cx: .14,
          cy: .66,
          portrait: VKPlace(.21, .82),
        ),
        key('Space', (.86, .80), (.83, .86), 1.15),
        key('ShiftLeft', (.72, .86), (.49, .92)),
        key('KeyE', (.90, .58), (.85, .73)),
        key('KeyR', (.76, .66), (.66, .85)),
        key('KeyQ', (.88, .38), (.85, .63)),
        mouse('left', 'MouseLeft', (.40, .86), (.45, .75)),
        mouse('right', 'MouseRight', (.48, .86), (.60, .75)),
      ],
    ),
    VKLayout(
      id: 'builtin-arrows',
      name: names.arrows,
      builtIn: true,
      controls: [
        const VKControl(
          id: 'stick',
          type: VKType.dpad,
          dpad: VKDpad.arrows,
          cx: .14,
          cy: .66,
          portrait: VKPlace(.21, .82),
        ),
        key('Enter', (.88, .78), (.84, .86), 1.2),
        key('Space', (.76, .86), (.60, .92)),
        key('Escape', (.88, .56), (.86, .70)),
      ],
    ),
    VKLayout(
      id: 'builtin-empty',
      name: names.empty,
      builtIn: true,
      controls: const [],
    ),
  ];
}

/// The user's own layouts, shared by every remote device.
class VKLibrary {
  VKLibrary([List<VKLayout> layouts = const []]) : _layouts = [...layouts];

  static const storageKey = 'virtualKeys.layouts';
  static const opacityKey = 'virtualKeys.opacity';
  static const maxLayouts = 50;

  final List<VKLayout> _layouts;
  List<VKLayout> get layouts => List.unmodifiable(_layouts);

  static VKLibrary decode(String? raw) {
    if (raw == null) return VKLibrary();
    try {
      final list = jsonDecode(raw);
      if (list is! List) return VKLibrary();
      return VKLibrary(
        list.take(maxLayouts).map(VKLayout.fromJson).nonNulls.toList(),
      );
    } on FormatException {
      return VKLibrary();
    }
  }

  String encode() => jsonEncode([for (final l in _layouts) l.toJson()]);

  VKLayout? byId(String id) => _layouts.where((l) => l.id == id).firstOrNull;

  /// Inserts or replaces [layout], newest first.
  void put(VKLayout layout) {
    _layouts.removeWhere((l) => l.id == layout.id);
    _layouts.insert(0, layout);
    if (_layouts.length > maxLayouts) _layouts.removeLast();
  }

  void remove(String id) => _layouts.removeWhere((l) => l.id == id);

  static Future<VKLibrary> load() async {
    try {
      final store = await SharedPreferences.getInstance();
      return decode(store.getString(storageKey));
    } catch (_) {
      return VKLibrary();
    }
  }

  Future<void> save() async {
    try {
      final store = await SharedPreferences.getInstance();
      await store.setString(storageKey, encode());
    } catch (_) {
      // Losing the library write must not break the session.
    }
  }
}

/// A unique id for a new layout.
String vkNewLayoutId() =>
    'u${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}'
    '${math.Random().nextInt(1 << 20).toRadixString(36)}';

/// Shares a layout as text that [vkDecodeShared] reads back.
String vkEncodeShared(VKLayout layout) =>
    jsonEncode({'openremoteVirtualKeys': layout.toJson()});

VKLayout? vkDecodeShared(String text) {
  if (text.length > 60000) return null;
  try {
    final raw = jsonDecode(text);
    if (raw is! Map) return null;
    return VKLayout.fromJson(raw['openremoteVirtualKeys']);
  } on FormatException {
    return null;
  }
}

double _round(double value) => (value * 10000).roundToDouble() / 10000;
bool _unit(num value) => value.isFinite && value >= 0 && value <= 1;
T? _enum<T extends Enum>(List<T> values, Object? name) =>
    values.where((value) => value.name == name).firstOrNull;

/// Keyboard rows shown by the binding picker, as W3C key codes.
const vkMainRows = <List<String>>[
  [
    'Escape',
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
  ],
  [
    'Backquote',
    'Digit1',
    'Digit2',
    'Digit3',
    'Digit4',
    'Digit5',
    'Digit6',
    'Digit7',
    'Digit8',
    'Digit9',
    'Digit0',
    'Minus',
    'Equal',
    'Backspace',
  ],
  [
    'Tab',
    'KeyQ',
    'KeyW',
    'KeyE',
    'KeyR',
    'KeyT',
    'KeyY',
    'KeyU',
    'KeyI',
    'KeyO',
    'KeyP',
    'BracketLeft',
    'BracketRight',
    'Backslash',
  ],
  [
    'CapsLock',
    'KeyA',
    'KeyS',
    'KeyD',
    'KeyF',
    'KeyG',
    'KeyH',
    'KeyJ',
    'KeyK',
    'KeyL',
    'Semicolon',
    'Quote',
    'Enter',
  ],
  [
    'ShiftLeft',
    'KeyZ',
    'KeyX',
    'KeyC',
    'KeyV',
    'KeyB',
    'KeyN',
    'KeyM',
    'Comma',
    'Period',
    'Slash',
    'ShiftRight',
  ],
  [
    'ControlLeft',
    'MetaLeft',
    'AltLeft',
    'Space',
    'AltRight',
    'MetaRight',
    'ControlRight',
  ],
];

const vkNavigationRows = <List<String>>[
  ['PrintScreen', 'ScrollLock', 'Pause', 'Insert', 'Home', 'PageUp'],
  ['ContextMenu', 'Delete', 'End', 'PageDown'],
  ['ArrowUp'],
  ['ArrowLeft', 'ArrowDown', 'ArrowRight'],
];

const vkNumpadRows = <List<String>>[
  ['NumLock', 'NumpadDivide', 'NumpadMultiply', 'NumpadSubtract'],
  ['Numpad7', 'Numpad8', 'Numpad9', 'NumpadAdd'],
  ['Numpad4', 'Numpad5', 'Numpad6'],
  ['Numpad1', 'Numpad2', 'Numpad3', 'NumpadEnter'],
  ['Numpad0', 'NumpadDecimal'],
];

/// Keys a Mac host has no equivalent for.
const vkWindowsOnlyKeys = {
  'ContextMenu',
  'PrintScreen',
  'ScrollLock',
  'Pause',
  'Insert',
};

/// Short labels for every key the picker offers.
final vkKeyLabels = <String, String>{
  for (final rows in [vkMainRows, vkNavigationRows, vkNumpadRows])
    for (final row in rows)
      for (final code in row) code: _defaultLabel(code),
};

String _defaultLabel(String code) {
  const named = {
    'Escape': 'Esc',
    'Backquote': '`',
    'Minus': '-',
    'Equal': '=',
    'Backspace': 'Bksp',
    'BracketLeft': '[',
    'BracketRight': ']',
    'Backslash': r'\',
    'CapsLock': 'Caps',
    'Semicolon': ';',
    'Quote': "'",
    'Comma': ',',
    'Period': '.',
    'Slash': '/',
    'ShiftLeft': 'Shift',
    'ShiftRight': 'R Shift',
    'ControlLeft': 'Ctrl',
    'ControlRight': 'R Ctrl',
    'AltLeft': 'Alt',
    'AltRight': 'R Alt',
    'MetaLeft': 'Win',
    'MetaRight': 'R Win',
    'ContextMenu': 'Menu',
    'PrintScreen': 'PrtSc',
    'ScrollLock': 'ScrLk',
    'PageUp': 'PgUp',
    'PageDown': 'PgDn',
    'ArrowLeft': '←',
    'ArrowUp': '↑',
    'ArrowDown': '↓',
    'ArrowRight': '→',
    'NumpadDivide': 'Num /',
    'NumpadMultiply': 'Num *',
    'NumpadSubtract': 'Num -',
    'NumpadAdd': 'Num +',
    'NumpadEnter': 'Num Enter',
    'NumpadDecimal': 'Num .',
    'NumLock': 'NumLk',
    'Insert': 'Ins',
    'Delete': 'Del',
  };
  if (named[code] case final String label) return label;
  if (code.startsWith('Key') || code.startsWith('Digit')) {
    return code.substring(code.length - 1);
  }
  if (code.startsWith('Numpad')) return 'Num ${code.substring(6)}';
  return code;
}

/// Label for a key or mouse input, using Mac symbols for a Mac host.
String vkInputLabel(
  String input, {
  required bool mac,
  String? left,
  String? right,
  String? middle,
}) {
  switch (input) {
    case 'MouseLeft':
      return left ?? 'LMB';
    case 'MouseRight':
      return right ?? 'RMB';
    case 'MouseMiddle':
      return middle ?? 'MMB';
  }
  if (mac) {
    switch (input) {
      case 'MetaLeft':
        return '⌘';
      case 'MetaRight':
        return 'R ⌘';
      case 'AltLeft':
        return '⌥';
      case 'AltRight':
        return 'R ⌥';
      case 'NumLock':
        return 'Clear';
    }
  }
  return vkKeyLabels[input] ?? input;
}
