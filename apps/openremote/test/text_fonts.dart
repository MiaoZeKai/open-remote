// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:openremote_ui/openremote_ui.dart';

/// Loads a real Chinese font under every platform's interface font name.
/// Tests cannot see system fonts and would draw a square for each character.
Future<void> loadTextFonts() async {
  for (final platform in TargetPlatform.values) {
    final font = FontLoader(ORTextStyles.familyFor(platform));
    for (final weight in ['Regular', 'SemiBold']) {
      final bytes = File('web_fonts/NotoSansSC-$weight.ttf').readAsBytesSync();
      font.addFont(Future.value(ByteData.sublistView(bytes)));
    }
    await font.load();
  }
}
