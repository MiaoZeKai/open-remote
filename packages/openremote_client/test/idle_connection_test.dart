// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'dart:io';

import 'package:openremote_client/src/http_client_io.dart';
import 'package:test/test.dart';

void main() {
  test('a fallback poll 30 seconds later reuses its connection', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final ports = <int>{};
    server.listen((request) async {
      ports.add(request.connectionInfo!.remotePort);
      await request.response.close();
    });
    final client = createHttpClient((_) => true, ProxySettings());
    addTearDown(client.close);
    final uri = Uri.parse('http://127.0.0.1:${server.port}/');
    await client.get(uri);
    await Future<void>.delayed(const Duration(seconds: 31));
    await client.get(uri);
    expect(ports, hasLength(1));
  }, timeout: const Timeout(Duration(seconds: 45)));
}
