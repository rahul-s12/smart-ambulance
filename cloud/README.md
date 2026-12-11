# Cloud Processing

## CoAP receiver (demo only)

An optional CoAP-over-UDP receiver accepts confirmable `POST /observations` requests
containing JSON `{ "token": "...", "observation": { ... } }`. The observation
has the same schema and reading ID as MQTT. It uses the same validation,
deduplication, durable MongoDB storage and dashboard events. A successful JSON
response contains the matching `readingId`, `accepted` and `durable`; a CoAP
transport acknowledgement alone is not confirmation of storage.

The receiver is disabled by default. For an isolated simulated-data test set
`COAP_DEMO_INSECURE=true` and a separate `COAP_INGEST_TOKEN` in `.env`.
It binds to `127.0.0.1:5683` unless `COAP_HOST` or `COAP_PORT` is specified.
The phone needs a reachable private address and UDP access for a future
end-to-end demo; localhost only permits same-computer testing.

**Plain CoAP is not encrypted and its replies are not authenticated:** the token
and readings are visible on the network and acknowledgements can be forged.
Use it only on an isolated trusted demonstration network with simulated data,
never as an automatic downgrade from secure MQTT for real data. A protected
CoAP transport and secure credential provisioning remain necessary. The phone
sender and automatic MQTT/CoAP switching are available for the isolated demo. Phone-to-cloud switching has been demonstrated with simulated data; recheck it when changing configuration.
The phone restricts CoAP fallback to readings marked simulated, but the receiver does not independently enforce that restriction. Do not expose this receiver to real readings or untrusted clients.

This is the MongoDB-backed backend for the hospital dashboard. It receives individual ESP32 BLE observations through the phone and receives GPS locations with optional OSRM ETA. The cloud no longer generates simulated vitals. The current ESP32 firmware reads prototype physical sensors; the optional app-generated abnormal scenario is labelled as simulated.

## Responsibilities

- Accept authenticated telemetry through MQTT and the opt-in demo CoAP fallback using the same logical processing path.
- Validate schema versions, identifiers, timestamps, units, and simulation metadata.
- Deduplicate readings across retries and transports, and persist accepted data.
- Confirm application-level acceptance after durable storage and return defined rejection reasons for invalid messages.
- Keep historical replay separate from the latest reading so delayed uploads do not replace newer state.
- Apply configurable demonstration rules and deliver results to the phone and dashboard.
- Calculate route distance and ETA through OSRM when configured. Research-only predictions are optional; telemetry ingestion does not depend on the model service.

Training and evaluation code is in `ml/`. Keep its execution and dependencies distinct from the running ingestion path; a model is not required for the first telemetry milestone.

## Run locally

1. Run `npm install` in this folder.
2. Copy `.env.example` to `.env` and add your own `MONGODB_URI`.
3. Run `npm start`.

The service starts at `http://localhost:3000` unless `PORT` is changed. If Atlas is unavailable, it runs in `memory-fallback` mode and retries MongoDB every 15 seconds. The `/health` response reports `storage: "memory-fallback"`; Trip and GPS writes and current trip reads return HTTP 503 until MongoDB reconnects; device observations also cannot be accepted or read. The phone must retry unconfirmed updates.

If Node reports `querySrv ECONNREFUSED` while using a `mongodb+srv://` URI, set `MONGODB_DNS_SERVER=1.1.1.1` in `.env`. This bypasses a local DNS resolver that rejects the Atlas SRV lookup; it does not route database traffic through Cloudflare.

The backend defaults to IPv4 (`MONGODB_IP_FAMILY=4`) because recent Node releases can otherwise prefer IPv6. Set it explicitly in your existing `.env` if it is not already present.

## Test endpoints

| Endpoint | Purpose |
| --- | --- |
| `GET /health` | Reports backend and storage status. |
| `GET /api/ambulances` | Lists ambulances with a trip record and their trip status. |
| `GET /api/ambulances/{id}/observations?limit=30` | Returns recent ESP32 observations for the active trip, newest observed time first. Returns an empty list if no trip is active. |
| `GET /api/ambulances/{id}/prediction` | Research-only model results for the active trip's latest eligible per-metric observations, with observation IDs and times. |
| `POST /api/demo/alert-example` | Predicts a synthetic example without storing it. |
| `GET /api/stream` | Server-sent `device-observation`, `location`, and `trip` events. |

The former `/api/telemetry`, `/latest`, and `/readings` simulator endpoints have been retired. Old `telemetry_readings` data is left in MongoDB but is not exposed as device observations.

## Experimental model integration

