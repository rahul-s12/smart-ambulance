import 'package:flutter_test/flutter_test.dart';
import 'package:smart_ambulance_app/observations/simulated_esp32_adapter.dart';

List<int> frame(int code, int mantissa, int exponent) {
  final bytes = List<int>.filled(16, 0);
  for (var i = 0; i < 4; i++) {
    bytes[6 + i] = (code >> (8 * i)) & 0xff;
  }
  for (var i = 0; i < 3; i++) {
    bytes[12 + i] = (mantissa >> (8 * i)) & 0xff;
  }
  bytes[15] = exponent & 0xff;
  return bytes;
}

void main() {
  const adapter = Esp32ObservationAdapter(simulated: true);
  final receivedAt = DateTime.utc(2026, 11, 18, 12);
  test(
    'decodes the demo firmware metrics and marks their source simulated',
    () {
      for (final (code, mantissa, exponent, metric, unit, value) in [
        (0x0002481A, 78, 0, 'heartRateBpm', 'bpm', 78.0),
        (0x00024BB8, 98, 0, 'spo2Percent', 'percent', 98.0),
        (0x00024A00, 3670, -2, 'temperatureC', 'celsius', 36.7),
      ]) {
        final result = adapter.decode(
          frame(code, mantissa, exponent),
          receivedAt: receivedAt,
        )!;
        expect(result.metric, metric);
        expect(result.unit, unit);
        expect(result.value, closeTo(value, 0.00001));
        expect(result.simulated, isTrue);
        expect(result.observedAt, receivedAt);
      }
    },
  );
  test('rejects invalid and unknown frames', () {
    expect(adapter.decode([0], receivedAt: receivedAt), isNull);
    expect(adapter.decode(frame(0, 1, 0), receivedAt: receivedAt), isNull);
    final invalid = frame(0x0002481A, 1, 0)..[0] = 256;
    expect(adapter.decode(invalid, receivedAt: receivedAt), isNull);
  });
  test('real firmware mode marks readings as non-simulated', () {
    const real = Esp32ObservationAdapter(simulated: false);
    expect(real.decode(frame(0x0002481A, 78, 0), receivedAt: receivedAt)!.simulated, isFalse);
  });
  test('unconfigured firmware mode does not decode or label readings', () {
    const unknown = Esp32ObservationAdapter(simulated: null);
    expect(unknown.decode(frame(0x0002481A, 78, 0), receivedAt: receivedAt), isNull);
  });
}
