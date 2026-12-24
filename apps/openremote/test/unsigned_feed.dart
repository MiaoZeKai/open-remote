// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'package:http/http.dart' as http;

/// Hides the signed feed, so [inner] sees only the plain one on GitHub.
class UnsignedFeed extends http.BaseClient {
  UnsignedFeed(this.inner);

  final http.Client inner;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async =>
      request.url.path.endsWith('.signed.json')
      ? http.StreamedResponse(const Stream.empty(), 404)
      : inner.send(request);

  @override
  void close() => inner.close();
}
