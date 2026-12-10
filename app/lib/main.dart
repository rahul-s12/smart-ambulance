import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:permission_handler/permission_handler.dart';

import 'gateway_view.dart';
import 'app_theme.dart';
import 'ble/connection_flow.dart';
import 'observations/simulated_esp32_adapter.dart';
import 'observations/sensor_observation.dart';
import 'location/location_tracker.dart';
import 'location/location_upload.dart';
import 'trip/trip_controller.dart';
import 'telemetry/telemetry_queue.dart';
import 'telemetry/mqtt_observation_sender.dart';
import 'telemetry/coap_observation_sender.dart';
import 'telemetry/fallback_observation_sender.dart';

final _healthService = Guid('1840');
final _liveObservations = Guid('2B8B');
final _controlPoint = Guid('2BF4');
const _sensorMode = String.fromEnvironment('ESP32_SENSOR_MODE');

ObservationSender _createObservationSender() {
  if (const String.fromEnvironment(
        'TELEMETRY_TRANSPORT',
        defaultValue: 'mqtt',
      ) ==
      'http') {
    return CloudObservationSender(
      baseUrl: const String.fromEnvironment('CLOUD_API_BASE_URL'),
      token: const String.fromEnvironment('TELEMETRY_INGEST_TOKEN'),
    );
  }
  final mqtt = MqttObservationSender(
    url: const String.fromEnvironment('MQTT_URL'),
    username: const String.fromEnvironment('MQTT_USERNAME'),
    password: const String.fromEnvironment('MQTT_PASSWORD'),
    gatewayId: const String.fromEnvironment('MQTT_GATEWAY_ID'),
  );
  if (!const bool.fromEnvironment('COAP_DEMO_INSECURE')) return mqtt;
  return FallbackObservationSender(
    mqtt,
    CoapObservationSender(
      url: const String.fromEnvironment('COAP_URL'),
      token: const String.fromEnvironment('COAP_INGEST_TOKEN'),
    ),
    onTransportChanged: (transport) =>
        debugPrint('Telemetry transport: $transport'),
  );
}

void main() => runApp(const SmartAmbulanceApp());

class SmartAmbulanceApp extends StatefulWidget {
  const SmartAmbulanceApp({super.key});
  @override
  State<SmartAmbulanceApp> createState() => _SmartAmbulanceAppState();
}

class _SmartAmbulanceAppState extends State<SmartAmbulanceApp> {
  final _appearance = ThemePreference();
  @override
  void initState() {
    super.initState();
    unawaited(_appearance.load());
  }

  @override
  void dispose() {
    _appearance.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _appearance,
    builder: (context, _) => MaterialApp(
      title: 'Smart Ambulance',
      debugShowCheckedModeBanner: false,
      theme: ambulanceTheme(Brightness.light),
      darkTheme: ambulanceTheme(Brightness.dark),
      themeMode: _appearance.mode,
      home: GatewayPage(
        themeMode: _appearance.mode,
        onThemeChanged: _appearance.select,
      ),
    ),
  );
}

class GatewayPage extends StatefulWidget {
  const GatewayPage({
    super.key,
    this.themeMode = ThemeMode.system,
    this.onThemeChanged,
  });
  final ThemeMode themeMode;
  final ValueChanged<ThemeMode>? onThemeChanged;

  @override
  State<GatewayPage> createState() => _GatewayPageState();
}

