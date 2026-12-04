# Smart Ambulance

Smart Ambulance is a prototype for collecting patient-related telemetry in an ambulance and making it available to a hospital before arrival. The system connects ESP32 firmware, a Flutter phone application, cloud processing, and a hospital web dashboard.

The initial version uses commonly available sensors and generated scenarios to simulate medical telemetry. Simulated values must be clearly identified; they are demonstration data, not clinical measurements or validated medical predictions.

## System flow

1. The ESP32 demonstration firmware generates simulated observations and sends them over BLE using the Generic Health Sensor Service.
2. The phone connects over BLE, associates observations with the active trip, tracks GPS and persists telemetry for upload.
3. The app uses MQTT as its primary telemetry transport. An explicitly enabled, unencrypted CoAP fallback is available only for isolated demonstrations with simulated data; both need a network path. Offline readings remain queued.
4. The cloud validates and stores observations in MongoDB, returns durable acknowledgements and sends live updates to the dashboard. It uses OSRM for route estimates when configured.
5. The dashboard displays observations, freshness, trip location and ETA; ending a trip clears its live view. Alerts and predictions are not implemented.

See [the block diagram](block-diagram.png) for the project architecture.

## Repository structure and responsibilities

```text
smart-ambulance/
|-- app/                 Flutter phone application and telemetry gateway
|   |-- .gitkeep
|   `-- README.md
|-- cloud/               Telemetry ingestion, storage, processing, and APIs
|   |-- .gitkeep
|   `-- README.md
|-- dashboard/           Hospital web dashboard
|   |-- .gitkeep
|   `-- README.md
|-- docs/                Project requirements, interfaces, and setup documentation
|   |-- .gitkeep
|   `-- README.md
|-- esp32/               ESP-IDF simulated observations and BLE
|   |-- .gitkeep
|   `-- README.md
|-- references/          External sources, datasheets, and research references
|   |-- .gitkeep
|   `-- README.md
|-- block-diagram.png    Architecture reference
`-- README.md            Project overview and repository guide
```

Each component has its own setup instructions. The current implementation uses Flutter, ESP-IDF, Node.js, MongoDB, EMQX and optional OSRM.

## Getting started

1. Set up and flash the ESP32 according to [esp32/README.md](esp32/README.md).
2. Configure MongoDB, EMQX, optional OSRM and API credentials in the ignored `cloud/.env`; start the backend as described in [cloud/README.md](cloud/README.md).
3. Configure the dashboard credential and start the local dashboard using [dashboard/README.md](dashboard/README.md).
4. Build and run the phone app using the cloud URL, gateway token and phone MQTT credentials in [app/README.md](app/README.md). The CoAP demo needs additional opt-in configuration on both ends.
5. Connect the device, start a trip and verify telemetry, location, ETA and trip end. Run the test checklist below before a presentation.

## Verification checklist

- Run `npm test` in `cloud` and `dashboard`, and `flutter test --no-pub` in `app` after installing dependencies.
- On the phone, confirm BLE connection and that the dashboard shows simulated readings and location for an active trip.
- With the demo CoAP receiver enabled on a trusted isolated network, interrupt MQTT delivery and verify CoAP fallback and subsequent return to MQTT.
- Disconnect the phone's network while retaining BLE; restore it and verify the queue drains without older readings replacing new ones.
- Lock the phone and verify updates continue; reopen it and end the trip, then verify the dashboard clears.

The app currently relies on its Android process remaining alive for background work; force-stop, process termination and reboot recovery are not guaranteed. The hospital destination is approximate demo data. API tokens are shared demo credentials; local HTTP and demo CoAP are not encrypted. Do not use real patient data in this prototype.

## Component boundaries

| Folder | Owns |
| --- | --- |
| [esp32](esp32/README.md) | Simulated observations and BLE GATT publication; physical sensors and OLED are planned |
| [app](app/README.md) | Standard-GATT BLE reception, session association, GPS enrichment, persistent upload queue, MQTT/CoAP selection, phone status display |
| [cloud](cloud/README.md) | Message validation, deduplication, durable storage, processing, application acknowledgments, client updates |
| [dashboard](dashboard/README.md) | Hospital-facing trip views, readings, trends, location, and freshness indicators; alerts are planned |
| [docs](docs/README.md) | Team-authored requirements, interface agreements, setup instructions, and verification procedures |
| [references](references/README.md) | Supporting external material and its source information |

## Shared working rules

- Preserve reading identity across BLE reception, upload retries, and transport fallback.
- Keep acquisition timing separate from phone and server receipt times.
- Record units and simulation origin; measurement-quality metadata is planned. Do not substitute zero for missing data.
- Keep future local acquisition and OLED output independent of cloud availability.
- Keep credentials and real patient data out of the repository. Use synthetic examples for development.
- Update the relevant README when setup, responsibilities, or interfaces change.
