import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:permission_handler/permission_handler.dart';

import 'gateway_view.dart';
import 'location/location_tracker.dart';
import 'location/location_upload.dart';
import 'trip/trip_controller.dart';
import 'telemetry/telemetry_queue.dart';
import 'telemetry/mqtt_observation_sender.dart';

final _healthService = Guid('1840');
final _liveObservations = Guid('2B8B');
final _controlPoint = Guid('2BF4');

const _heartRateCode = 0x0002481A;
const _spo2Code = 0x00024BB8;
const _temperatureCode = 0x00024A00;

void main() => runApp(const SmartAmbulanceApp());

class SmartAmbulanceApp extends StatelessWidget {
  const SmartAmbulanceApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Smart Ambulance',
    debugShowCheckedModeBanner: false,
    theme: gatewayTheme,
    home: const GatewayPage(),
  );
}

class GatewayPage extends StatefulWidget {
  const GatewayPage({super.key});

  @override
  State<GatewayPage> createState() => _GatewayPageState();
}

class _GatewayPageState extends State<GatewayPage> {
  final _devices = <ScanResult>[];
  final _events = <String>[];
  final _locationTracker = LocationTracker();
  final _tripController = TripController();
  final _telemetryQueue = TelemetryQueue(
    SqliteObservationStore(),
    const String.fromEnvironment('TELEMETRY_TRANSPORT', defaultValue: 'mqtt') == 'http'
      ? CloudObservationSender(baseUrl: const String.fromEnvironment('CLOUD_API_BASE_URL'), token: const String.fromEnvironment('TELEMETRY_INGEST_TOKEN'))
      : MqttObservationSender(url: const String.fromEnvironment('MQTT_URL'), username: const String.fromEnvironment('MQTT_USERNAME'), password: const String.fromEnvironment('MQTT_PASSWORD'), gatewayId: const String.fromEnvironment('MQTT_GATEWAY_ID')),
  );
  final _locationUpload = LocationUploadController(
    CloudLocationApi(
      baseUrl: const String.fromEnvironment('CLOUD_API_BASE_URL'),
    ),
  );
  StreamSubscription<List<ScanResult>>? _scanSubscription;
  StreamSubscription<BluetoothConnectionState>? _connectionSubscription;
  StreamSubscription<List<int>>? _observationsSubscription;
  StreamSubscription<List<int>>? _controlSubscription;

  BluetoothDevice? _device;
  BluetoothCharacteristic? _observations;
  BluetoothCharacteristic? _control;
  bool _scanning = false;
  bool _scanCompleted = false;
  bool _disconnecting = false;
  bool _controlPending = false;
  Timer? _controlFeedbackTimer;
  String? _selectedId;
  bool _connecting = false;
  bool _streaming = false;
  String _status = 'Ready to scan for Smart_Ambulance';
  int? _heartRate;
  int? _spo2;
  double? _temperature;
  bool _tripOperationPending = false;

  @override
  void initState() {
    super.initState();
    _locationTracker.addListener(_onLocationChanged);
    _tripController.addListener(_onTripChanged);
    _locationUpload.addListener(_onLocationUploadChanged);
    _telemetryQueue.addListener(_onTelemetryQueueChanged);
    unawaited(_telemetryQueue.initialize());
    unawaited(_restoreTrip());
    _scanSubscription = FlutterBluePlus.scanResults.listen((results) {
      if (!mounted) return;
      setState(() {
        _devices
          ..clear()
          ..addAll(results.where(_isHealthSensor));
      });
    });
  }

  @override
  void dispose() {
    _locationTracker
      ..removeListener(_onLocationChanged)
      ..dispose();
    _tripController
      ..removeListener(_onTripChanged)
      ..dispose();
    _locationUpload
      ..removeListener(_onLocationUploadChanged)
      ..dispose();
    _telemetryQueue
      ..removeListener(_onTelemetryQueueChanged)
      ..dispose();
    _controlFeedbackTimer?.cancel();
    _scanSubscription?.cancel();
    _connectionSubscription?.cancel();
    _observationsSubscription?.cancel();
    _controlSubscription?.cancel();
    _device?.disconnect();
    super.dispose();
  }

  bool _isHealthSensor(ScanResult result) =>
      result.advertisementData.serviceUuids.contains(_healthService) ||
      result.device.platformName == 'Smart_Ambulance';

  Future<bool> _requestPermissions() async {
    final statuses = await <Permission>[
      Permission.bluetoothScan,
      Permission.bluetoothConnect,
    ].request();
    final granted =
        statuses[Permission.bluetoothScan]?.isGranted == true &&
        statuses[Permission.bluetoothConnect]?.isGranted == true;
    if (!granted && mounted) {
      setState(() => _status = 'Bluetooth permission is required to scan.');
    }
    return granted;
  }

