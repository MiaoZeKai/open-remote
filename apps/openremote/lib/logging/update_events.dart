// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'dart:async';
import 'dart:io';

typedef UpdateLog = void Function(String event, [Map<String, Object> kv]);

/// What an update did, for exported logs. Addresses stay out of them: a
/// self-hosted source is only ever `custom`.
const updateEvents = {
  'update_feed',
  'update_feed_failed',
  'update_check',
  'update_source',
  'update_source_failed',
  'update_downloaded',
  'update_ready',
  'update_failed',
  'update_install',
};

const _hosts = {
  'cnb.cool': 'cnb',
  'cdn.jsdelivr.net': 'jsdelivr',
  'fastly.jsdelivr.net': 'jsdelivr-fastly',
  'raw.githubusercontent.com': 'github',
  'github.com': 'github',
};

String updateSource(Uri uri) => _hosts[uri.host] ?? 'other';

/// Why a request failed, without the address or path the error may name.
Map<String, Object> updateFailure(Object error) {
  final text = '$error';
  final status = RegExp(r'\bHTTP (\d{3})\b').firstMatch(text)?.group(1);
  return {
    'reason': status != null
        ? 'http'
        : error is TimeoutException
        ? 'timeout'
        : error is TlsException || text.contains('HandshakeException')
        ? 'tls'
        : text.contains('Failed host lookup')
        ? 'dns'
        : error is FormatException
        ? 'invalid'
        : error is FileSystemException
        ? 'disk'
        : error is IOException || text.contains('ClientException')
        ? 'network'
        : 'other',
    'status': ?(status == null ? null : int.parse(status)),
  };
}

const _reasons = {
  'http',
  'timeout',
  'tls',
  'dns',
  'invalid',
  'disk',
  'network',
  'other',
  'signature',
  'outdated',
  'slow',
  'incomplete',
  'checksum',
};
const _results = {
  'current',
  'available',
  'externalAvailable',
  'unavailable',
  'failed',
  'unsigned',
};

/// The fields of an update event that may leave this computer.
Map<String, Object> safeUpdateFields(Map<dynamic, dynamic> kv) => {
  for (final k in const ['status', 'serial', 'offset', 'bytes', 'ms', 'kbps'])
    if (kv[k] is int) k: kv[k] as int,
  if (_hosts.containsValue(kv['source']) ||
      const {'custom', 'other'}.contains(kv['source']))
    'source': kv['source'] as String,
  if (_reasons.contains(kv['reason'])) 'reason': kv['reason'] as String,
  if (_results.contains(kv['result'])) 'result': kv['result'] as String,
  for (final (k, pattern) in [
    ('version', r'^\d{1,4}(\.\d{1,4}){2}$'),
    ('code', r'^update_[a-z_]{1,48}$'),
  ])
    if (kv[k] is String && RegExp(pattern).hasMatch(kv[k] as String))
      k: kv[k] as String,
};
