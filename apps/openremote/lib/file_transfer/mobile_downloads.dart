// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openremote_native/openremote_native.dart';
import 'package:openremote_ui/openremote_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../strings.dart';
import 'file_transfer_service.dart';
import 'transfer_locations.dart';

/// A file this phone downloaded from a computer.
class DownloadRecord {
  DownloadRecord({
    required this.id,
    required this.name,
    required this.location,
    required this.device,
    required this.time,
    required this.size,
    this.taskId,
  });

  factory DownloadRecord.fromJson(Map<String, dynamic> json) => DownloadRecord(
    id: json['id'] as String,
    name: json['name'] as String,
    location: json['location'] as String,
    device: json['device'] as String? ?? '',
    time: json['time'] as int? ?? 0,
    size: json['size'] as int? ?? -1,
    taskId: json['taskId'] as String?,
  );

  final String id;
  final String name;

  /// A file path (iOS, or Android before publishing) or a content:// URI.
  final String location;
  final String device;

  /// Milliseconds since the epoch.
  final int time;
  final int size;
  final String? taskId;

  String get extension {
    final dot = name.lastIndexOf('.');
    return dot <= 0 ? '' : name.substring(dot + 1).toLowerCase();
  }

  bool get media => const {
    'jpg', 'jpeg', 'png', 'gif', 'heic', 'heif', 'webp', 'bmp', //
    'mp4', 'mov', 'm4v', '3gp', 'mkv', 'webm',
  }.contains(extension);

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'location': location,
    'device': device,
    'time': time,
    'size': size,
    'taskId': ?taskId,
  };
}

/// Downloads kept on this phone: moves finished downloads to the system
/// downloads folder (Android) and remembers them for "下载的文件".
class MobileDownloads extends ChangeNotifier {
  MobileDownloads._();

  static final instance = MobileDownloads._();
  static const _channel = MethodChannel('openremote/downloads');
  static const _key = 'mobile_downloads_v1';

  List<DownloadRecord> records = const [];
  bool _loaded = false;
  final _handled = <String>{};

  bool get _android => !kIsWeb && Platform.isAndroid;

