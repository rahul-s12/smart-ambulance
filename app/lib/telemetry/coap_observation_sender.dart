import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:coap/coap.dart';

import 'telemetry_queue.dart';

/// Unencrypted CoAP is available only for simulated data on a private network.
class CoapObservationSender implements ObservationSender {
  CoapObservationSender({required this.url, required this.token});
  final String url, token;
  final _clients = <CoapClient>{};
  bool _closed = false;

  @override
  Future<void> send(Map<String, Object?> observation) async {
    if (_closed) throw StateError('CoAP sender is closed.');
    final uri = Uri.tryParse(url);
    final address = uri == null ? null : InternetAddress.tryParse(uri.host);
    final bytes = address?.rawAddress;
    final privateAddress =
        address?.type == InternetAddressType.IPv4 &&
        bytes != null &&
        (bytes[0] == 10 ||
            bytes[0] == 127 ||
            (bytes[0] == 192 && bytes[1] == 168) ||
            (bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31));
    if (uri == null ||
        uri.scheme != 'coap' ||
        !privateAddress ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        (uri.path.isNotEmpty && uri.path != '/') ||
        token.isEmpty) {
      throw StateError(
        'Configure the demo CoAP URL with a private IPv4 address and token.',
      );
    }
    final source = observation['source'];
    if (source is! Map || source['simulated'] != true)
      throw StateError('Plain CoAP is limited to simulated readings.');
    final id = observation['readingId'];
    if (id is! String || id.isEmpty)
      throw const FormatException('Missing reading ID.');
    final client = CoapClient(uri);
    _clients.add(client);
    try {
      final response = await client
          .post(
            uri.replace(path: '/observations'),
            payload: jsonEncode({'token': token, 'observation': observation}),
            format: CoapMediaType.applicationJson,
            confirmable: true,
          )
          .timeout(const Duration(seconds: 12));
      if (response.statusCodeString == '4.09' ||
          response.statusCodeString == '4.00') {
        throw const TelemetryRejectedException(
          'CoAP rejected the observation.',
        );
      }
      if (!response.isSuccess)
        throw StateError(
          'CoAP endpoint unavailable or rejected the demo credential.',
        );
      final body = jsonDecode(response.payloadString);
      if (body is! Map ||
          body['accepted'] != true ||
          body['durable'] != true ||
          body['readingId'] != id) {
        throw const FormatException('CoAP did not confirm durable storage.');
      }
    } finally {
      _clients.remove(client);
      client.close();
    }
  }

  @override
  void close() {
    _closed = true;
    for (final client in _clients.toList()) {
      client.close();
    }
    _clients.clear();
  }
}