  void _onLocationChanged() {
    final location = _locationTracker.latest;
    if (location != null) _locationUpload.submit(location);
    if (mounted) setState(() {});
  }

  void _onTripChanged() {
    _locationUpload.setTrip(_tripController.activeTrip);
    final location = _locationTracker.latest;
    if (_tripController.isActive && location != null) {
      _locationUpload.submit(location);
    }
    if (mounted) setState(() {});
  }

  Future<void> _restoreTrip() async {
    _tripOperationPending = true;
    try {
      final saved = await _locationUpload.restore();
      if (!mounted || saved == null || saved.endPending) return;
      _tripController.restore(saved.trip);
      await _locationTracker.start();
    } catch (_) {
      if (mounted) setState(() => _status = 'Could not restore saved trip.');
    } finally { _tripOperationPending = false; }
  }

  void _onLocationUploadChanged() {
    if (mounted) setState(() {});
  }

  void _onTelemetryQueueChanged() { if (mounted) setState(() {}); }

  Future<void> _startTrip(TripConfiguration configuration) async {
    if (_tripOperationPending || _locationUpload.endPending) return;
    if (configuration.validationError != null) { _tripController.start(configuration); return; }
    _tripOperationPending = true;
    try {
      if (!await _locationUpload.startCloudTrip(configuration) || !mounted) return;
      if (!_tripController.start(configuration)) return;
      try { await _locationUpload.persistActiveTrip(_tripController.activeTrip!); } catch (_) {
        if (mounted) setState(() => _status = 'Could not save trip on this phone. The trip may not recover after restart.');
      }
      await _locationTracker.start();
    } finally { _tripOperationPending = false; }
  }

  Future<void> _endTrip() async {
    if (_tripOperationPending) return;
    _tripOperationPending = true;
    try {
      if (!await _locationUpload.endCloudTrip() || !mounted) return;
      _tripController.end();
      await _locationTracker.stop();
    } finally { _tripOperationPending = false; }
  }

