// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:openremote_native/openremote_native.dart';

import 'desktop_layout.dart';
import 'session_ipc_protocol.dart';
import '../../strings.dart';

enum MultiScreenMode { single, split, merged }

class MultiScreenTile {
  const MultiScreenTile(this.id, this.slot, this.bounds, this.texture);

  final String id;
  final int slot;
  final Rect bounds;
  final int? texture;
}

class MultiScreenLayout {
  MultiScreenLayout(this.epoch, List<MultiScreenTile> tiles)
    : tiles = List.unmodifiable(tiles),
      bounds = tiles
          .map((tile) => tile.bounds)
          .reduce((a, b) => a.expandToInclude(b));

  final int epoch;
  final List<MultiScreenTile> tiles;
  final Rect bounds;

  Rect rectFor(MultiScreenTile tile, Rect picture) => Rect.fromLTWH(
    picture.left +
        (tile.bounds.left - bounds.left) * picture.width / bounds.width,
    picture.top +
        (tile.bounds.top - bounds.top) * picture.height / bounds.height,
    tile.bounds.width * picture.width / bounds.width,
    tile.bounds.height * picture.height / bounds.height,
  );

  Map<String, Object>? pointer(
    Offset point,
    Rect picture, {
    bool release = false,
  }) {
    if (picture.isEmpty) return null;
    MultiScreenTile? closest;
    Rect? closestRect;
    var distance = double.infinity;
    for (final tile in tiles) {
      final rect = rectFor(tile, picture);
      final dx = math.max(
        0.0,
        math.max(rect.left - point.dx, point.dx - rect.right),
      );
      final dy = math.max(
        0.0,
        math.max(rect.top - point.dy, point.dy - rect.bottom),
      );
      final metric = dx * dx + dy * dy;
      if (metric < distance) {
        closest = tile;
        closestRect = rect;
        distance = metric;
      }
      if (rect.contains(point)) break;
    }
    if (closest == null || closestRect == null || (distance != 0 && !release)) {
      return null;
    }
    return {
      'targetDisplay': closest.id,
      'multiScreenEpoch': epoch,
      'x': ((point.dx - closestRect.left) / closestRect.width).clamp(0.0, 1.0),
      'y': ((point.dy - closestRect.top) / closestRect.height).clamp(0.0, 1.0),
    };
  }

  static MultiScreenLayout? fromEvent(Map state, Object? textures) {
    final epoch = state['epoch'];
    final wire = state['tiles'];
    if (epoch is! int ||
        epoch <= 0 ||
        wire is! List ||
        wire.length < 2 ||
        wire.length > 4 ||
        textures is! Map) {
      return null;
    }
    final tiles = <MultiScreenTile>[];
    final ids = <String>{};
    for (final value in wire) {
      if (value is! Map) return null;
      final id = value['id'], slot = value['slot'];
      final x = value['x'],
          y = value['y'],
          width = value['width'],
          height = value['height'];
      if (id is! String ||
          !ids.add(id) ||
          slot != tiles.length ||
          x is! int ||
          y is! int ||
          width is! int ||
          height is! int ||
          width <= 0 ||
          height <= 0) {
        return null;
      }
      final texture = textures['$slot'];
      if (slot != 0 && texture is! int) return null;
      tiles.add(
        MultiScreenTile(
          id,
          slot as int,
          Rect.fromLTWH(
            x.toDouble(),
            y.toDouble(),
            width.toDouble(),
            height.toDouble(),
          ),
          texture is int ? texture : null,
        ),
      );
    }
    return MultiScreenLayout(epoch, tiles);
  }
}

class SessionMultiScreen extends ChangeNotifier {
  SessionMultiScreen({this.desktop = false});

  final bool desktop;
  final layout = DesktopLayout();
  String device = '', deviceKey = '', toolbarPort = '';
  bool? dark;
  int? accent;
  String? lang;
  int? profile;
  Map<String, String> labels = {};
  String? restoreLayout;
  void Function(String)? saveLayout;
  int? rtt;
  bool unifiedDetachedWindows = false;
  final Map<int, String> streamTokens = {};
  final Map<int, WindowStreamStats> screenStats = {};
  void Function(int slot, WindowStreamStats stats)? onScreenStats;
  MultiScreenTile? get mainTile =>
      split ? tiles.where((t) => t.id == layout.selected).firstOrNull : null;

  Timer? _resume;
  bool _displayBusy = false;
  String? _restoring;
  int _attempts = 0;

  void updateDisplays(
    Map<String, String> names,
    String? active, {
    bool busy = false,
  }) {
    _displayBusy = busy;
    if (busy) _cancelResume();
    labels = names;
    layout.sync(names.keys.toList(), active);
    _restore();
  }

  void _cancelResume() {
    _resume?.cancel();
    _resume = null;
  }