This prototype connects the latest per-metric observations from the active trip to an optional Python model service. Real BLE sensor inputs are refused by default. The app-generated abnormal scenario remains separately identified as simulated. Setting `EXPERIMENTAL_REAL_SENSOR_ML=true` for both the cloud backend and Python model service permits experimental predictions on real BLE observations. The source and observation time for each metric remain attached to the result. If real and simulated inputs are mixed during a transition, prediction waits for consistent sources. The existing dataset's alerts appear to be derived from the input measurements; these outputs are demonstrations of label reproduction, not validated clinical predictions. Do not use them for diagnosis, treatment, or emergency decisions.

For the dashboard demonstration, the existing binary alert labels High, Low, and Abnormal are displayed as Abnormal, while Normal remains Normal. The API retains the original model label. This is only a display mapping, not a model trained to assess critical severity. It must not be used to infer clinical urgency. The source dataset does not contain moderate or critical labels.

The earlier notebook's models require five vital-sign inputs and cannot be deployed unchanged on this feed. The training script builds three separate pipelines, each using only its matching vital. It makes a stratified 80/20 split and compares logistic regression, random forest, gradient boosting and XGBoost using three-fold cross-validation on up to 12,000 training records. For each algorithm it searches three configurations. It selects the lowest median single-reading prediction time among candidates within 0.002 macro-F1 of the best validation score, measured on the training subset. Timing varies by machine and is not an end-to-end latency guarantee. It then fits the selected model on the full training split and evaluates it on the untouched test split. Results and candidate comparisons are saved in `ml/models/evaluation.json` and `ml/models/model_comparison.json`. Model selection does not use test metrics. The resulting models must be validated on independent, representative data before any other use.

1. Create a Python environment and install `pip install -r ml/requirements.txt`.
2. Train from the labeled workbook: `python ml/train.py /path/to/patients_data_with_alerts.xlsx` (on Windows put the path in quotes). Models and evaluation are written to the ignored `ml/models/` directory. Keep the same package versions for training and serving, and load model files only from trusted sources.
3. In a separate terminal, run `python ml/model_service.py`. It listens on loopback port 8001. `MODEL_PORT` and `MODEL_DIR` can override the port and model directory.
4. Add `MODEL_SERVICE_URL=http://127.0.0.1:8001` to the cloud service's `.env`, then start the cloud service and dashboard as usual. The prediction endpoint reads up to 100 observations in the active trip and selects the newest available observation of each metric. Each metric keeps its own reading ID and timestamp; values may have different observation times. Missing metrics remain unavailable. It never reads retired simulator history. When the model service or a model is unavailable, the dashboard says so; telemetry ingestion continues.

The model service currently runs locally on the same host as the Node process. It has no authentication or encryption and must not be exposed to an untrusted network. The backend retains the separate gateway, dashboard and ingestion token controls documented below. The prediction and synthetic-example endpoints use the dashboard token when access control is enabled. Neither is ready for real patient data or cloud deployment without secure networking, access controls, monitoring, validation and a deployment plan. Do not commit credentials, data, or serialized models.


## BLE device observation ingestion

The separate `POST /api/device-observations` endpoint is a foundation for the phone gateway. It is disabled unless `TELEMETRY_INGEST_TOKEN` is configured. Send the token in `Authorization: Bearer <token>`. Use a long, randomly generated secret and HTTPS in deployment; the single shared token is a development integration mechanism, not per-device identity or authorization.

### Staged API access control

The backend supports two separate bearer tokens for the other API endpoints:

- `GATEWAY_API_TOKEN`: start and end trips, submit GPS, and read location/trip state for recovery.
- `DASHBOARD_API_TOKEN`: read ambulance lists, trip/location and observation history, and subscribe to `/api/stream`.

Set both to distinct, long random values in `.env` and configure the phone and dashboard to send their respective `Authorization: Bearer ...` header. Never commit tokens. If just one is set or both are identical, the backend refuses to start. With both unset, access control is disabled for local development; `/health` reports `apiAccess.enabled` and startup logs a warning. `/health` remains public, and MQTT authorization remains controlled by the broker's credentials and ACLs.

This is a shared-secret prototype, not user login or per-ambulance authorization. The current app and dashboard support these credentials; the dashboard proxy itself has no user authentication. Use HTTPS to protect tokens and data in transit; local HTTP does not encrypt them. Do not use real patient data with this development setup.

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

Supported metric/unit pairs are `heartRateBpm`/`bpm`, `spo2Percent`/`percent`, and `temperatureC`/`celsius`. `observedAt` is the phone's UTC reception time, not the ESP32 uptime; `tripId` and `deviceId` are supplied by the gateway and are not verified against an authoritative registry. The current sensor firmware requires the gateway to set `simulated: false`; the optional app-generated abnormal scenario must be labelled simulated. This flag is provided by the client and is not independently verified.