  Future<void> _scan() async {
    if (_scanning || _connecting || _disconnecting) return;
    setState(() => _scanning = true);
    try {
      if (!await _requestPermissions()) return;
      // adapterStateNow begins as `unknown` until the Android plugin has read
      // the adapter. Await the stream's first value instead of misreporting it
      // as Bluetooth being off.
      final adapterState = await FlutterBluePlus.adapterState.first;
      if (!mounted) return;
      if (adapterState != BluetoothAdapterState.on) {
        setState(() => _status = _adapterStateMessage(adapterState));
        return;
      }
      await FlutterBluePlus.stopScan();
      if (!mounted) return;
      setState(() {
        _devices.clear();
        _scanCompleted = false;
        _scanning = true;
        _status = 'Scanning for Generic Health Sensor Service…';
      });
      await FlutterBluePlus.startScan(
        withServices: [_healthService],
        timeout: const Duration(seconds: 10),
      );
      // startScan completes when scanning starts; observe the actual scan end.
      await FlutterBluePlus.isScanning.firstWhere((active) => !active);
      if (mounted && !_connecting) {
        setState(() {
          _scanCompleted = true;
          _status = _devices.isEmpty
              ? 'No matching devices found. Keep your ESP32 nearby and powered on.'
              : 'Scan complete. Select your ESP32.';
        });
      }
    } catch (error) {
      if (mounted) setState(() => _status = 'Scan failed: $error');
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  String _adapterStateMessage(BluetoothAdapterState state) => switch (state) {
    BluetoothAdapterState.unauthorized =>
      'Nearby devices permission is not allowed. Enable it in App info.',
    BluetoothAdapterState.unavailable =>
      'Bluetooth is not available on this phone.',
    BluetoothAdapterState.turningOn =>
      'Bluetooth is turning on. Wait a moment and scan again.',
    BluetoothAdapterState.turningOff =>
      'Bluetooth is turning off. Turn it back on and scan again.',
    BluetoothAdapterState.off => 'Turn on Bluetooth, then scan again.',
    BluetoothAdapterState.unknown =>
      'Bluetooth is still initialising. Wait a moment and scan again.',
    BluetoothAdapterState.on => 'Bluetooth is ready.',
  };

  Future<void> _connect(ScanResult result) async {
    if (_connecting || _disconnecting) return;
    setState(() {
      _connecting = true;
      _selectedId = result.device.remoteId.str;
    });
    try {
      await FlutterBluePlus.stopScan();
      await _connectionSubscription?.cancel();
      await _observationsSubscription?.cancel();
      await _controlSubscription?.cancel();
      if (!mounted) return;
      setState(() {
        _connecting = true;
        _status = 'Connecting to ${result.device.platformName}…';
        _streaming = false;
        _observations = null;
        _control = null;
        _clearVitalReadings();
      });
      await result.device.connect(
        license: License.nonprofit,
        timeout: const Duration(seconds: 15),
      );
      _device = result.device;
      _connectionSubscription = _device!.connectionState.listen((state) {
        if (state == BluetoothConnectionState.disconnected && mounted) {
          setState(() {
            _controlFeedbackTimer?.cancel();
            _controlPending = false;
            _streaming = false;
            _observations = null;
            _control = null;
            _clearVitalReadings();
            _device = null;
            _status = 'Disconnected. You can scan again.';
          });
        }
      });
      await _pairBeforeTelemetry(result.device);
      await _discoverHealthService();
    } catch (error) {
      await _disconnectAfterConnectionFailure(result.device);
      if (mounted) setState(() => _status = 'Connection failed: $error');
    } finally {
      if (mounted) setState(() => _connecting = false);
    }
  }

  /// The ESP32 keeps its control point encrypted. Request the Android bond as
  /// soon as the user chooses the device, rather than waiting for Start
  /// telemetry to trigger Android's automatic pairing prompt.
  Future<void> _pairBeforeTelemetry(BluetoothDevice device) async {
    if (!Platform.isAndroid) return;
    if (mounted) {
      setState(() => _status = 'Pairing with ${device.platformName}…');
    }
    await device.createBond(timeout: 30);
  }

  Future<void> _disconnectAfterConnectionFailure(BluetoothDevice device) async {
    try {
      await device.disconnect();
    } catch (_) {
      // A failed connection may already be disconnected.
    }
    if (mounted) {
      setState(() {
        _controlFeedbackTimer?.cancel();
        _controlPending = false;
        _streaming = false;
        _observations = null;
        _control = null;
        _clearVitalReadings();
        _device = null;
      });
    }
  }

  Future<void> _discoverHealthService() async {
    final device = _device;
    if (device == null) return;
    setState(() => _status = 'Discovering GHSS characteristics…');
    final services = await device.discoverServices();
    BluetoothService? healthService;
    for (final service in services) {
      if (service.uuid == _healthService) healthService = service;
    }
    if (healthService == null) {
      setState(() => _status = 'GHSS (0x1840) was not found on this device.');
      return;
    }
    for (final characteristic in healthService.characteristics) {
      if (characteristic.uuid == _liveObservations) {
        _observations = characteristic;
      }
      if (characteristic.uuid == _controlPoint) _control = characteristic;
    }
    if (_observations == null || _control == null) {
      setState(() => _status = 'GHSS is missing required characteristics.');
      return;
    }
    _observationsSubscription = _observations!.lastValueStream.listen(
      _decodeObservation,
    );
    _controlSubscription = _control!.lastValueStream.listen(
      _handleControlResponse,
    );
    await _observations!.setNotifyValue(true);
    await _control!.setNotifyValue(true);
    if (mounted) {
      setState(() => _status = 'Connected and ready to start telemetry.');
      _addEvent('GHSS notifications and control indications enabled.');
    }
  }

  Future<void> _writeControl(int command) async {
    final control = _control;
    if (control == null || _controlPending || _disconnecting) return;
    setState(() => _controlPending = true);
    _controlFeedbackTimer?.cancel();
    _controlFeedbackTimer = Timer(const Duration(seconds: 10), () {
      if (!mounted || !_controlPending) return;
      setState(() {
        _controlPending = false;
        _status = 'No control acknowledgement received. You can retry.';
      });
    });
    try {
      await control.write([command], withoutResponse: false);
      if (mounted && _controlPending) {
        setState(
          () => _status = command == 0x01
              ? 'Start command sent; waiting for acknowledgement…'
              : 'Stop command sent; waiting for acknowledgement…',
        );
      }
    } catch (error) {
      _controlFeedbackTimer?.cancel();
      if (mounted) {
        setState(() {
          _controlPending = false;
          _status = 'Control command failed: $error';
        });
      }
    }
  }

  Future<void> _disconnect() async {
    final device = _device;
    if (device == null || _disconnecting) return;

    setState(() => _disconnecting = true);
    setState(() => _status = 'Disconnecting from Smart_Ambulance…');
    try {
      if (_streaming && _control != null) {
        try {
          await _control!.write([0x02], withoutResponse: false);
        } catch (_) {
          _addEvent(
            'Telemetry stop could not be acknowledged before disconnecting.',
          );
        }
      }
      await device.disconnect();
      if (mounted) {
        setState(() {
          _controlFeedbackTimer?.cancel();
          _controlPending = false;
          _streaming = false;
          _observations = null;
          _control = null;
          _clearVitalReadings();
          _device = null;
          _status = 'Disconnected. You can scan again.';
        });
      }
    } catch (error) {
      if (mounted) setState(() => _status = 'Disconnect failed: $error');
    } finally {
      if (mounted) setState(() => _disconnecting = false);
    }
  }

  void _handleControlResponse(List<int> value) {
    if (value.isEmpty || !mounted) return;
    _controlFeedbackTimer?.cancel();
    setState(() => _controlPending = false);
    if (value.first == 0x80) {
      setState(() {
        _streaming = !_streaming;
        _status = _streaming ? 'Telemetry streaming' : 'Telemetry stopped';
      });
      _addEvent(
        _streaming
            ? 'ESP32 accepted start command.'
            : 'ESP32 accepted stop command.',
      );
    } else {
      _addEvent('Control response: ${_hex(value)}');
    }
  }

  void _decodeObservation(List<int> frame) {
    if (frame.length < 16 || !mounted) return;
    final code = _uint32(frame, 6);
    final mantissa = _int24(frame, 12);
    final exponent = frame[15] > 127 ? frame[15] - 256 : frame[15];
    final value = mantissa * math.pow(10, exponent);
    final metric = switch (code) {
      _heartRateCode => ('heartRateBpm', 'bpm'),
      _spo2Code => ('spo2Percent', 'percent'),
      _temperatureCode => ('temperatureC', 'celsius'),
      _ => null,
    };
    if (metric == null || !value.isFinite) return;
    final trip = _tripController.activeTrip;
    final tripId = _locationUpload.activeTripId;
    final deviceId = _device?.remoteId.str;
    if (trip != null && tripId != null && deviceId != null) {
      _telemetryQueue.record(ambulanceId: trip.configuration.ambulanceId, tripId: tripId, deviceId: deviceId, metric: metric.$1, value: value.toDouble(), unit: metric.$2, observedAt: DateTime.now());
    }
    setState(() {
      if (code == _heartRateCode) {
        _heartRate = value.round();
      } else if (code == _spo2Code) {
        _spo2 = value.round();
      } else if (code == _temperatureCode) {
        _temperature = value.toDouble();
      } else {
        return;
      }
      _status = 'Telemetry streaming';
    });
  }

  void _clearVitalReadings() {
    _heartRate = null;
    _spo2 = null;
    _temperature = null;
  }

  int _uint32(List<int> data, int offset) =>
      data[offset] |
      (data[offset + 1] << 8) |
      (data[offset + 2] << 16) |
      (data[offset + 3] << 24);

  int _int24(List<int> data, int offset) {
    final value =
        data[offset] | (data[offset + 1] << 8) | (data[offset + 2] << 16);
    return value & 0x800000 == 0 ? value : value - 0x1000000;
  }

  String _hex(List<int> value) =>
      value.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join(' ');

  void _addEvent(String event) {
    if (!mounted) return;
    setState(() {
      _events.insert(0, event);
      if (_events.length > 5) _events.removeLast();
    });
  }

  @override
  Widget build(BuildContext context) => GatewayView(
    status: _status,
    connected: _device != null && _observations != null,
    scanning: _scanning,
    connecting: _connecting,
    disconnecting: _disconnecting,
    streaming: _streaming,
    controlPending: _controlPending,
    scanCompleted: _scanCompleted,
    deviceName: _device?.platformName,
    deviceId: _device?.remoteId.str,
    selectedId: _selectedId,
    heartRate: _heartRate,
    spo2: _spo2,
    temperature: _temperature,
    location: _locationTracker.latest,
    locationStatus: _locationTracker.status,
    locationTracking: _locationTracker.isTracking,
    locationUploadStatus: _locationUpload.status,
    locationUploading: _locationUpload.isUploading,
    telemetryUploadStatus: _telemetryQueue.status,
    routeEstimate: _locationUpload.route,
    events: _events,
    devices: [
      for (final result in _devices)
        GatewayDevice(
          name: result.device.platformName,
          id: result.device.remoteId.str,
          rssi: result.rssi,
          onConnect: () => _connect(result),
        ),
    ],
    onScan: _scan,
    onStart: () => _writeControl(0x01),
    onStop: () => _writeControl(0x02),
    onDisconnect: _disconnect,
    activeTrip: _tripController.activeTrip,
    tripStatus: _tripController.status,
    onStartTrip: _startTrip,
    onEndTrip: _endTrip,
  );
}
