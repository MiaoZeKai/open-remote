// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'dart:convert';

import 'package:crypto/crypto.dart';

const qrPairingLifetime = Duration(minutes: 2);
const qrPairingPath = '/openremote/login';
const maxQrPairingAddresses = 8;
final _loginCode = RegExp(r'^[a-f0-9]{48}$');
final _keyPattern = RegExp(r'^[a-f0-9]{64}$');

/// What a host's pairing code says. [ticket] and [pin] are present only while
/// the host accepts public addresses: the ticket admits one stranger once, and
/// the pin names the host's key, so nobody else can answer in its place.
class LanInvite {
  const LanInvite(this.addresses, {this.ticket, this.pin});
  final List<String> addresses;
  final String? ticket, pin;

  bool get open => ticket != null && pin != null;

  /// Carry every address of the host. The scanning device may share only one
  /// of its networks, such as Tailscale on mobile data.
  String get link => Uri(
    scheme: 'openremote',
    host: 'lan',
    queryParameters: {
      'address': addresses.take(maxQrPairingAddresses),
      if (open) ...{'ticket': ticket!, 'pin': pin!},
    },
  ).toString();

  /// The LAN directory checks the subnet, port and this device's addresses
  /// before trying any of them.
  static LanInvite? parse(Uri uri) {
    if (uri.scheme != 'openremote' ||
        uri.authority != 'lan' ||
        uri.path.isNotEmpty ||
        uri.hasFragment) {
      return null;
    }
    try {
      final query = uri.queryParametersAll;
      final addresses = query['address'];
      if (addresses == null || addresses.length > maxQrPairingAddresses) {
        return null;
      }
      if (query.length == 1) return LanInvite(addresses);
      if (query case {
        'ticket': [final ticket],
        'pin': [final pin],
      } when query.length == 3 &&
          _keyPattern.hasMatch(ticket) &&
          _keyPattern.hasMatch(pin)) {
        return LanInvite(addresses, ticket: ticket, pin: pin);
      }
    } on FormatException {
      return null;
    } on ArgumentError {
      return null;
    }
    return null;
  }
}

List<int>? _ipv4(String address) {
  final octets = address.split('.').map(int.tryParse).toList();
  if (octets.length != 4 ||
      octets.any((octet) => octet == null || octet < 0 || octet > 255) ||
      octets.join('.') != address) {
    return null;
  }
  return octets.cast<int>();
}

/// An address on the internet. Some schools and companies use such addresses
/// inside their own network. Mirrors publicAddress in internal/lan.
bool isPublicPairingAddress(String address) {
  final octets = _ipv4(address);
  if (octets == null || isQrPairingAddress(address)) return false;
  final [a, b, c, _] = octets;
  return !(a == 0 ||
      a == 127 ||
      a >= 224 ||
      a == 192 && b == 0 && (c == 0 || c == 2) ||
      a == 192 && b == 88 && c == 99 ||
      // Proxy software hands these out as fake addresses.
      a == 198 && (b == 18 || b == 19) ||
      a == 198 && b == 51 && c == 100 ||
      a == 203 && b == 0 && c == 113);
}

bool isQrPairingAddress(String address) {
  final octets = _ipv4(address);
  if (octets == null) return false;
  final a = octets[0], b = octets[1];
  return a == 10 ||
      a == 192 && b == 168 ||
      a == 172 && b >= 16 && b <= 31 ||
      a == 169 && b == 254 ||
      a == 100 && b >= 64 && b <= 127;
}

/// The QR shares a short-lived secret for authenticating the LAN exchange.
/// The server login token and the desktop's claim secret stay off this link.
class QrPairingCode {
  const QrPairingCode(this.addresses, this.port, this.key);

  final List<String> addresses;
  final int port;
  final String key;

  Uri get link => Uri(
    scheme: 'openremote',
    host: 'pc-login',
    queryParameters: {
      'v': '1',
      'ip': addresses.join(','),
      'p': '$port',
      'k': key,
    },
  );

  static QrPairingCode? parse(String input) {
    if (input.length > 512) return null;
    final uri = Uri.tryParse(input.trim());
    if (uri == null ||
        uri.scheme != 'openremote' ||
        uri.authority != 'pc-login' ||
        uri.path.isNotEmpty ||
        uri.hasFragment) {
      return null;
    }
    try {
      final query = uri.queryParametersAll;
      if (query.length != 4 ||
          query.values.any((values) => values.length != 1) ||
          query['v']?.single != '1') {
        return null;
      }
      final ips = query['ip']?.single.split(',');
      final key = query['k']?.single;
      final port = int.tryParse(query['p']?.single ?? '');
      if (ips == null ||
          ips.isEmpty ||
          ips.length > maxQrPairingAddresses ||
          !ips.every(isQrPairingAddress) ||
          key == null ||
          !_keyPattern.hasMatch(key) ||
          port == null ||
          port < 1 ||
          port > 65535) {
        return null;
      }
      return QrPairingCode(ips.toSet().toList(), port, key);
    } on ArgumentError {
      return null;
    } on FormatException {
      return null;
    }
  }

  Map<String, String> request(Uri origin) => {
    'server': origin.toString(),
    'proof': _sign(['server', origin.toString()]),
  };

  bool verifyRequest(String origin, Object? proof) =>
      _verify(['server', origin], proof);

  Map<String, String> response(Uri origin, String code) => {
    'code': code,
    'proof': _sign(['ticket', origin.toString(), code]),
  };

  String? verifyResponse(Uri origin, Object? json) {
    if (json case {'code': final String code, 'proof': final proof}
        when _loginCode.hasMatch(code) &&
            _verify(['ticket', origin.toString(), code], proof)) {
      return code;
    }
    return null;
  }

  String _sign(List<String> fields) => Hmac(
    sha256,
    ascii.encode(key),
  ).convert(utf8.encode(jsonEncode(fields))).toString();

  bool _verify(List<String> fields, Object? proof) {
    if (proof is! String || !_keyPattern.hasMatch(proof)) return false;
    final expected = _sign(fields);
    var difference = 0;
    for (var i = 0; i < expected.length; i++) {
      difference |= expected.codeUnitAt(i) ^ proof.codeUnitAt(i);
    }
    return difference == 0;
  }
}
