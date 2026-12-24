// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'package:flutter/services.dart';

/// `KeyboardEvent.code` name (what the host maps to its key codes) for a
/// physical key, or null for keys the hosts do not handle.
String? remoteKeyCode(PhysicalKeyboardKey key) {
  final usage = key.usbHidUsage;
  // Letters: HID 0x04…0x1d = A…Z.
  if (usage >= 0x00070004 && usage <= 0x0007001d) {
    return 'Key${String.fromCharCode(0x41 + usage - 0x00070004)}';
  }
  // Digits: HID 0x1e…0x26 = 1…9, 0x27 = 0.
  if (usage >= 0x0007001e && usage <= 0x00070027) {
    return 'Digit${(usage - 0x0007001e + 1) % 10}';
  }
  // F1…F12: HID 0x3a…0x45.
  if (usage >= 0x0007003a && usage <= 0x00070045) return 'F${usage - 0x0007003a + 1}';
  // Keypad: HID 0x54…0x63 = / * - + Enter 1…9 0 .
  if (usage >= 0x00070054 && usage <= 0x00070063) return _numpad[usage - 0x00070054];
  return _named[key];
}

final _named = <PhysicalKeyboardKey, String>{
  PhysicalKeyboardKey.enter: 'Enter',
  PhysicalKeyboardKey.escape: 'Escape',
  PhysicalKeyboardKey.backspace: 'Backspace',
  PhysicalKeyboardKey.tab: 'Tab',
  PhysicalKeyboardKey.space: 'Space',
  PhysicalKeyboardKey.minus: 'Minus',
  PhysicalKeyboardKey.equal: 'Equal',
  PhysicalKeyboardKey.bracketLeft: 'BracketLeft',
  PhysicalKeyboardKey.bracketRight: 'BracketRight',
  PhysicalKeyboardKey.backslash: 'Backslash',
  PhysicalKeyboardKey.semicolon: 'Semicolon',
  PhysicalKeyboardKey.quote: 'Quote',
  PhysicalKeyboardKey.backquote: 'Backquote',
  PhysicalKeyboardKey.comma: 'Comma',
  PhysicalKeyboardKey.period: 'Period',
  PhysicalKeyboardKey.slash: 'Slash',
  PhysicalKeyboardKey.capsLock: 'CapsLock',
  PhysicalKeyboardKey.home: 'Home',
  PhysicalKeyboardKey.pageUp: 'PageUp',
  PhysicalKeyboardKey.delete: 'Delete',
  PhysicalKeyboardKey.end: 'End',
  PhysicalKeyboardKey.pageDown: 'PageDown',
  PhysicalKeyboardKey.arrowLeft: 'ArrowLeft',
  PhysicalKeyboardKey.arrowRight: 'ArrowRight',
  PhysicalKeyboardKey.arrowUp: 'ArrowUp',
  PhysicalKeyboardKey.arrowDown: 'ArrowDown',
  PhysicalKeyboardKey.numpadEnter: 'NumpadEnter',
  PhysicalKeyboardKey.controlLeft: 'ControlLeft',
  PhysicalKeyboardKey.controlRight: 'ControlRight',
  PhysicalKeyboardKey.shiftLeft: 'ShiftLeft',
  PhysicalKeyboardKey.shiftRight: 'ShiftRight',
  PhysicalKeyboardKey.altLeft: 'AltLeft',
  PhysicalKeyboardKey.altRight: 'AltRight',
  PhysicalKeyboardKey.metaLeft: 'MetaLeft',
  PhysicalKeyboardKey.metaRight: 'MetaRight',
  PhysicalKeyboardKey.numLock: 'NumLock',
};

/// Keypad block of HID usage page 7 (0x54…0x63), in usage order.
const _numpad = <String>[
  'NumpadDivide', 'NumpadMultiply', 'NumpadSubtract', 'NumpadAdd', 'NumpadEnter',
  'Numpad1', 'Numpad2', 'Numpad3', 'Numpad4', 'Numpad5',
  'Numpad6', 'Numpad7', 'Numpad8', 'Numpad9', 'Numpad0', 'NumpadDecimal',
];
