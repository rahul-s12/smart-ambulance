import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../trip/trip_controller.dart';
import '../trip/trip_store.dart';
import 'location_tracker.dart';

class RouteEstimate {
  const RouteEstimate({
    required this.distanceMeters,
    required this.durationSeconds,
    required this.eta,
  });

  final int distanceMeters;
  final int durationSeconds;
  final DateTime eta;
}

class LocationUploadResult {
  const LocationUploadResult({this.route});

  final RouteEstimate? route;
}

abstract interface class LocationApi {
  Future<String> startTrip(String ambulanceId);
  Future<void> endTrip(String ambulanceId, String tripId);
  Future<bool> isTripEnded(String ambulanceId, String tripId);
  Future<LocationUploadResult> upload({
    required AmbulanceLocation location,
    required ActiveTrip trip,
    required String tripId,
  });
}

/// Sends live phone locations to the cloud endpoint implemented in `cloud/`.
class CloudLocationApi implements LocationApi {
  CloudLocationApi({required this.baseUrl, this.gatewayToken = '', HttpClient? httpClient})
    : _httpClient = httpClient ?? HttpClient();

  final String baseUrl;
  final String gatewayToken;
  final HttpClient _httpClient;

  bool get isConfigured => baseUrl.trim().isNotEmpty;

  void _authorize(HttpClientRequest request) {
    if (gatewayToken.isNotEmpty) {
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $gatewayToken');
    }
  }

  Future<Map<String, dynamic>> _post(String ambulanceId, String path, Map<String, dynamic> body) async {
    if (!isConfigured) throw StateError('Cloud API URL is not configured.');
    final root = baseUrl.trim().replaceFirst(RegExp(r'/+$'), '');
    final uri = Uri.parse('$root/api/ambulances/${Uri.encodeComponent(ambulanceId.trim())}/$path');
    final request = await _httpClient.postUrl(uri).timeout(const Duration(seconds: 10));
    _authorize(request);
    request.headers.contentType = ContentType.json;
    request.write(jsonEncode(body));
    final response = await request.close().timeout(const Duration(seconds: 10));
    final text = await utf8.decoder.bind(response).join().timeout(const Duration(seconds: 10));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw HttpException('Cloud request failed: HTTP ${response.statusCode}', uri: uri);
    }
    return jsonDecode(text) as Map<String, dynamic>;
  }

  @override
  Future<String> startTrip(String ambulanceId) async {
    final body = await _post(ambulanceId, 'trip/start', {});
    final id = (body['trip'] as Map)['tripId'];
    if (id is! String || id.isEmpty) throw const FormatException('Missing trip ID');
    return id;
  }

  @override
  Future<void> endTrip(String ambulanceId, String tripId) async {
    await _post(ambulanceId, 'trip/end', {'tripId': tripId});
  }

  @override
  Future<bool> isTripEnded(String ambulanceId, String tripId) async {
    final root = baseUrl.trim().replaceFirst(RegExp(r'/+$'), '');
    final uri = Uri.parse('$root/api/ambulances/${Uri.encodeComponent(ambulanceId.trim())}/location');
    final request = await _httpClient.getUrl(uri).timeout(const Duration(seconds: 10));
    _authorize(request);
    final response = await request.close().timeout(const Duration(seconds: 10));
    final text = await utf8.decoder.bind(response).join().timeout(const Duration(seconds: 10));
    if (response.statusCode != 200) throw HttpException('Cloud status unavailable', uri: uri);
    final trip = (jsonDecode(text) as Map)['trip'];
    return trip is Map && trip['tripId'] == tripId && trip['status'] == 'ended';
  }

  @override
  Future<LocationUploadResult> upload({
    required AmbulanceLocation location,
    required ActiveTrip trip,
    required String tripId,
  }) async {
    if (!isConfigured) {
      throw StateError(
        'Cloud upload is not configured. Set CLOUD_API_BASE_URL when running the app.',
      );
    }
    final destination = trip.configuration.destination;
    if (destination == null) throw StateError('The active trip has no destination.');
    final root = baseUrl.trim().replaceFirst(RegExp(r'/+$'), '');
    final uri = Uri.parse(
      '$root/api/ambulances/${Uri.encodeComponent(trip.configuration.ambulanceId.trim())}/location',
    );
    final request = await _httpClient.postUrl(uri).timeout(const Duration(seconds: 10));
    _authorize(request);
    request.headers.contentType = ContentType.json;
    request.write(jsonEncode({
      'tripId': tripId,
      'latitude': location.latitude,
      'longitude': location.longitude,
      'accuracyMeters': location.accuracyMeters,
      if (location.speedMetersPerSecond != null)
        'speedMetersPerSecond': location.speedMetersPerSecond,
      'capturedAt': location.capturedAt.toUtc().toIso8601String(),
      'destination': {
        'hospitalName': destination.name,
        'latitude': destination.latitude,
        'longitude': destination.longitude,
      },
    }));
    final response = await request.close().timeout(const Duration(seconds: 10));
    final body = await utf8.decoder.bind(response).join().timeout(const Duration(seconds: 10));
    final decoded = body.isEmpty ? <String, dynamic>{} : jsonDecode(body);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final errors = decoded is Map ? decoded['errors'] : null;
      final message = errors is List ? errors.join(' ') : 'HTTP ${response.statusCode}';
      throw HttpException('Location upload was rejected: $message', uri: uri);
    }
    final locationBody = (decoded as Map)['location'];
    final route = locationBody is Map ? locationBody['route'] : null;
    if (route is! Map) return const LocationUploadResult();
    final distance = route['distanceMeters'];
    final duration = route['durationSeconds'];
    final eta = route['eta'];
    if (distance is! num || duration is! num || eta is! String) {
      return const LocationUploadResult();
    }
    return LocationUploadResult(
      route: RouteEstimate(
        distanceMeters: distance.round(),
        durationSeconds: duration.round(),
        eta: DateTime.parse(eta).toLocal(),
      ),
    );
  }
}