  DownloadRecord? get latestRecord {
    if (records.isEmpty) return null;
    return records.reduce((a, b) => a.time >= b.time ? a : b);
  }

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key);
      if (raw != null) {
        records = [
          for (final item in jsonDecode(raw) as List)
            DownloadRecord.fromJson(item as Map<String, dynamic>),
        ];
      }
    } catch (_) {
      records = const [];
    }
    notifyListeners();
  }

  Future<void> _save() async {
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _key,
        jsonEncode([for (final record in records) record.toJson()]),
      );
    } catch (_) {
      // The list stays in memory for this run.
    }
  }

  /// Asks for legacy storage access where Android needs it (before 10).
  Future<void> prepare() async {
    if (!_android) return;
    try {
      await _channel.invokeMethod<bool>('requestStorage');
    } on PlatformException {
      return;
    } on MissingPluginException {
      return;
    }
  }

  /// Publishes [service]'s finished downloads as they complete.
  VoidCallback watch(FileTransferService service, String device) {
    for (final task in service.tasks) {
      _handled.add(task['id'] as String);
    }
    void listener() {
      for (final task in service.tasks) {
        if (task['direction'] != 'download' || task['state'] != 'completed') {
          continue;
        }
        if (_handled.add(task['id'] as String)) {
          unawaited(_publish(task, device));
        }
      }
    }

    service.addListener(listener);
    return () => service.removeListener(listener);
  }

  Future<void> _publish(Map<String, dynamic> task, String device) async {
    await load();
    final saved = task['savedPath'] as String?;
    if (saved == null || saved.isEmpty) return;
    final files = <(File, String)>[];
    if (task['isDir'] == true) {
      final root = Directory(saved);
      final base = root.parent.path;
      try {
        await for (final item in root.list(recursive: true, followLinks: false)) {
          if (item is! File) continue;
          final relative = item.parent.path.substring(base.length);
          files.add((item, relative.replaceAll(r'\', '/').replaceFirst(RegExp('^/'), '')));
        }
      } on FileSystemException {
        return;
      }
    } else {
      files.add((File(saved), ''));
    }
    final added = <DownloadRecord>[];
    for (final (index, (file, folder)) in files.indexed) {
      final name = file.uri.pathSegments.last;
      var location = file.path;
      int size;
      try {
        size = await file.length();
      } on FileSystemException {
        continue;
      }
      if (_android) {
        try {
          final published = await _channel.invokeMethod<String>('publish', {
            'path': file.path,
            'folder': folder,
            'name': name,
          });
          if (published != null) location = published;
        } on PlatformException {
          // Keep the private copy; it still opens and shares.
        }
      }
      added.add(
        DownloadRecord(
          id: '${task['id']}-$index',
          name: name,
          location: location,
          device: device,
          time: DateTime.now().millisecondsSinceEpoch,
          size: size,
          taskId: task['id'] as String,
        ),
      );
    }
    if (_android && task['isDir'] == true) {
      final leftovers = Directory(saved);
      if (await leftovers.exists() &&
          added.every((record) => record.location.startsWith('content:'))) {
        try {
          await leftovers.delete(recursive: true);
        } on FileSystemException {
          // Leftovers stay in the private folder.
        }
      }
    }
    records = [...added.reversed, ...records];
    await _save();
  }

  List<DownloadRecord> forTask(String taskId) =>
      records.where((record) => record.taskId == taskId).toList();

  Future<void> open(DownloadRecord record) => _channel.invokeMethod<void>(
    'open',
    {'location': record.location, 'name': record.name},
  );

  Future<void> share(DownloadRecord record) => _channel.invokeMethod<void>(
    'share',
    {'location': record.location, 'name': record.name},
  );

  Future<void> saveToAlbum(DownloadRecord record) => _channel.invokeMethod<void>(
    'saveToAlbum',
    {'location': record.location, 'name': record.name},
  );

  Future<void> delete(DownloadRecord record) async {
    if (_android) {
      await _channel.invokeMethod<void>('delete', {'location': record.location});
    } else {
      final file = File(record.location);
      if (await file.exists()) await file.delete();
    }
    records = [
      for (final other in records)
        if (other.id != record.id) other,
    ];
    await _save();
  }

  /// Opens the system file manager at this app's downloads folder.
  /// When the directory cannot be opened, falls back to opening/previewing [fallback].
  Future<void> openInFileManager({DownloadRecord? fallback}) =>
      _channel.invokeMethod<void>('openInFileManager', {
        if (fallback != null) ...{
          'location': fallback.location,
          'name': fallback.name,
        },
      });
}

/// Opens the downloaded files folder directly in the system file manager.
/// On Android/iOS, avoids pushing a separate in-app page and falls back to
/// opening/previewing [fallback] (or the latest downloaded record) if the
/// system file manager cannot open the directory.
Future<void> openDownloads(
  BuildContext context, {
  DownloadRecord? fallback,
  MobileDownloads? downloads,
  TargetPlatform? platformOverride,
}) async {
  final platform = platformOverride ?? defaultTargetPlatform;
  final isMobile =
      !kIsWeb &&
      (platform == TargetPlatform.android || platform == TargetPlatform.iOS);
  if (!isMobile) {
    final folder = await TransferLocations.ensureReceiveFolder();
    if (folder != null) await OpenRemoteNative.revealInFileManager(folder);
    return;
  }
  final store = downloads ?? MobileDownloads.instance;
  var target = fallback;
  if (target == null) {
    await store.load();
    target = store.latestRecord;
  }
  final strings = context.mounted ? S.of(context) : null;
  try {
    await store.openInFileManager(fallback: target);
  } on PlatformException catch (error) {
    if (!context.mounted) return;
    final s = strings ?? S.of(context);
    showOUToast(
      context,
      error.code == 'file_unavailable'
          ? s.downloadMissing
          : s.reason(error.message) ?? s.downloadsOpenFailed,
    );
  } on MissingPluginException {
    if (!context.mounted) return;
    showOUToast(context, (strings ?? S.of(context)).downloadsOpenFailed);
  }
}