`201` confirms MongoDB stored a new observation. Repeating the same ID and data returns `200` with `duplicate: true`; reusing an ID with different content returns `409`. A `503` means no durable acknowledgement was issued and the client must retain and retry the observation. This endpoint never accepts into the memory fallback. Only newly accepted observations belonging to the current active trip generate `device-observation` events. Dashboard clients must also check the event's trip ID and timestamp; a delayed offline replay may be older than an already displayed reading.

## MQTT ingestion

MQTT is optional and disabled until `MQTT_URL` is set. We use the browser-managed EMQX Cloud broker; see [EMQX setup](EMQX.md). Set `MQTT_URL`, `MQTT_USERNAME` and `MQTT_PASSWORD` in `.env`. Use `mqtts://` with a trusted certificate and broker authentication. For an isolated local test broker only, `MQTT_URL=mqtt://127.0.0.1:1883` and `MQTT_ALLOW_INSECURE=true` permit unencrypted or anonymous connections. The service subscribes at QoS 1 and resubscribes after reconnecting. `/health` reports whether MQTT is configured, connected and subscribed.

For a gateway ID containing 1–64 letters, digits, underscores or hyphens:

- Publish the same observation JSON as HTTP to `smart-ambulance/v1/gateways/{gatewayId}/observations` at QoS 1 without retain.
- Subscribe to `smart-ambulance/v1/gateways/{gatewayId}/acknowledgements` before publishing, and correlate each acknowledgement by `readingId`.
- Remove a queued reading only for `status: "accepted"` with `durable: true` and the matching `readingId`. `duplicate: true` confirms a previously stored identical record. `status: "retry"`, a missing acknowledgement or connection loss means keep the record and retry with the same ID and content. `status: "rejected"` indicates invalid data or a conflicting ID; keep it for inspection rather than retrying blindly. A broker QoS acknowledgement alone is not a storage acknowledgement.

Acknowledgements use QoS 1 and are not retained. Malformed JSON, invalid/missing reading IDs, retained messages and payloads larger than 8192 bytes receive no application acknowledgement; the gateway must treat that as unconfirmed. The subscriber uses a clean MQTT session, so the gateway must retry unconfirmed messages if either side disconnects. Observation deduplication is shared across HTTP and MQTT. The phone publishes observations over MQTT and uses HTTP for trip and location requests.

Configure broker ACLs before use: each gateway may publish only to its own observations topic and subscribe only to its own acknowledgement topic; the cloud service must be the only client permitted to publish acknowledgements. The broker must authenticate individual gateway identities and bind their topic permissions to those identities. Without those ACLs an attacker could inject readings or forge durable acknowledgements; MQTT topic names alone do not authenticate a gateway. The current HTTP token does not authenticate MQTT clients.

## Mobile location and ETA

The mobile app should send a GPS update while an active trip is running:

First call `POST /api/ambulances/{ambulanceId}/trip/start` and retain the returned `trip.tripId`. A new trip returns `201`; repeated starts while that ambulance has an active trip return `200` and the existing trip ID. After the active trip ends, another start creates a new ID. This is a single-active-trip policy, not per-request or per-device ownership: any gateway permitted for the same ambulance receives the existing trip. Include the ID in each location update, then call `POST /api/ambulances/{ambulanceId}/trip/end` with `{ "tripId": "..." }`. Old or ended trip IDs are rejected. The location GET response includes `trip` and returns `location: null` unless the current trip is active. Existing historical locations without a trip ID are retained but are not treated as an active trip.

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

Set `OSRM_BASE_URL` to a self-hosted OSRM server, for example `http://localhost:5000`. If it is unset, GPS is still stored but `route` is `null`. The OSRM request times out after 3 seconds, with a 4-second outer route limit; if routing fails, the location is stored with a null route. The service recalculates a route only after the vehicle moves 30 m, the destination changes, or 30 seconds pass. Do not use the public OSRM demo endpoint for production.

API access control is disabled when the gateway and dashboard tokens are unset; configure both tokens for the staged demo access control described above. CORS currently allows all origins. Restrict origins and add proper user authentication before non-local deployment.

Run `npm test` to verify schema validation and the API using the in-memory test store. This checks the logic without a MongoDB URI; add your URI and start the service to verify persistence against your cluster.

## Configuration

Document required configuration names when implemented. Keep actual credentials, private keys, and patient records out of Git.

## Current state

MongoDB stores device observations. The phone publishes over MQTT, with an opt-in insecure CoAP fallback for isolated demonstrations. Research-only ML classifies app-demo observations and can optionally classify real sensor observations in experimental mode; the dashboard displays these as research demonstration results, not clinical assessments. See [AI and live vitals setup](../docs/live-ai-setup.md) for model setup and verification.
