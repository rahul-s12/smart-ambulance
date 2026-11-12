import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_ambulance_app/location/location_tracker.dart';
import 'package:smart_ambulance_app/location/location_upload.dart';
import 'package:smart_ambulance_app/trip/trip_controller.dart';

class _FakeLocationApi implements LocationApi {
  var calls = 0;
  var ends = 0;
  bool offline = false;
  AmbulanceLocation? uploadedLocation;

  @override
  Future<String> startTrip(String ambulanceId) async => 'trip-1';

  @override
  Future<void> endTrip(String ambulanceId, String tripId) async {
    if (offline) throw Exception('offline');
    expect(tripId, 'trip-1');
    ends++;
  }

  @override
  Future<bool> isTripEnded(String ambulanceId, String tripId) async {
    if (offline) throw Exception('offline');
    return false;
  }

  @override
  Future<LocationUploadResult> upload({
    required AmbulanceLocation location,
    required ActiveTrip trip,
    required String tripId,
  }) async {
    expect(tripId, 'trip-1');
    calls++;
    if (offline) throw Exception('offline');
    uploadedLocation = location;
    return LocationUploadResult(
      route: RouteEstimate(
        distanceMeters: 1200,
        durationSeconds: 300,
        eta: DateTime(2026, 11, 7, 12, 5),
      ),
    );
  }
}

void main() {
  final trip = ActiveTrip(
    configuration: TripConfiguration(
      ambulanceId: 'AMB-001',
      destination: demoHospitalDestinations.first,
    ),
    startedAt: DateTime(2026, 11, 7, 12),
  );
  final location = AmbulanceLocation(
    latitude: 19.076,
    longitude: 72.8777,
    accuracyMeters: 6,
    capturedAt: DateTime(2026, 11, 7, 12),
  );

  test('uploads only while a trip is active and retains the route estimate', () async {
    SharedPreferences.setMockInitialValues({});
    final api = _FakeLocationApi();
    final controller = LocationUploadController(api);
    controller.submit(location);
    await Future<void>.delayed(Duration.zero);
    expect(api.calls, 0);

    expect(await controller.startCloudTrip(trip.configuration), isTrue);
    controller.setTrip(trip);
    controller.submit(location);
    await Future<void>.delayed(Duration.zero);
    expect(api.calls, 1);
    expect(controller.route!.durationSeconds, 300);
    expect(controller.status, 'Location uploaded. Route ETA updated.');
    expect(await controller.endCloudTrip(), isTrue);
    expect(api.ends, 1);
  });

  test('pending offline end survives restart and can be confirmed later', () async {
    SharedPreferences.setMockInitialValues({});
    final api = _FakeLocationApi();
    final first = LocationUploadController(api);
    await first.startCloudTrip(trip.configuration);
    first.setTrip(trip);
    await first.persistActiveTrip(trip);
    api.offline = true;
    expect(await first.endCloudTrip(), isTrue);
    expect(first.endPending, isTrue);
    first.dispose();

    final restored = LocationUploadController(api);
    final saved = await restored.restore();
    expect(saved?.tripId, 'trip-1');
    expect(saved?.endPending, isTrue);
    api.offline = false;
    expect(await restored.endCloudTrip(), isTrue);
    expect(restored.endPending, isFalse);
    expect(api.ends, 1);
    restored.dispose();
    final afterConfirmation = LocationUploadController(api);
    expect(await afterConfirmation.restore(), isNull);
    afterConfirmation.dispose();
  });

  test('latest unsent GPS fix survives restart and retains capture time', () async {
    SharedPreferences.setMockInitialValues({});
    final api = _FakeLocationApi()..offline = true;
    final first = LocationUploadController(api);
    await first.startCloudTrip(trip.configuration);
    first.setTrip(trip);
    await first.persistActiveTrip(trip);
    first.submit(location);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final newer = AmbulanceLocation(latitude: 20, longitude: 73, accuracyMeters: 4, capturedAt: location.capturedAt.add(const Duration(seconds: 5)));
    first.submit(newer);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    first.dispose();

    api.offline = false;
    final restored = LocationUploadController(api);
    final saved = await restored.restore();
    expect(saved?.tripId, 'trip-1');
    restored.setTrip(saved!.trip);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    // A new fix also triggers retry without waiting for the timer.
    restored.submit(newer);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(api.uploadedLocation?.latitude, 20);
    expect(api.uploadedLocation?.capturedAt.toUtc(), newer.capturedAt.toUtc());
    restored.dispose();
  });
}
