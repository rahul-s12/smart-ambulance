import 'package:flutter/foundation.dart';

/// A hospital's preconfigured routing destination.
///
/// These records deliberately hold the routing coordinates outside the driver
/// form. The cloud assignment service will replace the local list later.
class HospitalDestination {
  const HospitalDestination({
    required this.id,
    required this.name,
    required this.latitude,
    required this.longitude,
  });

  final String id;
  final String name;
  final double latitude;
  final double longitude;
}

/// Temporary destinations for the on-device demonstration.
///
/// Production destinations must come from the hospital/dispatcher assignment,
/// rather than this catalog.
const demoHospitalDestinations = <HospitalDestination>[
  HospitalDestination(
    id: 'general-hospital-yelahanka',
    name: 'General Hospital Yelahanka (demo)',
    // Approximate hospital location from the published plus code 3HXW+RG4.
    // The ambulance entrance has not been verified; use for demonstration only.
    latitude: 13.09951,
    longitude: 77.59633,
  ),
];

/// The fixed destination assigned to an ambulance for one journey.
class TripConfiguration {
  const TripConfiguration({
    required this.ambulanceId,
    required this.destination,
  });

  final String ambulanceId;
  final HospitalDestination? destination;

  String get hospitalName => destination?.name ?? '';
  double? get latitude => destination?.latitude;
  double? get longitude => destination?.longitude;

  String? get validationError {
    if (ambulanceId.trim().isEmpty) return 'Enter an ambulance ID.';
    if (destination == null) return 'Select the assigned hospital.';
    return null;
  }
}

/// A locally active ambulance trip. Cloud persistence comes in the next stage.
class ActiveTrip {
  const ActiveTrip({required this.configuration, required this.startedAt});

  final TripConfiguration configuration;
  final DateTime startedAt;
}

class TripController extends ChangeNotifier {
  ActiveTrip? activeTrip;
  String status = 'No active trip. Configure the assigned hospital to begin.';

  bool get isActive => activeTrip != null;

  void restore(ActiveTrip trip) { activeTrip = trip; status = 'Trip restored. Destination: ${trip.configuration.hospitalName}.'; notifyListeners(); }

  bool start(TripConfiguration configuration) {
    final error = configuration.validationError;
    if (error != null) {
      status = error;
      notifyListeners();
      return false;
    }

    activeTrip = ActiveTrip(
      configuration: configuration,
      startedAt: DateTime.now(),
    );
    status = 'Trip active. Destination: ${configuration.hospitalName.trim()}.';
    notifyListeners();
    return true;
  }

  void end() {
    activeTrip = null;
    status = 'Trip ended.';
    notifyListeners();
  }
}
