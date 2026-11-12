import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import 'trip_controller.dart';
import '../location/location_tracker.dart';

class SavedTrip {
  const SavedTrip(this.trip, this.tripId, this.endPending);
  final ActiveTrip trip;
  final String tripId;
  final bool endPending;
}

class TripStore {
  static const _key = 'active_trip_v1';
  static const _locationKey = 'pending_location_v1';
  Future<void> saveLocation(String tripId, AmbulanceLocation location) async {
    final prefs = await SharedPreferences.getInstance();
    final ok = await prefs.setString(_locationKey, jsonEncode({
      'tripId': tripId, 'latitude': location.latitude, 'longitude': location.longitude,
      'accuracyMeters': location.accuracyMeters, 'speedMetersPerSecond': location.speedMetersPerSecond,
      'capturedAt': location.capturedAt.toUtc().toIso8601String(),
    }));
    if (!ok) throw StateError('Could not save location');
  }

  Future<AmbulanceLocation?> loadLocation(String tripId) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_locationKey);
    if (raw == null) return null;
    final data = jsonDecode(raw) as Map<String, dynamic>;
    if (data['tripId'] != tripId) return null;
    return AmbulanceLocation(latitude: (data['latitude'] as num).toDouble(), longitude: (data['longitude'] as num).toDouble(), accuracyMeters: (data['accuracyMeters'] as num).toDouble(), speedMetersPerSecond: (data['speedMetersPerSecond'] as num?)?.toDouble(), capturedAt: DateTime.parse(data['capturedAt'] as String));
  }

  Future<void> clearLocation() async { final prefs = await SharedPreferences.getInstance(); if (!await prefs.remove(_locationKey)) throw StateError('Could not clear location'); }
  Future<void> save(SavedTrip saved) async {
    final destination = saved.trip.configuration.destination!;
    final prefs = await SharedPreferences.getInstance();
    final ok = await prefs.setString(_key, jsonEncode({
      'ambulanceId': saved.trip.configuration.ambulanceId,
      'destination': {'id': destination.id, 'name': destination.name, 'latitude': destination.latitude, 'longitude': destination.longitude},
      'startedAt': saved.trip.startedAt.toIso8601String(),
      'tripId': saved.tripId, 'endPending': saved.endPending,
    }));
    if (!ok) throw StateError('Could not save trip');
  }

  Future<SavedTrip?> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null) return null;
    final data = jsonDecode(raw) as Map<String, dynamic>;
    final destination = data['destination'] as Map<String, dynamic>;
    return SavedTrip(ActiveTrip(configuration: TripConfiguration(
      ambulanceId: data['ambulanceId'] as String,
      destination: HospitalDestination(id: destination['id'] as String, name: destination['name'] as String, latitude: (destination['latitude'] as num).toDouble(), longitude: (destination['longitude'] as num).toDouble()),
    ), startedAt: DateTime.parse(data['startedAt'] as String)), data['tripId'] as String, data['endPending'] as bool);
  }

  Future<void> clear() async { final prefs = await SharedPreferences.getInstance(); await prefs.remove(_key); }
}
