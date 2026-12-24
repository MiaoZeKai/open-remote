// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:openremote_native/openremote_native.dart';

/// Keeps Windows' native picture window, which shows SDR and HDR, inside the
/// video and leaves Flutter's menus and overlays visible. This only measures
/// frames Flutter draws.
class WindowsHdrViewport extends StatefulWidget {
  const WindowsHdrViewport({
    super.key,
    this.viewer,
    this.onVisibility,
    required this.visible,
    required this.exclusions,
    this.clip,
    required this.child,
  }) : assert((viewer == null) != (onVisibility == null));

  final ORRemoteViewer? viewer;
  final ValueChanged<bool>? onVisibility;
  final bool visible;
  final List<GlobalKey> exclusions;

  /// Keeps a picture larger than this area from covering what is around it.
  final GlobalKey? clip;
  final Widget child;

  @override
  State<WindowsHdrViewport> createState() => _WindowsHdrViewportState();
}

class _WindowsHdrViewportState extends State<WindowsHdrViewport> {
  Rect? _bounds;
  List<Rect> _exclusions = const [];
  var _routeVisible = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback(_measure);
  }

  @override
  void didUpdateWidget(WindowsHdrViewport oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.viewer != widget.viewer) {
      unawaited(oldWidget.viewer?.setWindowsHdrViewport(null));
      _bounds = null;
      _exclusions = const [];
    }
  }

  /// [whole] keeps the size in pixels: a stray extra one would rescale, and
  /// so blur, a picture shown pixel for pixel.
  Rect? _pixels(RenderObject? render, double scale, {bool whole = false}) {
    if (render is! RenderBox ||
        !render.attached ||
        !render.hasSize ||
        render.size.isEmpty) {
      return null;
    }
    final area = render.localToGlobal(Offset.zero) & render.size;
    if (whole && area.isFinite) {
      return Rect.fromLTWH(
        (area.left * scale).roundToDouble(),
        (area.top * scale).roundToDouble(),
        (area.width * scale).roundToDouble(),
        (area.height * scale).roundToDouble(),
      );
    }
    return area.isFinite
        ? Rect.fromLTRB(
            (area.left * scale).floorToDouble(),
            (area.top * scale).floorToDouble(),
            (area.right * scale).ceilToDouble(),
            (area.bottom * scale).ceilToDouble(),
          )
        : null;
  }

  /// What toasts and tooltips paint above this page: they sit in the overlay,
  /// not in the page, and have no key here.
  List<RenderBox> _floating() {
    final own = context.findRenderObject();
    if (own == null) return const [];
    final boxes = <RenderBox>[];
    void painted(RenderObject node) {
      switch (node) {
        case RenderOffstage(offstage: true):
          return;
        case RenderDecoratedBox() ||
            RenderPhysicalModel() ||
            RenderPhysicalShape() ||
            RenderBackdropFilter() ||
            RenderCustomPaint() ||
            RenderParagraph():
          boxes.add(node as RenderBox);
        default:
          node.visitChildren(painted);
      }
    }

    for (final overlay in {
      Overlay.maybeOf(context),
      Overlay.maybeOf(context, rootOverlay: true),
    }) {
      final theater = overlay?.context.findRenderObject();
      if (theater == null) continue;
      // The entry this page is in; the ones after it lie above.
      RenderObject? page = own;
      while (page != null && page.parent != theater) {
        page = page.parent;
      }
      if (page == null) continue;
      var above = false;
      theater.visitChildren((child) {
        if (child == page) {
          above = true;
        } else if (above) {
          painted(child);
        }
      });
    }
    return boxes;
  }

  void _measure(Duration _) {
    if (!mounted) return;
    final scale = View.of(context).devicePixelRatio;
    final bounds = widget.visible && _routeVisible
        ? _pixels(context.findRenderObject(), scale, whole: widget.clip != null)
        : null;
    final clip = _pixels(widget.clip?.currentContext?.findRenderObject(), scale);
    final exclusions = [
      if (bounds != null && clip != null) ...[
        if (bounds.top < clip.top) Rect.fromLTRB(bounds.left, bounds.top, bounds.right, clip.top),
        if (bounds.bottom > clip.bottom) Rect.fromLTRB(bounds.left, clip.bottom, bounds.right, bounds.bottom),
        if (bounds.left < clip.left) Rect.fromLTRB(bounds.left, bounds.top, clip.left, bounds.bottom),
        if (bounds.right > clip.right) Rect.fromLTRB(clip.right, bounds.top, bounds.right, bounds.bottom),
      ],
      if (bounds != null)
        for (final render in [
          for (final key in widget.exclusions)
            key.currentContext?.findRenderObject(),
          ..._floating(),
        ])
          if (_pixels(render, scale) case final box? when box.overlaps(bounds))
            box.intersect(bounds),
    ];
    if (bounds != _bounds || !listEquals(exclusions, _exclusions)) {
      _bounds = bounds;
      _exclusions = exclusions;
      widget.onVisibility?.call(bounds != null && exclusions.isEmpty);
      unawaited(widget.viewer?.setWindowsHdrViewport(bounds, exclusions));
    }
    WidgetsBinding.instance.addPostFrameCallback(_measure);
  }

  @override
  Widget build(BuildContext context) {
    _routeVisible = ModalRoute.isCurrentOf(context) ?? true;
    return widget.child;
  }

  @override
  void dispose() {
    unawaited(widget.viewer?.setWindowsHdrViewport(null));
    super.dispose();
  }
}