  void _restore() {
    if (!desktop ||
        !available ||
        layout.ids.length < 2 ||
        _displayBusy ||
        _resume != null ||
        _viewer == null ||
        restoreLayout == null ||
        changing) {
      return;
    }
    // Availability can precede display-confirmed and the host encoder's
    // format acknowledgement. Keep the preference until both have settled.
    _resume = Timer(Duration(milliseconds: _attempts == 0 ? 600 : 1500), () {
      _resume = null;
      if (!available ||
          _displayBusy ||
          changing ||
          layout.ids.length < 2 ||
          restoreLayout == null ||
          mode != MultiScreenMode.single) {
        return;
      }
      layout.restore(restoreLayout!);
      if (layout.outside.isEmpty) return;
      _restoring = restoreLayout;
      restoreLayout = null;
      _attempts++;
      choose(MultiScreenMode.split, individual: true, restoring: true);
    });
  }

  void detach(String id) {
    if (!available || !desktop || changing || !layout.detach(id)) return;
    if (!split) {
      choose(MultiScreenMode.split, individual: true);
    } else {
      _showWindows(true);
      notifyListeners();
    }
  }

  void selectTab(String id) {
    if (!split || !layout.ids.contains(id) || layout.contains(id)) return;
    _viewer?.releaseAll();
    layout.selected = id;
    notifyListeners();
  }

  void dock(String id) {
    if (!split || !layout.dock(id)) return;
    if (layout.outside.isEmpty) {
      choose(MultiScreenMode.single);
    } else {
      _showWindows(true);
      notifyListeners();
    }
  }

  void syncTheme({
    required bool dark,
    required int accent,
    required String lang,
    required int profile,
  }) {
    if (this.dark == dark &&
        this.accent == accent &&
        this.lang == lang &&
        this.profile == profile) {
      return;
    }
    this.dark = dark;
    this.accent = accent;
    this.lang = lang;
    this.profile = profile;
    _identity();
  }

  void _identity() {
    if (desktop && device.isNotEmpty) {
      _viewer?.displayCommand({
        'kind': 'desktop-window-info',
        'device': device,
        'deviceKey': deviceKey,
        'toolbarPort': toolbarPort,
        'rtt': ?rtt,
        'dark': ?dark,
        'accent': ?accent,
        'lang': ?lang,
        'profile': ?profile,
      });
    }
  }

  bool available = false;
  MultiScreenMode mode = MultiScreenMode.single;
  MultiScreenLayout? _layout;
  Timer? _waiting;
  bool _closing = false;
  ORRemoteViewer? _viewer;
  ORRemoteViewer? get sessionViewer => _viewer;

  MultiScreenLayout? get merged =>
      mode == MultiScreenMode.merged ? _layout : null;
  bool get pending => _waiting != null;
  bool get changing => pending || _closing;
  int get epoch => _layout?.epoch ?? 0;
  List<MultiScreenTile> get tiles => _layout?.tiles ?? const [];
  Set<String> get displayIds => {
    for (final tile in _layout?.tiles ?? const <MultiScreenTile>[]) tile.id,
  };
  bool get split => mode == MultiScreenMode.split && _layout != null;

  void bind(ORRemoteViewer? viewer) {
    _cancelResume();
    _attempts = 0;
    if (split) restoreLayout = layout.snapshot;
    restoreLayout ??= _restoring;
    _restoring = null;
    if (viewer == null) {
      layout.sync([], null);
    }
    layout.reset();
    _viewer = viewer;
    unifiedDetachedWindows = viewer?.unifiedDetachedWindows == true;
    _identity();
    _waiting?.cancel();
    _waiting = null;
    _layout = null;
    _closing = false;
    available = false;
    mode = MultiScreenMode.single;
    streamTokens.clear();
    screenStats.clear();
    notifyListeners();
  }

  void choose(
    MultiScreenMode next, {
    bool individual = false,
    bool restoring = false,
  }) {
    if (!restoring) {
      _cancelResume();
      _restoring = null;
      restoreLayout = null;
    }
    final viewer = _viewer;
    if (viewer == null ||
        mode == next && next != MultiScreenMode.split ||
        (!available && next != MultiScreenMode.single) ||
        (next == MultiScreenMode.split && !desktop)) {
      return;
    }
    if (desktop) {
      if (next != MultiScreenMode.split) {
        layout.reset();
        saveLayout?.call('');
      } else if (!individual) {
        layout.separate();
      }
    }
    final wasPending = pending;
    mode = next;
    viewer.releaseAll();
    _waiting?.cancel();
    _waiting = null;
    if (next == MultiScreenMode.single) {
      _closing = _layout != null || wasPending;
      _layout = null;
      streamTokens.clear();
      screenStats.clear();
      _showWindows(false);
      viewer.displayCommand({'kind': 'multiscreen-set', 'enabled': false});
    } else if (_layout == null) {
      _closing = false;
      if (!wasPending) {
        viewer.displayCommand({'kind': 'multiscreen-set', 'enabled': true});
      }
      _waiting = Timer(
        const Duration(seconds: 12),
        () => choose(MultiScreenMode.single),
      );
    } else {
      _showWindows(next == MultiScreenMode.split);
    }
    notifyListeners();
  }

