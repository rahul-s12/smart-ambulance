import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:smart_ambulance_app/location/location_tracker.dart';

class FakeLocationPlatform extends GeolocatorPlatform {
  final positions = StreamController<Position>.broadcast(sync: true);
  @override
  Future<bool> isLocationServiceEnabled() async => true;
  @override
  Future<LocationPermission> checkPermission() async =>
      LocationPermission.whileInUse;
  @override
  Stream<Position> getPositionStream({LocationSettings? locationSettings}) =>
      positions.stream;
}

Position fix(DateTime time, double latitude) => Position(
  latitude: latitude,
  longitude: 77,
  timestamp: time,
  accuracy: 8,
  altitude: 0,
  altitudeAccuracy: 0,
  heading: 0,
  headingAccuracy: 0,
  speed: 0,
  speedAccuracy: 0,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'new trip clears its previous fix and ignores cached older positions',
    () async {
      final original = GeolocatorPlatform.instance;
      final platform = FakeLocationPlatform();
      GeolocatorPlatform.instance = platform;
      final tracker = LocationTracker();
      try {
        final firstTrip = DateTime.utc(2026, 11, 20, 10);
        await tracker.start(notBefore: firstTrip);
        platform.positions.add(
          fix(firstTrip.add(const Duration(seconds: 5)), 13.0),
        );
        expect(tracker.latest?.latitude, 13.0);
        await tracker.stop();
        expect(tracker.latest, isNull);

        final secondTrip = firstTrip.add(const Duration(hours: 1));
        await tracker.start(notBefore: secondTrip);
        platform.positions.add(
          fix(firstTrip.add(const Duration(seconds: 5)), 13.0),
        );
        expect(tracker.latest, isNull);
        platform.positions.add(
          fix(secondTrip.add(const Duration(seconds: 1)), 13.1),
        );
        expect(tracker.latest?.latitude, 13.1);
        await tracker.stop();
      } finally {
        tracker.dispose();
        await platform.positions.close();
        GeolocatorPlatform.instance = original;
      }
    },
  );
}
