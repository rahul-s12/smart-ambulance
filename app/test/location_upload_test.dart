import 'dart:convert';
import 'dart:io';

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

  test('sends gateway credential on trip, GPS, and end-recovery requests', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final seen = <String>[];
    server.listen((request) async {
      seen.add('${request.method} ${request.uri.path}');
      request.response.headers.contentType = ContentType.json;
      if (request.headers.value(HttpHeaders.authorizationHeader) != 'Bearer test-gateway-secret') {
        request.response.statusCode = 401;
        request.response.write('{}');
      } else if (request.uri.path.endsWith('/trip/start')) {
        request.response.write(jsonEncode({'trip': {'tripId': 'trip-1'}}));
      } else if (request.method == 'GET') {
        request.response.write(jsonEncode({'trip': {'tripId': 'trip-1', 'status': 'ended'}}));
      } else {
        request.response.write('{}');
      }
      await request.response.close();
    });
    final client = HttpClient();
    final api = CloudLocationApi(baseUrl: 'http://127.0.0.1:${server.port}', gatewayToken: 'test-gateway-secret', httpClient: client);
    try {
      expect(await api.startTrip('AMB-001'), 'trip-1');
      await api.upload(location: location, trip: trip, tripId: 'trip-1');
      await api.endTrip('AMB-001', 'trip-1');
      expect(await api.isTripEnded('AMB-001', 'trip-1'), isTrue);
      expect(seen, ['POST /api/ambulances/AMB-001/trip/start', 'POST /api/ambulances/AMB-001/location', 'POST /api/ambulances/AMB-001/trip/end', 'GET /api/ambulances/AMB-001/location']);
      final missing = CloudLocationApi(baseUrl: 'http://127.0.0.1:${server.port}', httpClient: client);
      await expectLater(missing.startTrip('AMB-001'), throwsA(isA<HttpException>()));
    } finally {
      client.close(force: true);
      await server.close(force: true);
    }
  });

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
