// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'dart:async';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:openremote_client/openremote_client.dart';
import 'package:openremote_ui/openremote_ui.dart';

import '../mock.dart';
import '../state.dart';
import '../strings.dart';

class DeviceQuickLaunch extends StatefulWidget {
  const DeviceQuickLaunch({
    super.key,
    required this.state,
    required this.device,
    required this.canLaunch,
    required this.onLaunch,
  });

  final AppState state;
  final MockDevice device;
  final bool canLaunch;
  final ValueChanged<QuickLaunchApp> onLaunch;

  @override
  State<DeviceQuickLaunch> createState() => _DeviceQuickLaunchState();
}

class _DeviceQuickLaunchState extends State<DeviceQuickLaunch> {
  QuickLaunchList? _list;
  bool _managing = false;
  bool _saving = false;
  bool _loading = true;
  String? _error;
  int _loadSequence = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_load(initial: true));
  }

  @override
  void didUpdateWidget(DeviceQuickLaunch oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.device.remote?.quickLaunchVersion !=
        widget.device.remote?.quickLaunchVersion) {
      unawaited(_load());
    }
  }

  Future<void> _load({bool refresh = false, bool initial = false}) async {
    final sequence = ++_loadSequence;
    if (!initial) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final list = await widget.state.quickLaunchApps(
        widget.device,
        refresh: refresh,
      );
      if (mounted && sequence == _loadSequence) setState(() => _list = list);
    } on ORClientFailure catch (error) {
      if (mounted && sequence == _loadSequence) {
        setState(() => _error = S.of(context).reason(error.message) ?? S.of(context).operationFailed);
      }
    } finally {
      if (mounted && sequence == _loadSequence) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _save(List<QuickLaunchApp> apps) async {
    if (_saving || _list == null) return;
    final sequence = ++_loadSequence;
    setState(() {
      _saving = true;
      _loading = false;
      _error = null;
    });
    try {
      final list = await widget.state.saveQuickLaunchApps(
        widget.device,
        _list!.version,
        apps,
      );
      if (mounted && sequence == _loadSequence) setState(() => _list = list);
    } on ORClientFailure catch (error) {
      if (!mounted) return;
      if (error.code == 'http_409') await _load(refresh: true);
      if (mounted) {
        setState(() => _error = S.of(context).reason(error.message) ?? S.of(context).operationFailed);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<Uint8List?> _icon(String hash) =>
      widget.state.client.quickLaunchIcon(widget.device.id, hash);

  Future<void> _add() async {
    if (_list == null) await _load(refresh: true);
    if (!mounted || _list == null || !widget.device.controllable) return;
    final pinned = _list!.items.map((app) => app.appId).toSet();
    final selected = await showQuickAppPicker(
      context,
      adding: true,
      limit: maxQuickLaunchApps - pinned.length,
      load: (refresh) async => [
        for (final app in await widget.state.appCatalog(
          widget.device,
          refresh: refresh,
        ))
          if (!pinned.contains(app.appId)) app,
      ],
      icon: _icon,
    );
    if (!mounted || selected == null || _list == null) return;
    final latest = _list!.items;
    final currentIds = latest.map((app) => app.appId).toSet();
    await _save([
      ...latest,
      ...selected
          .where((app) => !currentIds.contains(app.appId))
          .take(maxQuickLaunchApps - latest.length),
    ]);
  }

  void _move(int index, int offset) {
    final apps = [..._list!.items];
    final app = apps.removeAt(index);
    apps.insert(index + offset, app);
    unawaited(_save(apps));
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final m = context.or.metrics;
    final apps = _list?.items ?? const [];
    final canEdit = !_saving && !_loading && _list != null;
    final height = m.isPhone ? 108.0 : 126.0;
    final canAdd =
        widget.device.controllable &&
        !_loading &&
        !_saving &&
        apps.length < maxQuickLaunchApps;
    final addTile = Opacity(
      opacity: canAdd ? 1 : 0.55,
      child: ORAddTile(
        label: apps.length >= maxQuickLaunchApps ? s.quickLaunchLimit : s.add,
        height: height,
        onTap: canAdd ? _add : null,
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ORSectionHeader(
          title: s.quickLaunch,
          trailing: ORButton(
            label: _managing ? s.done : s.manage,
            variant: ORButtonVariant.ghost,
            size: ORButtonSize.small,
            onPressed: apps.isEmpty && !_managing
                ? null
                : () => setState(() => _managing = !_managing),
          ),
        ),
        if (_loading || _saving)
          ORLoadingState(
            padding: const EdgeInsets.symmetric(vertical: ORSpace.md),
            size: 22,
            strokeWidth: 2,
            message: _saving ? s.loadingSavingApps : s.loadingQuickLaunch,
          ),
        if (_error case final error?)
          Row(
            children: [
              Expanded(child: Text(error, style: context.or.text.caption)),
              ORButton(
                label: s.quickLaunchRetry,
                variant: ORButtonVariant.ghost,
                size: ORButtonSize.small,
                onPressed: () => _load(refresh: true),
              ),
            ],
          ),
        if (apps.isEmpty)
          addTile
        else
          GridView.extent(
            maxCrossAxisExtent: m.isPhone ? 170 : 195,
            mainAxisExtent: height,
            padding: EdgeInsets.zero,
            mainAxisSpacing: ORSpace.sm,
            crossAxisSpacing: ORSpace.sm,
            physics: const NeverScrollableScrollPhysics(),
            shrinkWrap: true,
            children: [
              for (final (i, app) in apps.indexed)
                _PinnedAppTile(
                  key: ValueKey(app.appId),
                  app: app,
                  icon: _icon,
                  onLaunch: !_managing && widget.canLaunch
                      ? () => widget.onLaunch(app)
                      : null,
                  managing: _managing,
                  onRemove: canEdit
                      ? () => _save([...apps]..removeAt(i))
                      : null,
                  onEarlier: canEdit && i > 0 ? () => _move(i, -1) : null,
                  onLater: canEdit && i < apps.length - 1
                      ? () => _move(i, 1)
                      : null,
                ),
              addTile,
            ],
          ),
      ],
    );
  }
}

class _PinnedAppTile extends StatelessWidget {
  const _PinnedAppTile({
    super.key,
    required this.app,
    required this.icon,
    required this.managing,
    this.onLaunch,
    this.onRemove,
    this.onEarlier,
    this.onLater,
  });

  final QuickLaunchApp app;
  final Future<Uint8List?> Function(String) icon;
  final bool managing;
  final VoidCallback? onLaunch, onRemove, onEarlier, onLater;

  @override
  Widget build(BuildContext context) {
    final c = context.or.colors;
    final s = S.of(context);
    final enabled = onLaunch != null || managing;
    return ORPressable(
      semanticLabel: app.name,
      onTap: onLaunch,
      builder: (_, state) => DecoratedBox(
        decoration: BoxDecoration(
          border: Border.all(color: state.hovered ? c.accent : c.border),
          borderRadius: BorderRadius.circular(context.or.metrics.cardRadius),
          color: state.hovered ? c.hover : c.surfaceRaised,
        ),
        child: Stack(
          children: [
            Center(
              child: Padding(
                padding: EdgeInsets.fromLTRB(8, 4, 8, managing ? 26 : 4),
                child: Opacity(
                  opacity: enabled ? 1 : 0.45,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      QuickAppIcon(app: app, load: icon, size: 36),
                      const SizedBox(height: ORSpace.xs),
                      Text(
                        app.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (managing) ...[
              Positioned(
                top: 0,
                right: 0,
                child: ORIconButton(
                  icon: AppIcons.close,
                  size: 28,
                  tooltip: s.remove,
                  onPressed: onRemove,
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    ORIconButton(
                      icon: AppIcons.back,
                      size: 28,
                      tooltip: s.quickLaunchMoveEarlier,
                      onPressed: onEarlier,
                    ),
                    ORIconButton(
                      icon: AppIcons.forward,
                      size: 28,
                      tooltip: s.quickLaunchMoveLater,
                      onPressed: onLater,
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class QuickAppIcon extends StatefulWidget {
  const QuickAppIcon({
    super.key,
    required this.app,
    required this.load,
    this.size = 32,
  });
  final QuickLaunchApp app;
  final Future<Uint8List?> Function(String) load;
  final double size;

  @override
  State<QuickAppIcon> createState() => _QuickAppIconState();
}

class _QuickAppIconState extends State<QuickAppIcon> {
  Future<Uint8List?>? _image;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(QuickAppIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.app.iconHash != widget.app.iconHash) _load();
  }

  void _load() {
    final hash = widget.app.iconHash;
    _image = widget.app.iconPng == null && hash != null
        ? widget.load(hash)
        : null;
  }

  @override
  Widget build(BuildContext context) {
    final placeholder = Icon(
      ORDeviceCenterIcons.apps,
      size: widget.size,
      opticalSize: AppIcons.opticalSizeFor(widget.size),
      color: context.or.colors.textSecondary,
    );
    return SizedBox.square(
      dimension: widget.size,
      child: FutureBuilder<Uint8List?>(
        future: _image,
        builder: (context, snapshot) =>
            switch (widget.app.iconPng ?? snapshot.data) {
              final bytes? => Image.memory(
                bytes,
                fit: BoxFit.contain,
                errorBuilder: (_, _, _) => placeholder,
              ),
              null => placeholder,
            },
      ),
    );
  }
}

Future<List<QuickLaunchApp>?> showQuickAppPicker(
  BuildContext context, {
  required bool adding,
  int limit = maxQuickLaunchApps,
  required Future<List<QuickLaunchApp>> Function(bool refresh) load,
  required Future<Uint8List?> Function(String hash) icon,
}) => showOUDialog<List<QuickLaunchApp>>(
  context,
  builder: (_) =>
      _QuickAppPicker(adding: adding, limit: limit, load: load, icon: icon),
);

class _QuickAppPicker extends StatefulWidget {
  const _QuickAppPicker({
    required this.adding,
    required this.limit,
    required this.load,
    required this.icon,
  });
  final bool adding;
  final int limit;
  final Future<List<QuickLaunchApp>> Function(bool) load;
  final Future<Uint8List?> Function(String) icon;

  @override
  State<_QuickAppPicker> createState() => _QuickAppPickerState();
}

class _QuickAppPickerState extends State<_QuickAppPicker> {
  late Future<List<QuickLaunchApp>> _apps = widget.load(false);
  final _selected = <String, QuickLaunchApp>{};
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final m = context.or.metrics;
    final c = context.or.colors;
    final t = context.or.text;
    final media = MediaQuery.of(context);
    final height = ((media.size.height - media.viewInsets.bottom) * 0.55).clamp(
      110.0,
      460.0,
    );
    return Padding(
      padding: EdgeInsets.only(bottom: media.viewInsets.bottom),
      child: ORDialog(
        width: 640,
        showClose: false,
        scrollBody: false,
        actions: [
          ORButton(
            label: s.cancel,
            variant: ORButtonVariant.secondary,
            onPressed: () => Navigator.pop(context),
          ),
          if (widget.adding)
            ORButton(
              label: s.add,
              onPressed: _selected.isEmpty
                  ? null
                  : () => Navigator.pop(context, _selected.values.toList()),
            ),
        ],
        child: SizedBox(
          height: height,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (m.isPhone) ...[
                Text(
                  widget.adding ? s.quickLaunchAddTitle : s.quickLaunch,
                  style: t.title,
                ),
                const SizedBox(height: ORSpace.sm),
              ],
              Row(
                children: [
                  if (!m.isPhone)
                    Expanded(
                      child: Text(
                        widget.adding ? s.quickLaunchAddTitle : s.quickLaunch,
                        style: t.title,
                      ),
                    ),
                  Expanded(
                    child: ORTextField(
                      placeholder: s.quickLaunchSearch,
                      prefixIcon: AppIcons.search,
                      onChanged: (value) =>
                          setState(() => _query = value.trim().toLowerCase()),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: ORSpace.sm),
              Expanded(
                child: FutureBuilder<List<QuickLaunchApp>>(
                  future: _apps,
                  builder: (context, snapshot) {
                    if (snapshot.connectionState != ConnectionState.done) {
                      return ORLoadingState(message: s.loadingQuickLaunch);
                    }
                    if (snapshot.hasError) {
                      final error = snapshot.error;
                      return Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              error is ORClientFailure
                                  ? s.reason(error.message) ?? s.operationFailed
                                  : s.operationFailed,
                              textAlign: TextAlign.center,
                            ),
                            ORButton(
                              label: s.quickLaunchRetry,
                              variant: ORButtonVariant.ghost,
                              onPressed: () {
                                setState(() {
                                  _selected.clear();
                                  _apps = widget.load(true);
                                });
                              },
                            ),
                          ],
                        ),
                      );
                    }
                    final apps = snapshot.data ?? const [];
                    final matching = apps
                        .where((app) => app.name.toLowerCase().contains(_query))
                        .toList();
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (widget.adding)
                          Text(
                            s.quickLaunchAvailable(apps.length),
                            style: t.caption,
                          ),
                        Expanded(
                          child: matching.isEmpty
                              ? Center(
                                  child: Text(
                                    apps.isEmpty && !widget.adding
                                        ? s.quickLaunchEmpty
                                        : s.quickLaunchNoMatches,
                                  ),
                                )
                              : ListView.separated(
                                  itemCount: matching.length,
                                  separatorBuilder: (_, _) =>
                                      const SizedBox(height: 4),
                                  itemBuilder: (_, i) {
                                    final app = matching[i];
                                    final checked = _selected.containsKey(
                                      app.appId,
                                    );
                                    final canSelect =
                                        !widget.adding ||
                                        checked ||
                                        _selected.length < widget.limit;
                                    void select() {
                                      if (!widget.adding) {
                                        Navigator.pop(context, [app]);
                                      } else if (canSelect) {
                                        setState(() {
                                          if (checked) {
                                            _selected.remove(app.appId);
                                          } else {
                                            _selected[app.appId] = app;
                                          }
                                        });
                                      }
                                    }

                                    return Material(
                                      color: checked
                                          ? c.accentSoft
                                          : c.surfaceMuted,
                                      borderRadius: BorderRadius.circular(
                                        ORRadius.md,
                                      ),
                                      child: InkWell(
                                        borderRadius: BorderRadius.circular(
                                          ORRadius.md,
                                        ),
                                        onTap: canSelect ? select : null,
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 10,
                                            vertical: 6,
                                          ),
                                          child: Row(
                                            children: [
                                              if (widget.adding)
                                                Checkbox(
                                                  value: checked,
                                                  onChanged: canSelect
                                                      ? (_) => select()
                                                      : null,
                                                ),
                                              QuickAppIcon(
                                                key: ValueKey(app.appId),
                                                app: app,
                                                load: widget.icon,
                                              ),
                                              const SizedBox(width: ORSpace.sm),
                                              Expanded(
                                                child: Text(
                                                  app.name,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    );
                                  },
                                ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
