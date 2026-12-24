// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openremote_native/openremote_native.dart';
import 'package:openremote_ui/openremote_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../strings.dart';
import 'session/remote_models.dart';
import 'session/remote_stats_tracker.dart';
import 'session/session_hint.dart';

Future<SharedPreferences> _freshPreferences() async {
  final prefs = await SharedPreferences.getInstance();
  // A session window can be its own process with an older copy.
  await prefs.reload();
  return prefs;
}

/// A saved "codec:way" choice; "auto" when unset.
class VideoChoice {
  const VideoChoice._(this._key);

  /// How this device encodes when it is controlled.
  static const encoder = VideoChoice._('host.videoEncoder');

  /// What this device asks for, and how it decodes it, when controlling.
  static const decoder = VideoChoice._('viewer.videoDecoder');

  final String _key;

  Future<String> load() async {
    try {
      final saved = (await _freshPreferences()).getString(_key);
      if (isVideoChoice(saved)) return saved!;
    } catch (_) {}
    return 'auto';
  }

  Future<void> save(String choice) async =>
      (await SharedPreferences.getInstance()).setString(_key, choice);

  /// Decode on the CPU, for graphics drivers that garble the picture.
  static Future<bool> softwareDecode() async =>
      splitVideoChoice(await decoder.load()).$2 == 'software';
}

/// Requests the codec of [VideoChoice.decoder] once per connection. A remote device that
/// lacks the codec stays on its automatic choice.
class StartupVideoCodec {
  String? _wanted, _requested, _id;
  Timer? _retry;
  int _retries = 0;

  Future<void> load() async {
    cancel();
    final (codec, _) = splitVideoChoice(await VideoChoice.decoder.load());
    _wanted = codec == 'auto' ? null : codec;
  }

  /// The codec to request now, or null when there is nothing to do yet.
  String? take(RemoteStats stats) {
    final wanted = _wanted;
    if (wanted == null ||
        _retry != null ||
        stats.pending ||
        stats.codecPending ||
        stats.codecOptions.isEmpty) {
      return null;
    }
    _wanted = null;
    // A colour mode carries its own codec.
    if (stats.usesColorStream ||
        stats.codecPreference == wanted ||
        !stats.canSelectCodec(wanted)) {
      return null;
    }
    return _requested = wanted;
  }

  void sent(String id) => _id = id;

  /// Whether [event] is a busy reply to the startup request; [again] runs when
  /// it is time to call [take] once more.
  bool retry(Map<String, Object?> event, void Function() again) {
    if (_id == null || event['id'] != _id) return false;
    _id = null;
    if (event['kind'] != 'codec-error' ||
        _retries >= 16 ||
        !isRetryableBusyEvent(event)) {
      return false;
    }
    _retries++;
    _wanted = _requested;
    _retry = Timer(const Duration(milliseconds: 500), () {
      _retry = null;
      again();
    });
    return true;
  }

  /// Also called when the user picks a codec in the session.
  void cancel() {
    _retry?.cancel();
    _retry = null;
    _wanted = _requested = _id = null;
    _retries = 0;
  }
}

/// Tells the user when this device cannot decode the picture, or only can on
/// the CPU, and offers H.264 for this connection.
class DecodeNotice {
  // Null until loaded: then nothing is known about what the user chose.
  String? _choice;
  bool _softwareShown = false;
  VoidCallback? _remove;

  /// Also when the codec changes or the session goes away.
  void dismiss() {
    _remove?.call();
    _remove = null;
  }

  Future<void> load() async {
    dismiss();
    _choice = null;
    _softwareShown = false;
    _choice = await VideoChoice.decoder.load();
  }

  /// Once per connection, unless the user asked for H.265 or for the CPU.
  void softwareH265(BuildContext context, RemoteStats stats, VoidCallback useH264) {
    final decoder = stats.decoder ?? '';
    if (_softwareShown ||
        _choice != 'auto' ||
        !decoder.startsWith('H.265') ||
        !decoder.contains('CPU') ||
        stats.codecOptions.isEmpty ||
        stats.codecPending ||
        splitVideoChoice(stats.codecPreference).$1 == 'h265') {
      return;
    }
    _softwareShown = true;
    final s = S.of(context);
    final offered = stats.codecOptions.containsKey('h264');
    _remove = showSessionHint(
      context,
      s.softwareH265Notice,
      actionLabel: offered ? s.useH264 : null,
      onAction: offered ? useH264 : null,
      hold: const Duration(seconds: 10),
    );
  }