class _GatewayPageState extends State<GatewayPage> with WidgetsBindingObserver {
  final _devices = <ScanResult>[];
  final _sensorAdapter = const Esp32ObservationAdapter(
    simulated: _sensorMode == 'real' ? false : _sensorMode == 'simulated' ? true : null,
  );
  final _locationTracker = LocationTracker();
  final _tripController = TripController();
  final _telemetryQueue = TelemetryQueue(
    SqliteObservationStore(),
    _createObservationSender(),
  );
  final _locationUpload = LocationUploadController(
    CloudLocationApi(
      baseUrl: const String.fromEnvironment('CLOUD_API_BASE_URL'),
      gatewayToken: const String.fromEnvironment('GATEWAY_API_TOKEN'),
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
  Timer? _telemetryRetryTimer;
  Timer? _demoTimer;
  Timer? _demoStopTimer;
  DateTime? _demoPressedAt;
  DateTime? _lastObservationAt;
  int? _pendingCommand;
  bool _healthReady = false;
  bool get _receivingTelemetry =>
      _tripController.isActive &&
      _healthReady &&
      _lastObservationAt != null &&
      DateTime.now().difference(_lastObservationAt!) <
          const Duration(seconds: 15);

  void _ensureTripTelemetry() {
    if (!mounted || !_tripController.isActive) return;
    setState(() {}); // Refresh freshness even when notifications stop.
    if (!_healthReady ||
        _connecting ||
        _disconnecting ||
        _controlPending ||
        _receivingTelemetry) {
      return;
    }
    unawaited(_writeControl(0x01));
  }

  String? _selectedId;
  bool _connecting = false;
  bool _streaming = false;
  String _status = 'Ready to scan for Smart_Ambulance';
  bool _tripOperationPending = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _locationTracker.addListener(_onLocationChanged);
    _tripController.addListener(_onTripChanged);
    _locationUpload.addListener(_onLocationUploadChanged);
    _telemetryQueue.addListener(_onTelemetryQueueChanged);
    unawaited(_telemetryQueue.initialize());
    unawaited(_restoreTrip());
    _telemetryRetryTimer = Timer.periodic(
      const Duration(seconds: 5),
      (_) => _ensureTripTelemetry(),
    );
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
    WidgetsBinding.instance.removeObserver(this);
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
    _telemetryRetryTimer?.cancel();
    _demoTimer?.cancel();
    _demoStopTimer?.cancel();
    _controlFeedbackTimer?.cancel();
    _scanSubscription?.cancel();
    _connectionSubscription?.cancel();
    _observationsSubscription?.cancel();
    _controlSubscription?.cancel();
    _device?.disconnect();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && _demoTimer != null) _stopDemo();
  }