/// Keeps one in-flight request and sends the newest GPS fix afterwards.
class LocationUploadController extends ChangeNotifier {
  LocationUploadController(this._api, {TripStore? store}) : _store = store ?? TripStore();

  final LocationApi _api;
  final TripStore _store;
  ActiveTrip? _trip;
  AmbulanceLocation? _queuedLocation;
  bool _uploading = false;
  Future<void>? _draining;
  String? _tripId;
  bool _closing = false;
  bool _disposed = false;
  bool _endPending = false;
  Timer? _retryTimer;
  Timer? _locationRetryTimer;
  Future<void> _locationWrites = Future.value();
  String status = 'Start a trip to upload GPS location.';
  DateTime? lastUploadedAt;
  RouteEstimate? route;

  bool get isUploading => _uploading;
  bool get endPending => _endPending;
  String? get activeTripId => _endPending || _closing ? null : _tripId;

  Future<SavedTrip?> restore() async {
    final saved = await _store.load();
    if (saved == null) return null;
    _trip = saved.trip; _tripId = saved.tripId; _endPending = saved.endPending;
    status = _endPending ? 'Trip ended locally. Waiting for cloud confirmation.' : 'Trip restored. Waiting for a GPS fix.';
    if (_endPending) {
      _scheduleRetry();
    } else {
      _queuedLocation = await _store.loadLocation(saved.tripId);
      if (_queuedLocation != null) _scheduleLocationRetry();
    }
    notifyListeners();
    return saved;
  }

  Future<void> persistActiveTrip(ActiveTrip trip) async {
    await _store.save(SavedTrip(trip, _tripId!, false));
  }

  void _scheduleRetry() {
    _retryTimer?.cancel();
    _retryTimer = Timer(const Duration(seconds: 15), () { if (!_disposed && _endPending) unawaited(endCloudTrip()); });
  }

  void _scheduleLocationRetry() {
    _locationRetryTimer?.cancel();
    _locationRetryTimer = Timer(const Duration(seconds: 15), () {
      if (!_disposed && !_endPending && !_closing && !_uploading && _queuedLocation != null) _draining = _drain();
    });
  }