  void _showWindows(bool enabled) {
    if (desktop) {
      if (enabled) saveLayout?.call(layout.snapshot);
      _viewer?.displayCommand({
        'kind': 'multiscreen-presentation',
        if (enabled) ...{
          'slots': [
            for (final t in tiles)
              if (layout.contains(t.id)) t.slot,
          ],
          'tile': layout.tile,
          'epoch': epoch,
          'titles': {
            for (final t in tiles)
              '${t.slot}': labels[t.id] ?? S.ofSystem.screenNumber(t.slot + 1),
          },
          'numbers': {
            for (final t in tiles) '${t.slot}': layout.ids.indexOf(t.id) + 1,
          },
        },
        'enabled': enabled,
      });
    }
  }

  void Function(int)? mountViewport;

  bool receive(Map<String, Object?> event) {
    if (event['kind'] == 'desktop-viewport-created') {
      if (event['host'] case final int host) mountViewport?.call(host);
      return true;
    }
    if (event['kind'] == 'multiscreen-stats' && desktop && split) {
      final stats = event['multiscreenStats'];
      if (stats is Map && stats['epoch'] == epoch && stats['screens'] is List) {
        final screens = stats['screens'] as List;
        for (final row in screens) {
          if (row is! Map) continue;
          final displayId = row['display'] as String?;
          final tile = tiles.where((t) => t.id == displayId).firstOrNull;
          if (tile == null) continue;
          final sentBps = (row['sentBps'] as num?)?.toDouble();
          final fps = (row['fps'] as num?)?.toDouble();
          final stream = WindowStreamStats(
            fps: fps,
            kbps: sentBps != null && sentBps > 0 ? sentBps / 1000.0 : null,
            size: tile.bounds.size,
            encoder: row['encoder'] as String?,
            capture: row['capture'] as String?,
          );
          screenStats[tile.slot] = stream;
          onScreenStats?.call(tile.slot, stream);
        }
        _viewer?.displayCommand({
          'kind': 'desktop-window-stats',
          'epoch': epoch,
          'screens': screens,
          'rtt': ?rtt,
        });
      }
    }
    if (event['kind'] == 'multiscreen-tokens') {
      final tokenEpoch = (event['epoch'] as num?)?.toInt();
      final raw = event['tokens'];
      if (raw is Map && (tokenEpoch == null || tokenEpoch == epoch || raw.isEmpty)) {
        streamTokens.clear();
        for (final entry in raw.entries) {
          final slot = int.tryParse('${entry.key}');
          final tok = entry.value;
          if (slot != null && tok is String && tok.isNotEmpty) {
            streamTokens[slot] = tok;
          }
        }
        notifyListeners();
      }
      return true;
    }
    if (event['kind'] == 'multiscreen-window-closed') {
      if (event['slot'] case final int slot) {
        if (event['epoch'] == epoch && slot >= 0 && slot < tiles.length) {
          dock(tiles[slot].id);
        }
        return true;
      }
      choose(MultiScreenMode.single);
      return true;
    }
    if (event['kind'] != 'multiscreen-state') return false;
    final state = event['multiscreen'];
    if (state is! Map) return true;
    available = state['available'] == true;
    final previousEpoch = _layout?.epoch;
    if (state['epoch'] == null || state['epoch'] == 0) _closing = false;
    final next = MultiScreenLayout.fromEvent(state, event['textures']);
    if (next != null && mode != MultiScreenMode.single) {
      _restoring = null;
      _layout = next;
      _waiting?.cancel();
      _waiting = null;
      if (layout.ids.isEmpty && desktop) {
        layout.sync(tiles.map((t) => t.id).toList(), tiles.first.id);
        if (split) layout.separate();
      }
      if (previousEpoch != epoch) _showWindows(split);
    } else if (!available ||
        previousEpoch != null ||
        state['error'] is String) {
      if (_restoring != null && _attempts < 2) restoreLayout = _restoring;
      _restoring = null;
      _layout = null;
      _waiting?.cancel();
      _waiting = null;
      mode = MultiScreenMode.single;
      streamTokens.clear();
      layout.reset();
      _showWindows(false);
    }
    _restore();
    notifyListeners();
    return true;
  }

  @override
  void dispose() {
    _cancelResume();
    _waiting?.cancel();
    super.dispose();
  }
}

class MultiScreenPicture extends StatelessWidget {
  const MultiScreenPicture({
    super.key,
    required this.layout,
    required this.mainTexture,
  });

  final MultiScreenLayout layout;
  final int mainTexture;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final picture = Offset.zero & constraints.biggest;
      return Stack(
        fit: StackFit.expand,
        children: [
          const ColoredBox(color: Colors.black),
          for (final tile in layout.tiles)
            Positioned.fromRect(
              rect: layout.rectFor(tile, picture),
              child: Texture(
                textureId: tile.texture ?? mainTexture,
                filterQuality: FilterQuality.medium,
              ),
            ),
        ],
      );
    },
  );
}
