import 'package:flutter_test/flutter_test.dart';
import 'package:smart_ambulance_app/telemetry/fallback_observation_sender.dart';
import 'package:smart_ambulance_app/telemetry/telemetry_queue.dart';

class FakeSender implements ObservationSender {
  Object? error;
  final sent = <Map<String, Object?>>[];
  @override
  Future<void> send(Map<String, Object?> observation) async {
    sent.add(observation);
    if (error != null) throw error!;
  }

  @override
  void close() {}
}

void main() {
  test('uses fallback on failure and returns to MQTT after probe', () async {
    var now = DateTime.utc(2026);
    final primary = FakeSender()..error = StateError('offline');
    final fallback = FakeSender();
    final sender = FallbackObservationSender(
      primary,
      fallback,
      clock: () => now,
    );
    final item = <String, Object?>{
      'readingId': 'same-id',
      'source': {'type': 'ble', 'simulated': true},
    };
    await sender.send(item);
    await sender.send(item);
    expect(primary.sent.length, 1);
    expect(fallback.sent, [item, item]);
    now = now.add(const Duration(seconds: 31));
    primary.error = null;
    await sender.send(item);
    expect(primary.sent.length, 2);
    expect(fallback.sent.length, 2);
  });

  test('never downgrades rejected or non-simulated observations', () async {
    final primary = FakeSender()
      ..error = const TelemetryRejectedException('bad data');
    final fallback = FakeSender();
    final sender = FallbackObservationSender(primary, fallback);
    await expectLater(
      sender.send({
        'source': {'simulated': true},
      }),
      throwsA(isA<TelemetryRejectedException>()),
    );
    primary.error = StateError('offline');
    await expectLater(
      sender.send({
        'source': {'simulated': false},
      }),
      throwsStateError,
    );
    expect(fallback.sent, isEmpty);
  });
}
