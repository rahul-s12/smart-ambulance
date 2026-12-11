# Location and routing plan

## First milestone: phone location

The Flutter gateway collects phone location independently of BLE telemetry. The ambulance ID is configured at build time, and the operator selects its hospital before a trip. Android uses a location foreground service during tracking; operation after process termination or reboot is not guaranteed. The demo destination is General Hospital Yelahanka, using an approximate hospital location derived from the [published location code](https://www.practo.com/bangalore/hospital/general-hospital-yelahanka-yelahanka). Its ambulance entrance has not been verified and must be confirmed before real-world use. Starting a valid trip automatically starts tracking and requests Android location permission only then. Ending the trip stops tracking. The app reports disabled location services, denied permission, and missing GPS fixes to the operator.

The phone screen displays these fields and, while an active trip is running,
uploads them to the cloud location endpoint:

| Field | Meaning |
| --- | --- |
| `latitude` | WGS-84 latitude in decimal degrees. |
| `longitude` | WGS-84 longitude in decimal degrees. |
| `accuracyMeters` | Horizontal accuracy supplied by the phone. |
| `capturedAt` | Time at which the phone acquired the fix, separate from BLE observation time. |
| `speedMetersPerSecond` | Phone-reported speed when available. |

The app suppresses phone-reported speeds below 3 km/h and smooths faster
values for display. This prevents stationary GPS drift from being presented as
ambulance movement. The same stabilized speed value is uploaded when available.

## Implemented flow

```text
Phone GPS -> Flutter location service -> cloud location endpoint
                                      -> OSRM route to assigned hospital
                                      -> dashboard location, distance, ETA
```

The demo uses an in-app hospital catalog and destination coordinates. The destination should be the ambulance entrance, not a hospital-centre coordinate. The system will not search for a nearest hospital.

## Deployment note

The app receives its cloud URL through `CLOUD_API_BASE_URL`, for example
`flutter run --dart-define=CLOUD_API_BASE_URL=http://10.0.2.2:3000` for an
Android emulator. A real phone must use the server's LAN address instead of
`localhost`. The development Android manifest permits HTTP for this local
setup; production must use HTTPS and disable clear-text traffic.

## Next milestones

The latest pending location for an active trip is persisted across app restarts, and the dashboard displays location and route freshness and ETA. Remaining work includes dispatcher-assigned destinations, complete offline journey history if needed, and more robust recovery after process termination or reboot.

Location remains separate from sensor telemetry and app-generated demonstration readings.
