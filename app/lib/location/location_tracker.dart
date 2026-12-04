import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:permission_handler/permission_handler.dart';

import 'speed_filter.dart';

/// A phone position captured for ambulance-trip tracking.
///
/// It deliberately keeps the location timestamp separate from BLE observation
/// time. Uploading and route calculation will be added in a later milestone.
class AmbulanceLocation {
  const AmbulanceLocation({
    required this.latitude,
    required this.longitude,
    required this.accuracyMeters,
    required this.capturedAt,
    this.speedMetersPerSecond,
  });

  factory AmbulanceLocation.fromPosition(
    Position position, {
    double? speedMetersPerSecond,
  }) => AmbulanceLocation(
    latitude: position.latitude,
    longitude: position.longitude,
    accuracyMeters: position.accuracy,
    capturedAt: position.timestamp,
    speedMetersPerSecond: speedMetersPerSecond,
  );

  final double latitude;
  final double longitude;
  final double accuracyMeters;
  final DateTime capturedAt;
  final double? speedMetersPerSecond;
}

/// Tracks location during a trip, including while the Android app is in the background.
class LocationTracker extends ChangeNotifier {
  StreamSubscription<Position>? _positionSubscription;
  final _speedFilter = SpeedFilter();
  DateTime? _notBefore;

  AmbulanceLocation? latest;
  String status = 'Location tracking is off.';

  bool get isTracking => _positionSubscription != null;

  Future<void> start({required DateTime notBefore}) async {
    if (isTracking) return;
    _notBefore = notBefore;
    latest = null;
    _speedFilter.reset();

    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        status = 'Turn on Location in phone settings to start tracking.';
        notifyListeners();
        return;
      }

      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied) {
        status = 'Location permission was not granted.';
        notifyListeners();
        return;
      }
      if (permission == LocationPermission.deniedForever) {
        status = 'Location permission is blocked. Enable it in App info.';
        notifyListeners();
        return;
      }

      if (Platform.isAndroid) {
        // On Android 13+ the user may deny notifications; Android still runs
        // the service but shows it in the system's active-apps view instead.
        await Permission.notification.request();
      }
      final LocationSettings settings = Platform.isAndroid
          ? AndroidSettings(
              accuracy: LocationAccuracy.high,
              distanceFilter: 10,
              foregroundNotificationConfig: const ForegroundNotificationConfig(
                notificationTitle: 'Smart Ambulance trip active',
                notificationText:
                    'Location tracking is running during your trip.',
                notificationChannelName: 'Active trip',
                enableWakeLock: true,
                setOngoing: true,
              ),
            )
          : const LocationSettings(
              accuracy: LocationAccuracy.high,
              distanceFilter: 10,
            );
      status = 'Finding your location…';
      notifyListeners();
      _positionSubscription = Geolocator.getPositionStream(
        locationSettings: settings,
      ).listen(_setPosition, onError: _setError, cancelOnError: true);
    } catch (_) {
      status = 'Could not get location. Check Location and app permission.';
      notifyListeners();
    }
  }

  Future<void> stop() async {
    await _positionSubscription?.cancel();
    _positionSubscription = null;
    _notBefore = null;
    latest = null;
    _speedFilter.reset();
    status = 'Location tracking is off.';
    notifyListeners();
  }

  void _setPosition(Position position) {
    final notBefore = _notBefore;
    if (notBefore == null || position.timestamp.isBefore(notBefore)) return;
    latest = AmbulanceLocation.fromPosition(
      position,
      speedMetersPerSecond: _speedFilter.filter(position.speed),
    );
    status = 'Location tracking';
    notifyListeners();
  }

  void _setError(Object _) {
    status = 'Location updates stopped. Check Location and app permission.';
    _positionSubscription = null;
    notifyListeners();
  }

  @override
  void dispose() {
    _positionSubscription?.cancel();
    super.dispose();
  }
}
