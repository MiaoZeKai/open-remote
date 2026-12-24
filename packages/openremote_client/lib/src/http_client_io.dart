// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

/// Mutable proxy configuration shared with the underlying [HttpClient].
class ProxySettings {
  /// One of `'none'`, `'system'`, or `'custom'`.
  String mode = 'none';

  /// Custom HTTP proxy `host:port` (normalized from optional `http://` prefix).
  String authority = '';
}

/// Parses a user-entered HTTP proxy string (`host:port` or `http://host:port`)
/// into `host:port`, or returns `null` when invalid.
String? parseHttpProxyAuthority(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  final uri = Uri.tryParse(
    trimmed.contains('://') ? trimmed : 'http://$trimmed',
  );
  if (uri == null || uri.host.isEmpty || !uri.hasPort || uri.port <= 0 || uri.port > 65535) {
    return null;
  }
  if (uri.scheme != 'http' && uri.scheme != 'https') return null;
  final host = uri.host.contains(':') ? '[${uri.host}]' : uri.host;
  return '$host:${uri.port}';
}

/// Resolves the proxy directive for [uri], keeping loopback and private LAN
/// servers direct and applying [proxy] for public destinations.
String resolveHttpProxy(
  Uri uri,
  bool Function(String host) isPrivateHost,
  ProxySettings proxy,
) {
  if (isPrivateHost(uri.host)) return 'DIRECT';
  return switch (proxy.mode) {
    'system' => HttpClient.findProxyFromEnvironment(uri),
    'custom' when proxy.authority.isNotEmpty =>
      'PROXY ${proxy.authority}; DIRECT',
    _ => 'DIRECT',
  };
}

/// HTTP client that never sends requests for loopback or private LAN
/// servers through a proxy, and applies [proxy] for public destinations.
http.Client createHttpClient(
  bool Function(String host) isPrivateHost,
  ProxySettings proxy,
) {
  final client = HttpClient()
    // Outlast the 30-second fallback poll, so it reuses its connection instead
    // of repeating the TLS handshake. Stay below the usual 60-second server limit.
    ..idleTimeout = const Duration(seconds: 45)
    ..findProxy = (uri) => resolveHttpProxy(uri, isPrivateHost, proxy);
  return IOClient(client);
}