  bool _isHealthSensor(ScanResult result) =>
      result.advertisementData.serviceUuids.contains(_healthService) ||
      result.advertisementData.advName == 'Smart_Ambulance' ||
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
    final trip = _tripController.activeTrip;
    if (trip != null &&
        location != null &&
        !location.capturedAt.isBefore(trip.startedAt)) {
      _locationUpload.submit(location);
    }
    if (mounted) setState(() {});
  }

  void _onTripChanged() {
    _locationUpload.setTrip(_tripController.activeTrip);
    if (mounted) setState(() {});
  }

  Future<void> _restoreTrip() async {
    setState(() => _tripOperationPending = true);
    try {
      final saved = await _locationUpload.restore();
      if (!mounted || saved == null || saved.endPending) return;
      _tripController.restore(saved.trip);
      _ensureTripTelemetry();
      await _locationTracker.start(notBefore: saved.trip.startedAt);
    } catch (_) {
      if (mounted) setState(() => _status = 'Could not restore saved trip.');
    } finally {
      if (mounted) setState(() => _tripOperationPending = false);
    }
  }

  void _onLocationUploadChanged() {
    if (mounted) setState(() {});
  }

  void _onTelemetryQueueChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _startTrip(TripConfiguration configuration) async {
    if (_tripOperationPending ||
        _locationUpload.endPending ||
        !_healthReady ||
        _connecting) {
      return;
    }
    if (configuration.validationError != null) {
      _tripController.start(configuration);
      return;
    }
    setState(() => _tripOperationPending = true);
    try {
      if (!await _locationUpload.startCloudTrip(configuration) || !mounted) {
        return;
      }
      if (!_tripController.start(configuration)) return;
      try {
        await _locationUpload.persistActiveTrip(_tripController.activeTrip!);
      } catch (_) {
        if (mounted) {
          setState(
            () => _status = 'Could not save trip on this phone. The trip may not recover after restart.',
          );
        }
      }
      _ensureTripTelemetry();
      await _locationTracker.start(
        notBefore: _tripController.activeTrip!.startedAt,
      );
    } finally {
      if (mounted) setState(() => _tripOperationPending = false);
    }
  }

  Future<void> _endTrip() async {
    if (_tripOperationPending) return;
    _stopDemo();
    setState(() => _tripOperationPending = true);
    try {
      if (!await _locationUpload.endCloudTrip() || !mounted) return;
      _tripController.end();
      _lastObservationAt = null;
      _controlFeedbackTimer?.cancel();
      _controlPending = false;
      _pendingCommand = null;
      if (_healthReady) await _writeControl(0x02);
      await _locationTracker.stop();
    } finally {
      if (mounted) setState(() => _tripOperationPending = false);
    }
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
      await FlutterBluePlus.startScan(timeout: const Duration(seconds: 10));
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
        _resetTelemetryState();
      });
      await connectWithTransientRetry(
        connect: () async {
          await result.device.connect(
            license: License.nonprofit,
            timeout: const Duration(seconds: 15),
            mtu: null,
          );
          if (!mounted) {
            await result.device.disconnect();
            return;
          }
          _device = result.device;
          _connectionSubscription = _device!.connectionState.listen((state) {
            if (state == BluetoothConnectionState.disconnected && mounted) {
              setState(() {
                _controlFeedbackTimer?.cancel();
                _controlPending = false;
                _streaming = false;
                _observations = null;
                _control = null;
                _resetTelemetryState();
                _device = null;
                _status = 'Disconnected. You can scan again.';
              });
            }
          });
          await _pairBeforeTelemetry(result.device);
          await _discoverHealthService();
        },
        disconnect: () async {
          await _connectionSubscription?.cancel();
          await _observationsSubscription?.cancel();
          await _controlSubscription?.cancel();
          await _disconnectAfterConnectionFailure(result.device);
        },
        canRetry: () => mounted,
        onRetry: () {
          if (mounted) {
            setState(() => _status = 'Connection interrupted. Retrying once…');
          }
        },
      );
    } catch (error) {
      await _disconnectAfterConnectionFailure(result.device);
      if (mounted) setState(() => _status = 'Connection failed: $error');
    } finally {
      if (mounted) {
        setState(() => _connecting = false);
        _ensureTripTelemetry();
      }
    }
  }

  /// The ESP32 keeps its control point encrypted. Request the Android bond as
  /// soon as the user chooses the device, rather than waiting for Start
  /// telemetry to trigger Android's automatic pairing prompt.
  Future<void> _pairBeforeTelemetry(BluetoothDevice device) async {
    if (!Platform.isAndroid) return;
    await ensureAndroidBond(
      currentState: () =>
          device.bondState.first.timeout(const Duration(seconds: 10)),
      waitForBonding: () => device.bondState
          .firstWhere((state) => state != BluetoothBondState.bonding)
          .timeout(const Duration(seconds: 60)),
      createBond: () => device.createBond(timeout: 60),
      onPairing: () {
        if (mounted) {
          setState(() => _status = 'Pairing with ${device.platformName}…');
        }
      },
    );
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
        _resetTelemetryState();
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
      throw StateError('Health service was not found on this device.');
    }
    for (final characteristic in healthService.characteristics) {
      if (characteristic.uuid == _liveObservations) {
        _observations = characteristic;
      }
      if (characteristic.uuid == _controlPoint) _control = characteristic;
    }
    if (_observations == null || _control == null) {
      throw StateError('Health service is missing required characteristics.');
    }
    _observationsSubscription = _observations!.lastValueStream.listen(
      _decodeObservation,
    );
    _controlSubscription = _control!.lastValueStream.listen(
      _handleControlResponse,
    );
    await _observations!.setNotifyValue(true);
    await _control!.setNotifyValue(true);
    if (mounted && _device == device && device.isConnected) {
      setState(() {
        _healthReady = true;
        _status = 'Device connected.';
      });
    }
  }

  Future<void> _writeControl(int command) async {
    final control = _control;
    if (control == null || _controlPending || _disconnecting) return;
    setState(() {
      _controlPending = true;
      _pendingCommand = command;
    });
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
          // Disconnect still proceeds when the sensor cannot acknowledge stop.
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
          _resetTelemetryState();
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
    if (value.isEmpty || !mounted || !_controlPending) return;
    final command = _pendingCommand;
    _controlFeedbackTimer?.cancel();
    setState(() {
      _controlPending = false;
      _pendingCommand = null;
      if (value.first == 0x80) {
        _streaming = command == 0x01 && _tripController.isActive;
      }
    });
  }

  void _decodeObservation(List<int> frame) {
    if (frame.length < 16 ||
        !mounted ||
        !_tripController.isActive ||
        !_healthReady) {
      return;
    }
    if (_sensorAdapter.simulated == null) {
      setState(() => _status = 'Could not upload sensor readings. Set ESP32_SENSOR_MODE to real or simulated.');
      return;
    }
    final reading = _sensorAdapter.decode(frame, receivedAt: DateTime.now());
    if (reading == null) return;
    if (_demoTimer != null) {
      setState(() => _lastObservationAt = DateTime.now());
      return;
    }
    final trip = _tripController.activeTrip;
    final tripId = _locationUpload.activeTripId;
    final deviceId = _device?.remoteId.str;
    if (trip != null && tripId != null && deviceId != null) {
      _telemetryQueue.record(
        ambulanceId: trip.configuration.ambulanceId,
        tripId: tripId,
        deviceId: deviceId,
        reading: reading,
      );
    }
    setState(() {
      _lastObservationAt = DateTime.now();
      _streaming = true;
      _status = 'Telemetry streaming';
    });
  }

  void _resetTelemetryState() {
    _healthReady = false;
    _lastObservationAt = null;
    _pendingCommand = null;
  }

  void _startDemo() {
    if (!_tripController.isActive || _tripOperationPending || _demoTimer != null) return;
    _demoPressedAt = DateTime.now();
    void emit() {
      final trip = _tripController.activeTrip;
      final tripId = _locationUpload.activeTripId;
      if (trip == null || tripId == null) { _stopDemo(); return; }
      final now = DateTime.now();
      for (final item in [('heartRateBpm', 120.0, 'bpm'), ('spo2Percent', 85.0, 'percent'), ('temperatureC', 40.0, 'celsius')]) {
        _telemetryQueue.record(ambulanceId: trip.configuration.ambulanceId, tripId: tripId, deviceId: 'app-demo', appDemo: true, reading: SensorObservation(metric: item.$1, value: item.$2, unit: item.$3, observedAt: now, simulated: true));
      }
    }
    _demoTimer = Timer.periodic(const Duration(seconds: 1), (_) => emit());
    emit();
    if (mounted) setState(() {});
  }

  void _releaseDemo() {
    final pressed = _demoPressedAt;
    if (pressed == null || _demoTimer == null) return;
    if (DateTime.now().difference(pressed) >= const Duration(milliseconds: 500)) {
      _stopDemo();
    } else {
      _demoStopTimer?.cancel();
      _demoStopTimer = Timer(const Duration(seconds: 10), _stopDemo);
    }
  }

  void _stopDemo() {
    _demoTimer?.cancel();
    _demoStopTimer?.cancel();
    _demoTimer = null;
    _demoStopTimer = null;
    _demoPressedAt = null;
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) => GatewayView(
    status: _status,
    connected: _healthReady,
    themeMode: widget.themeMode,
    onThemeChanged: widget.onThemeChanged,
    tripBusy: _tripOperationPending || _locationUpload.endPending,
    telemetryReceiving: _receivingTelemetry,
    onDemoPress: const bool.fromEnvironment('ENABLE_APP_DEMO') && _sensorAdapter.simulated != null ? _startDemo : null,
    onDemoRelease: _releaseDemo,
    onDemoCancel: _stopDemo,
    demoActive: _demoTimer != null,
    sensorSourceWarning: _sensorAdapter.simulated == null
        ? 'Sensor uploads are disabled. Configure ESP32_SENSOR_MODE as real or simulated.'
        : null,
    onRetryLocation: () {
      final trip = _tripController.activeTrip;
      if (trip != null) _locationTracker.start(notBefore: trip.startedAt);
    },
    scanning: _scanning,
    connecting: _connecting,
    disconnecting: _disconnecting,
    scanCompleted: _scanCompleted,
    selectedId: _selectedId,
    location: _locationTracker.latest,
    locationStatus: _locationTracker.status,
    locationTracking: _locationTracker.isTracking,
    locationUploadStatus: _locationUpload.status,
    telemetryUploadStatus: _telemetryQueue.status,
    routeEstimate: _locationUpload.route,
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
    onDisconnect: _disconnect,
    activeTrip: _tripController.activeTrip,
    tripStatus: _tripController.status,
    onStartTrip: _startTrip,
    onEndTrip: _endTrip,
  );
}
