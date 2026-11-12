# Cloud Processing

This is the MongoDB-backed backend for the hospital dashboard. It receives individual ESP32 BLE observations through the phone and receives GPS locations with optional OSRM ETA. The cloud no longer generates simulated vitals. The current ESP32 firmware itself generates simulated vitals, which remain labelled accordingly.

## Responsibilities

- Accept authenticated telemetry through MQTT and the planned CoAP fallback using the same logical processing path.
- Validate schema versions, identifiers, timestamps, units, quality, and simulation metadata.
- Deduplicate readings across retries and transports, and persist accepted data.
- Confirm application-level acceptance after durable storage and return defined rejection reasons for invalid messages.
- Keep historical replay separate from the latest reading so delayed uploads do not replace newer state.
- Apply configurable demonstration rules and deliver results to the phone and dashboard.
- Support later prediction and ETA work once targets, datasets, destinations, and calculation methods are defined.

Training and evaluation code may be placed in this existing folder when that work begins. Keep its execution and dependencies distinct from the running ingestion path; a model is not required for the first telemetry milestone.

## Run locally

1. Run `npm install` in this folder.
2. Copy `.env.example` to `.env` and add your own `MONGODB_URI`.
3. Run `npm start`.

The service starts at `http://localhost:3000` unless `PORT` is changed. If Atlas is unavailable, it runs in `memory-fallback` mode and retries MongoDB every 15 seconds. The `/health` response reports `storage: "memory-fallback"`; GPS/trip fallback is not durable and device observations cannot be accepted or read until MongoDB reconnects.

If Node reports `querySrv ECONNREFUSED` while using a `mongodb+srv://` URI, set `MONGODB_DNS_SERVER=1.1.1.1` in `.env`. This bypasses a local DNS resolver that rejects the Atlas SRV lookup; it does not route database traffic through Cloudflare.

The backend defaults to IPv4 (`MONGODB_IP_FAMILY=4`) because recent Node releases can otherwise prefer IPv6. Set it explicitly in your existing `.env` if it is not already present.

## Test endpoints

| Endpoint | Purpose |
| --- | --- |
| `GET /health` | Reports backend and storage status. |
| `GET /api/ambulances` | Lists ambulances with a trip record and their trip status. |
| `GET /api/ambulances/{id}/observations?limit=30` | Returns recent ESP32 observations for the active trip, newest observed time first. Returns an empty list if no trip is active. |
| `GET /api/stream` | Server-sent `device-observation`, `location`, and `trip` events. |

The former `/api/telemetry`, `/latest`, and `/readings` simulator endpoints have been retired. Old `telemetry_readings` data is left in MongoDB but is not exposed as device observations.

## BLE device observation ingestion

The separate `POST /api/device-observations` endpoint is a foundation for the phone gateway. It is disabled unless `TELEMETRY_INGEST_TOKEN` is configured. Send the token in `Authorization: Bearer <token>`. Use a long, randomly generated secret and HTTPS in deployment; the single shared token is a development integration mechanism, not per-device identity or authorization. The existing GPS/trip and dashboard endpoints are not protected by this token.

Send one JSON record per BLE observation, using a stable `readingId` on retries:

```json
{
  "schemaVersion": 1,
  "readingId": "unique-observation-id",
  "ambulanceId": "AMB-001",
  "tripId": "cloud-trip-id",
  "deviceId": "device-identifier",
  "observedAt": "2026-11-12T10:00:00.000Z",
  "metric": "heartRateBpm",
  "value": 78,
  "unit": "bpm",
  "source": { "type": "ble", "simulated": true }
}
```

Supported metric/unit pairs are `heartRateBpm`/`bpm`, `spo2Percent`/`percent`, and `temperatureC`/`celsius`. `observedAt` is the phone's UTC reception time, not the ESP32 uptime; `tripId` and `deviceId` are supplied by the gateway and are not verified against an authoritative registry. The current ESP32 firmware generates simulated values, so its gateway must set `simulated: true`. This flag is provided by the client and is not independently verified.

`201` confirms MongoDB stored a new observation. Repeating the same ID and data returns `200` with `duplicate: true`; reusing an ID with different content returns `409`. A `503` means no durable acknowledgement was issued and the client must retain and retry the observation. This endpoint never accepts into the memory fallback. Only newly accepted observations belonging to the current active trip generate `device-observation` events. Dashboard clients must also check the event's trip ID and timestamp; a delayed offline replay may be older than an already displayed reading.

## Mobile location and ETA

The mobile app should send a GPS update while an active trip is running:

First call `POST /api/ambulances/{ambulanceId}/trip/start` and retain the returned `trip.tripId`. Include that ID in every location update, then call `POST /api/ambulances/{ambulanceId}/trip/end` with `{ "tripId": "..." }` when the trip ends. A new trip ID replaces the previous active trip. Old or ended trip IDs are rejected. The location GET response includes `trip` and returns `location: null` unless the current trip is active. Existing historical locations without a trip ID are retained but are not treated as an active trip.

`POST /api/ambulances/{ambulanceId}/location`

```json
{
  "tripId": "returned-trip-id",
  "latitude": 12.9716,
  "longitude": 77.5946,
  "accuracyMeters": 8,
  "speedMetersPerSecond": 4.2,
  "capturedAt": "2026-11-03T10:00:00.000Z",
  "destination": {
    "hospitalName": "Assigned Hospital",
    "latitude": 12.9352,
    "longitude": 77.6245
  }
}
```

The response returns the accepted location plus `route` (`distanceMeters`, `durationSeconds`, `eta`) when OSRM routing is enabled. Retrieve the current enriched location through `GET /api/ambulances/{ambulanceId}/location`.

Set `OSRM_BASE_URL` to a self-hosted OSRM server, for example `http://localhost:5000`. If it is unset, GPS is still stored but `route` is `null`. The service recalculates a route only after the vehicle moves 30 m, the destination changes, or 30 seconds pass. Do not use the public OSRM demo endpoint for production.

The local API permits browser requests without credentials so the local hospital dashboard can use a separate development port. Restrict allowed origins before any non-local deployment.

Run `npm test` to verify schema validation and the API using the in-memory test store. This checks the logic without a MongoDB URI; add your URI and start the service to verify persistence against your cluster.

## Configuration

Document required configuration names when implemented. Keep actual credentials, private keys, and patient records out of Git.

## Current state

MongoDB is the selected storage for device observations. MQTT, CoAP, dashboard integration for the device observation API, alerts, and ML remain future work.
