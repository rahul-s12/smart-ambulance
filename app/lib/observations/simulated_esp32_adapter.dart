import 'dart:math' as math;

import 'sensor_observation.dart';

/// Decodes this project's ESP32 frames. Their format does not identify source.
/// The configured mode must match the firmware installed on the device.
class Esp32ObservationAdapter implements SensorAdapter<List<int>> {
  const Esp32ObservationAdapter({required this.simulated});
  final bool? simulated;

  @override
  SensorObservation? decode(List<int> frame, {required DateTime receivedAt}) {
    if (simulated == null) return null;
    if (frame.length < 16 || frame.any((byte) => byte < 0 || byte > 255)) {
      return null;
    }
    final code =
        frame[6] | (frame[7] << 8) | (frame[8] << 16) | (frame[9] << 24);
    final raw = frame[12] | (frame[13] << 8) | (frame[14] << 16);
    final mantissa = raw & 0x800000 == 0 ? raw : raw - 0x1000000;
    final exponent = frame[15] > 127 ? frame[15] - 256 : frame[15];
    final value = mantissa * math.pow(10, exponent);
    final metric = switch (code) {
      0x0002481A => ('heartRateBpm', 'bpm'),
      0x00024BB8 => ('spo2Percent', 'percent'),
      0x00024A00 => ('temperatureC', 'celsius'),
      _ => null,
    };
    if (metric == null || !value.isFinite) return null;
    return SensorObservation(
      metric: metric.$1,
      value: value.toDouble(),
      unit: metric.$2,
      observedAt: receivedAt,
      simulated: simulated!,
    );
  }
}
