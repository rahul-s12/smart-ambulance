import 'dart:convert';
import 'dart:io';
import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_ambulance_app/telemetry/telemetry_queue.dart';
import 'package:smart_ambulance_app/observations/sensor_observation.dart';

class MemoryStore implements ObservationStore {
  final items = <Map<String, Object?>>[];
  @override
  Future<void> add(Map<String, Object?> observation) async => items.add(observation);
  @override
  Future<Map<String, Object?>?> first() async => items.isEmpty ? null : items.first;
  @override
  Future<List<Map<String, Object?>>> batch(int limit, {Set<String> exclude = const {}}) async { final available = items.where((item) => !exclude.contains(item['readingId'])).toList(); return available.isEmpty || limit <= 0 ? [] : [available.first, ...available.skip(1).toList().reversed.take(limit - 1)]; }
  @override
  Future<void> remove(String id) async => items.removeWhere((item) => item['readingId'] == id);
  @override
  Future<int> count() async => items.length;
}

class Sender implements ObservationSender {
  bool offline = false;
  final received = <Map<String, Object?>>[];
  @override
  void close() {}
  @override
  Future<void> send(Map<String, Object?> observation) async {
    if (offline) throw Exception('offline');
    received.add(observation);
  }
}

class GatedSender implements ObservationSender {
  final sent = <String>[];
  final gate = Completer<void>();
  @override
  Future<void> send(Map<String, Object?> observation) async {
    sent.add(observation['readingId'] as String);
    await gate.future;
  }
  @override
  void close() {}
}

class IndividuallyGatedSender implements ObservationSender {
  final sent = <String>[];
  final gates = <String, Completer<void>>{};
  @override
  Future<void> send(Map<String, Object?> observation) async {
    final id = observation['readingId'] as String;
    sent.add(id);
    await (gates[id] = Completer<void>()).future;
  }
  @override
  void close() {}
}

void main() {
  test('app demo readings retain a separate simulated source', () async {
    final store = MemoryStore();
    final queue = TelemetryQueue(store, Sender()..offline = true);
    await queue.initialize();
    queue.record(ambulanceId: 'AMB-1', tripId: 'trip-1', deviceId: 'app-demo', appDemo: true, reading: SensorObservation(metric: 'heartRateBpm', value: 120, unit: 'bpm', observedAt: DateTime.now(), simulated: true));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(store.items.single['source'], {'type': 'app-demo', 'simulated': true});
    queue.dispose();
  });
  test('preserves adapter source metadata and timestamp in queued payload', () async {
    final store = MemoryStore();
    final sender = Sender()..offline = true;
    final queue = TelemetryQueue(store, sender);
    await queue.initialize();
    final timestamp = DateTime.utc(2026, 11, 18, 12, 30);
    queue.record(ambulanceId: 'AMB-1', tripId: 'trip-1', deviceId: 'esp', reading: SensorObservation(metric: 'heartRateBpm', value: 78, unit: 'bpm', observedAt: timestamp, simulated: true));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final payload = store.items.single;
    expect(payload['metric'], 'heartRateBpm');
    expect(payload['observedAt'], timestamp.toIso8601String());
    expect(payload['source'], {'type': 'ble', 'simulated': true});
    queue.dispose();
  });
  test('a slow acknowledgement does not block newer readings', () async {
    final store = MemoryStore();
    for (var i = 0; i < 10; i++) { await store.add({'readingId': '$i'}); }
    final sender = IndividuallyGatedSender();
    final queue = TelemetryQueue(store, sender);
    await queue.initialize();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await store.add({'readingId': '10'});
    sender.gates['9']!.complete();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(sender.sent, contains('10'));
    expect(store.items.any((item) => item['readingId'] == '0'), isTrue);
    queue.dispose();
    for (final gate in sender.gates.values) { if (!gate.isCompleted) gate.complete(); }
  });
  test('cloud sender requires matching durable acknowledgement', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    var calls = 0;
    server.listen((request) async {
      expect(request.headers.value(HttpHeaders.authorizationHeader), 'Bearer test-token');
      final body = jsonDecode(await utf8.decoder.bind(request).join()) as Map;
      request.response.headers.contentType = ContentType.json;
      request.response.write(jsonEncode({'accepted': true, 'durable': calls++ > 0, 'readingId': body['readingId']}));
      await request.response.close();
    });
    final sender = CloudObservationSender(baseUrl: 'http://127.0.0.1:${server.port}', token: 'test-token');
    final reading = <String, Object?>{'readingId': 'abc'};
    await expectLater(sender.send(reading), throwsFormatException);
    await sender.send(reading);
    await server.close(force: true);
  });

  test('offline observation survives queue restart and keeps its original identity', () async {
    final store = MemoryStore();
    final sender = Sender()..offline = true;
    final queue = TelemetryQueue(store, sender);
    await queue.initialize();
    queue.record(ambulanceId: 'AMB-1', tripId: 'trip-1', deviceId: 'device-1', reading: SensorObservation(metric: 'heartRateBpm', value: 78, unit: 'bpm', observedAt: DateTime.utc(2026, 11, 12), simulated: true));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(store.items, hasLength(1));
    final original = Map<String, Object?>.from(store.items.single);
    expect((original['source'] as Map)['simulated'], isTrue);
    queue.dispose();

    sender.offline = false;
    final restarted = TelemetryQueue(store, sender);
    await restarted.initialize();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(sender.received.single, original);
    expect(store.items, isEmpty);
    restarted.dispose();
  });

  test('backlog sends six concurrently, prioritizing recent and oldest records', () async {
    final store = MemoryStore();
    for (var i = 0; i < 10; i++) { await store.add({'readingId': '$i'}); }
    final sender = GatedSender();
    final queue = TelemetryQueue(store, sender);
    await queue.initialize();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(sender.sent, ['0', '9', '8', '7', '6', '5']);
    expect(store.items, hasLength(10));
    sender.gate.complete();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(store.items, isEmpty);
    queue.dispose();
  });
}
