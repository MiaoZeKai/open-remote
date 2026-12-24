// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openremote_app/remote_keys.dart';

void main() {
  group('remoteKeyCode', () {
    test('sends the numeric keypad block as numpad names', () {
      const expected = <(PhysicalKeyboardKey, String)>[
        (PhysicalKeyboardKey.numpadDivide, 'NumpadDivide'),
        (PhysicalKeyboardKey.numpadMultiply, 'NumpadMultiply'),
        (PhysicalKeyboardKey.numpadSubtract, 'NumpadSubtract'),
        (PhysicalKeyboardKey.numpadAdd, 'NumpadAdd'),
        (PhysicalKeyboardKey.numpadEnter, 'NumpadEnter'),
        (PhysicalKeyboardKey.numpad1, 'Numpad1'),
        (PhysicalKeyboardKey.numpad2, 'Numpad2'),
        (PhysicalKeyboardKey.numpad3, 'Numpad3'),
        (PhysicalKeyboardKey.numpad4, 'Numpad4'),
        (PhysicalKeyboardKey.numpad5, 'Numpad5'),
        (PhysicalKeyboardKey.numpad6, 'Numpad6'),
        (PhysicalKeyboardKey.numpad7, 'Numpad7'),
        (PhysicalKeyboardKey.numpad8, 'Numpad8'),
        (PhysicalKeyboardKey.numpad9, 'Numpad9'),
        (PhysicalKeyboardKey.numpad0, 'Numpad0'),
        (PhysicalKeyboardKey.numpadDecimal, 'NumpadDecimal'),
      ];
      for (final (key, code) in expected) {
        expect(remoteKeyCode(key), code, reason: 'usage 0x${key.usbHidUsage.toRadixString(16)}');
      }
    });

    test('sends num lock', () {
      expect(remoteKeyCode(PhysicalKeyboardKey.numLock), 'NumLock');
    });

    test('leaves the main block alone', () {
      expect(remoteKeyCode(PhysicalKeyboardKey.digit1), 'Digit1');
      expect(remoteKeyCode(PhysicalKeyboardKey.keyA), 'KeyA');
      expect(remoteKeyCode(PhysicalKeyboardKey.f1), 'F1');
      expect(remoteKeyCode(PhysicalKeyboardKey.enter), 'Enter');
      expect(remoteKeyCode(PhysicalKeyboardKey.arrowLeft), 'ArrowLeft');
      expect(remoteKeyCode(PhysicalKeyboardKey.escape), 'Escape');
    });
  });
}
