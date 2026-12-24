// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'tokens.dart';

/// Type scale in each system's own interface font.
@immutable
class ORTextStyles extends ThemeExtension<ORTextStyles> {
  const ORTextStyles({
    required this.display,
    required this.title,
    required this.headline,
    required this.body,
    required this.bodyStrong,
    required this.label,
    required this.caption,
    required this.mono,
  });

  factory ORTextStyles.from(ORColors c) {
    TextStyle s(double size, FontWeight w, Color color, {double h = 1.35}) =>
        TextStyle(
          fontSize: size,
          fontWeight: w,
          color: color,
          height: h,
          fontFamily: fontFamily,
          fontFamilyFallback: fontFallback,
          letterSpacing: 0,
        );
    return ORTextStyles(
      display: s(30, FontWeight.w700, c.textPrimary, h: 1.2),
      title: s(20, FontWeight.w600, c.textPrimary, h: 1.25),
      headline: s(16, FontWeight.w600, c.textPrimary),
      body: s(14, FontWeight.w400, c.textPrimary),
      bodyStrong: s(14, FontWeight.w600, c.textPrimary),
      label: s(13, FontWeight.w500, c.textSecondary),
      caption: s(12, FontWeight.w400, c.textTertiary),
      mono: s(11, FontWeight.w500, c.textPrimary, h: 1.3).copyWith(
        fontFamily: 'Menlo',
        fontFamilyFallback: const ['Consolas', 'Roboto Mono', 'monospace'],
      ),
    );
  }

  /// The system's interface font. Browsers cannot read it, so the web client
  /// brings a small one that `scripts/build-web.sh` adds under this name.
  static String get fontFamily =>
      kIsWeb ? 'OpenRemote Web Sans' : familyFor(defaultTargetPlatform);

  static String familyFor(TargetPlatform platform) => switch (platform) {
    // Segoe UI has a semibold and YaHei does not, so mixing them gives mixed
    // text two weights. YaHei's Latin letters are close to Segoe UI's.
    TargetPlatform.windows => 'Microsoft YaHei UI',
    TargetPlatform.macOS => '.AppleSystemUIFont',
    TargetPlatform.iOS => 'CupertinoSystemText',
    TargetPlatform.android || TargetPlatform.fuchsia => 'sans-serif',
    TargetPlatform.linux => 'Noto Sans CJK SC',
  };

  /// Chinese, shortcut symbols (⌘⌥⌃⇧) and anything else [fontFamily] lacks.
  static const List<String> fontFallback = [
    'PingFang SC',
    '.AppleSystemUIFont',
    'Apple Symbols',
    'Segoe UI Symbol',
    'Microsoft YaHei',
    'Segoe UI',
    'Noto Sans CJK SC',
    'Noto Sans SC',
  ];

  final TextStyle display;
  final TextStyle title;
  final TextStyle headline;
  final TextStyle body;
  final TextStyle bodyStrong;
  final TextStyle label;
  final TextStyle caption;
  final TextStyle mono;

  @override
  ORTextStyles copyWith() => this;

  @override
  ORTextStyles lerp(covariant ORTextStyles? other, double t) {
    if (other == null) return this;
    TextStyle l(TextStyle a, TextStyle b) => TextStyle.lerp(a, b, t)!;
    return ORTextStyles(
      display: l(display, other.display),
      title: l(title, other.title),
      headline: l(headline, other.headline),
      body: l(body, other.body),
      bodyStrong: l(bodyStrong, other.bodyStrong),
      label: l(label, other.label),
      caption: l(caption, other.caption),
      mono: l(mono, other.mono),
    );
  }
}
