import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:smart_ambulance_app/telemetry/coap_observation_sender.dart';

void main() {
  test('CoAP sender transmits the reading and requires a matching durable response', () async {
    final socket = await RawDatagramSocket.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    var received = 0;
    final done = Completer<void>();
    socket.listen((event) {
      if (event != RawSocketEvent.read) return;
      final packet = socket.receive();
      if (packet == null) return;
      final request = packet.data;
      final tokenLength = request[0] & 0x0f;
      final marker = request.lastIndexOf(0xff);
      final body = jsonDecode(utf8.decode(request.sublist(marker + 1))) as Map;
      expect(body['token'], 'demo-token');
      expect(body['observation']['readingId'], 'reading-1');
      received++;
      final payload = utf8.encode(
        jsonEncode({
          'accepted': true,
          'durable': received != 2,
          'readingId': received == 3 ? 'wrong-id' : 'reading-1',
        }),
      );
      socket.send(
        [
          0x60 | tokenLength,
          65,
          request[2],
          request[3],
          ...request.sublist(4, 4 + tokenLength),
          0xff,
          ...payload,
        ],
        packet.address,
        packet.port,
      );
      if (received == 3) done.complete();
    });
    final sender = CoapObservationSender(
      url: 'coap://127.0.0.1:${socket.port}',
      token: 'demo-token',
    );
    final item = <String, Object?>{
      'readingId': 'reading-1',
      'source': {'simulated': true},
    };
    try {
      await sender.send(item);
      await expectLater(sender.send(item), throwsFormatException);
      await expectLater(sender.send(item), throwsFormatException);
      await done.future.timeout(const Duration(seconds: 2));
    } finally {
      sender.close();
      socket.close();
    }
  });

  test('rejects non-simulated readings and public endpoints', () async {
    final public = CoapObservationSender(
      url: 'coap://8.8.8.8',
      token: 'demo-token',
    );
    await expectLater(
      public.send({
        'readingId': 'x',
        'source': {'simulated': true},
      }),
      throwsStateError,
    );
    final private = CoapObservationSender(
      url: 'coap://127.0.0.1',
      token: 'demo-token',
    );
    await expectLater(
      private.send({
        'readingId': 'x',
        'source': {'simulated': false},
      }),
      throwsStateError,
    );
    public.close();
    private.close();
  });
}
