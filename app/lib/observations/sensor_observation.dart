/// A reading produced by a specific sensor adapter. The timestamp is supplied
/// by the adapter; it is not necessarily the device's acquisition time.
class SensorObservation {
  const SensorObservation({
    required this.metric,
    required this.value,
    required this.unit,
    required this.observedAt,
    required this.simulated,
  });

  final String metric;
  final double value;
  final String unit;
  final DateTime observedAt;
  final bool simulated;
}

/// An adapter translates its own input into the gateway's observation format.
abstract interface class SensorAdapter<T> {
  SensorObservation? decode(T input, {required DateTime receivedAt});
}