  Future<void> _writeLocation(Future<void> Function() action) {
    final write = _locationWrites.then((_) => action());
    _locationWrites = write.catchError((Object _) {});
    return write;
  }

  Future<bool> startCloudTrip(TripConfiguration configuration) async {
    try {
      status = 'Starting trip in cloud…';
      notifyListeners();
      _tripId = await _api.startTrip(configuration.ambulanceId);
      return true;
    } catch (_) {
      status = 'Could not start trip in cloud. Check connection and try again.';
      notifyListeners();
      return false;
    }
  }

  Future<bool> endCloudTrip() async {
    final trip = _trip;
    final id = _tripId;
    if (trip == null || id == null) return false;
    if (_closing) return false;
    _closing = true;
    _queuedLocation = null;
    _locationRetryTimer?.cancel();
    try { await _store.save(SavedTrip(trip, id, true)); } catch (_) {
      _closing = false;
      status = 'Could not save trip end on this phone. Try again.';
      if (!_disposed) notifyListeners();
      return false;
    }
    _endPending = true;
    try { await _writeLocation(_store.clearLocation); } catch (_) {
      status = 'Trip ended locally. Could not clear the saved location.';
    }
    status = 'Trip ended locally. Waiting for cloud confirmation.';
    notifyListeners();
    await _draining;
    try {
      try { await _api.endTrip(trip.configuration.ambulanceId, id); } catch (_) {
        if (!await _api.isTripEnded(trip.configuration.ambulanceId, id)) rethrow;
      }
      await _store.clear();
      _tripId = null;
      _endPending = false;
      _retryTimer?.cancel();
      status = 'Trip ended and confirmed by cloud.';
      return true;
    } catch (_) {
      status = 'Trip ended locally. Waiting for cloud confirmation.';
      _scheduleRetry();
      return true;
    } finally {
      _closing = false;
      if (!_disposed) notifyListeners();
    }
  }

  void setTrip(ActiveTrip? trip) {
    if (trip == null && _endPending) { route = null; return; }
    if (identical(trip, _trip)) return;
    _trip = trip;
    _queuedLocation = null;
    route = null;
    status = trip == null
        ? 'Start a trip to upload GPS location.'
        : 'Waiting for a GPS fix to upload.';
    notifyListeners();
  }

  void submit(AmbulanceLocation location) {
    if (_trip == null || _tripId == null || _closing || _endPending) return;
    if (_queuedLocation != null && location.capturedAt.isBefore(_queuedLocation!.capturedAt)) return;
    _queuedLocation = location;
    final tripId = _tripId!;
    unawaited(_writeLocation(() => _store.saveLocation(tripId, location)).catchError((Object _) {
      if (!_disposed) { status = 'Could not save location on this phone; retrying.'; notifyListeners(); }
    }));
    if (!_uploading) _draining = _drain();
  }

  Future<void> _drain() async {
    _uploading = true;
    notifyListeners();
    while (!_disposed && _queuedLocation != null && _trip != null) {
      final location = _queuedLocation!;
      final trip = _trip!;
      final tripId = _tripId!;
      status = 'Uploading location…';
      notifyListeners();
      try {
        await _writeLocation(() => _store.saveLocation(tripId, location));
        if (_disposed || _closing || _endPending || _trip != trip) break;
        final result = await _api.upload(location: location, trip: trip, tripId: tripId);
        if (_trip != trip) continue;
        if (identical(_queuedLocation, location)) {
          await _writeLocation(_store.clearLocation);
          if (identical(_queuedLocation, location)) _queuedLocation = null;
        }
        route = result.route;
        lastUploadedAt = DateTime.now();
        status = result.route == null
            ? 'Location uploaded. Route ETA is unavailable.'
            : 'Location uploaded. Route ETA updated.';
      } catch (_) {
        if (!_disposed && _trip == trip && !_endPending && !_closing) {
          status = 'Location upload pending. Retrying while the app is open.';
          _scheduleLocationRetry();
        }
        break;
      }
      if (!_disposed) notifyListeners();
    }
    _uploading = false;
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() { _disposed = true; _retryTimer?.cancel(); _locationRetryTimer?.cancel(); super.dispose(); }
}