  void failed(BuildContext context, RemoteStats stats, VoidCallback useH264) {
    final s = S.of(context);
    final offered = stats.codec != 'h264' && stats.codecOptions.containsKey('h264');
    final software =
        (defaultTargetPlatform == TargetPlatform.windows || defaultTargetPlatform == TargetPlatform.macOS) &&
        splitVideoChoice(_choice ?? 'auto').$2 != 'software';
    _remove = showSessionHint(
      context,
      s.decodeFailed,
      kind: SessionHintKind.error,
      tip: offered
          ? null
          : software
          ? s.decodeFailedSoftware
          : s.decodeFailedReconnect,
      actionLabel: offered ? s.useH264 : null,
      onAction: offered ? useH264 : null,
      hold: const Duration(seconds: 15),
    );
  }
}

/// How this device encodes when controlled and decodes when controlling, from
/// what it was found to support.
class VideoSettings extends StatefulWidget {
  const VideoSettings({super.key});

  @override
  State<VideoSettings> createState() => _VideoSettingsState();
}

class _VideoSettingsState extends State<VideoSettings> {
  // Kept so that reopening the settings does not wait for the check again.
  static ({List<String> encoders, List<String> decoders}) _found = (encoders: [], decoders: []);
  String _encoder = 'auto', _decoder = 'auto';
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
    unawaited(_detect());
  }

  Future<void> _load() async {
    final encoder = await VideoChoice.encoder.load();
    final decoder = await VideoChoice.decoder.load();
    if (!mounted) return;
    setState(() {
      _encoder = encoder;
      _decoder = decoder;
    });
  }

  Future<void> _detect() async {
    try {
      _found = await ORRemote.videoCapabilities();
    } on PlatformException {
      return;
    }
    if (mounted) setState(() {});
  }

  Widget _row({
    required String title,
    required String subtitle,
    required List<String> choices,
    required String value,
    required String Function(String, S) label,
    required VideoChoice choice,
  }) {
    final s = S.of(context);
    return ORListRow(
      title: title,
      subtitle: subtitle,
      trailing: Builder(
        builder: (anchor) => ORSelectField(
          // The row has little room; the menu carries "recommended".
          value: label(value, s),
          onTap: () async {
            final selected = await showOUPopover<String>(
              anchor,
              builder: (context) => ORMenuPanel(
                width: 280,
                entries: [
                  for (final item in ['auto', ...choices])
                    ORMenuItem(
                      label: item == 'auto' ? s.automaticRecommended : label(item, s),
                      checked: item == value,
                      onTap: () => Navigator.pop(context, item),
                    ),
                ],
              ),
            );
            if (!mounted || selected == null || selected == value) return;
            var failed = false;
            try {
              await choice.save(selected);
            } catch (_) {
              failed = true;
            }
            await _load();
            if (mounted) setState(() => _failed = failed);
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final (:encoders, :decoders) = _found;
    if (encoders.isEmpty && decoders.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: ORSpace.lg),
      child: ORListGroup(
        header: s.videoGroup,
        footer: _failed ? s.saveFailed : s.videoSettingsFooter,
        children: [
          if (encoders.isNotEmpty)
            _row(
              title: s.videoCodec,
              subtitle: s.videoEncodingHint,
              choices: encoders,
              value: _encoder,
              label: videoEncoderLabel,
              choice: VideoChoice.encoder,
            ),
          if (decoders.isNotEmpty)
            _row(
              title: s.videoDecoding,
              subtitle: s.videoDecodingHint,
              choices: decoders,
              value: _decoder,
              label: videoDecoderLabel,
              choice: VideoChoice.decoder,
            ),
        ],
      ),
    );
  }
}
