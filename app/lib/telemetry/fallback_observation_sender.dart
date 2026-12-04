import 'telemetry_queue.dart';

/// Explicitly enabled demo fallback. Never sends non-simulated observations
/// over the unencrypted CoAP transport.
class FallbackObservationSender implements ObservationSender {
  FallbackObservationSender(
    this.primary,
    this.fallback, {
    DateTime Function()? clock,
    this.probeInterval = const Duration(seconds: 30),
    this.onTransportChanged,
  }) : _clock = clock ?? DateTime.now;
  final ObservationSender primary, fallback;
  final DateTime Function() _clock;
  final Duration probeInterval;
  final void Function(String)? onTransportChanged;
  DateTime? _nextProbe;
  String? _active;

  void _setActive(String transport) {
    if (_active != transport) {
      _active = transport;
      onTransportChanged?.call(transport);
    }
  }

  @override
  Future<void> send(Map<String, Object?> observation) async {
    if (_nextProbe == null || !_clock().isBefore(_nextProbe!)) {
      try {
        await primary.send(observation);
        _nextProbe = null;
        _setActive('MQTT');
        return;
      } on TelemetryRejectedException {
        rethrow;
      } catch (_) {
        _nextProbe = _clock().add(probeInterval);
      }
    }
    final source = observation['source'];
    if (source is! Map || source['simulated'] != true) {
      throw StateError(
        'Insecure CoAP fallback is limited to simulated readings.',
      );
    }
    await fallback.send(observation);
    _setActive('CoAP demo');
  }

  @override
  void close() {
    primary.close();
    fallback.close();
  }
}
