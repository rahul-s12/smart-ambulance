# AI and live vitals setup (Windows)

The files in this checkout implement **ESP32-C6 → BLE → Android Flutter gateway → MQTT → MongoDB → hospital dashboard**, with a local Python model service. The ESP32 currently generates simulated heart rate, SpO₂ and temperature once per second. Sensor acquisition and OLED output are still planned. Running the ESP32 gives live delivery of simulated values, not real patient measurements.

The existing trained pipelines classify each available vital independently. The dashboard displays their labels, trends, changes and an overall demo alert. No OpenAI key or paid AI API is needed. These dataset-trained labels are research demonstrations, not clinically validated predictions. Real-device observations can be displayed, but this model integration deliberately refuses them. Blood pressure is not acquired or predicted.

## 1. See it running without hardware

Open PowerShell in the repository root (`E:\files\smart-ambulance` on this computer):

```powershell
cd E:\files\smart-ambulance
npm --prefix cloud ci
python -m venv cloud/.venv
./cloud/.venv/Scripts/python.exe -m pip install -r cloud/ml/requirements.txt
node scripts/start-live.mjs --demo
```

On this computer the Python environment and trained models already exist, so the environment creation and pip install can be skipped if unchanged. On another computer, train models first as described below. Open **http://localhost:5173** and select **DEMO-AMB-001**. Values and charts update once per second; the model labels follow the displayed observations. Use **Recent readings** to inspect the feed. **Show alert example** demonstrates an abnormal model label with separately labelled synthetic values; **Return to live feed** restores the preview feed.

Preview mode binds to loopback, does not connect to a phone, MQTT, MongoDB or GPS, and discards its history when stopped. It explicitly reports `demo-memory`; it does not acknowledge durable telemetry uploads. It exercises the same observation ingestion, trip, prediction and dashboard paths using an in-process demo store. It emulates the observation schema and does not test BLE or radio delivery. Ctrl+C stops the launcher and all three services. Do not run the preview alongside the hardware backend on the same ports.

## 2. Configure the hardware demo backend

Create `cloud/.env` by copying `cloud/.env.example` **only if `.env` does not already exist**. Set your own values locally:

```dotenv
MONGODB_URI=your-working-MongoDB-connection-string
MONGODB_DATABASE=smart_ambulance_test
PORT=3000
MODEL_SERVICE_URL=http://127.0.0.1:8001
```

The launcher starts its local model service on `MODEL_PORT` (default 8001) and passes its URL to the backend automatically. MongoDB must be reachable: trip and device writes require durable storage; memory fallback cannot accept the hardware session. For Atlas, check the cluster user, connection string, IP access list and network. Never paste database passwords into chat or commit `.env`.

For the quickest isolated development test, use the existing HTTP upload option before configuring MQTT. Add this separate local secret to `cloud/.env`:

```dotenv
TELEMETRY_INGEST_TOKEN=your-long-random-demo-secret
```

Then from the repository root run:

```powershell
node scripts/start-live.mjs
```

The launcher checks model files, all three ports, model readiness and MongoDB before announcing readiness. It forwards `DASHBOARD_API_TOKEN` from `cloud/.env` to the dashboard proxy, so you do not need a duplicate dashboard token file. If access control is enabled, set **both** `GATEWAY_API_TOKEN` and `DASHBOARD_API_TOKEN` to distinct values, and pass the gateway token to Flutter. For production use authenticated HTTPS, proper user/device access controls, and validated devices/models.

## 3. Start the ESP32

Use an ESP-IDF terminal and the board's actual COM port. The checked-in firmware targets ESP32-C6; verify the board before changing targets or flashing.

```powershell
cd E:\files\smart-ambulance\esp32
idf.py build
idf.py -p COM5 flash monitor
```

Replace `COM5` with your board's port. Skip flashing if the current firmware is already installed. The device advertises **Smart_Ambulance**, exposes service `0x1840`, and starts its simulated stream after the phone sends `0x01`. See [firmware details](../esp32/README.md). ESP-IDF's [official build/flash guide](https://docs.espressif.com/projects/esp-idf/en/stable/esp32/get-started/start-project.html) documents these commands.

## 4. Connect the Android phone (HTTP development path)

Install Flutter and Android tooling; run `flutter doctor` and `flutter devices`. Use a physical Android phone for this BLE test, enable USB debugging, and keep phone and PC on the same trusted Wi-Fi. Use the PC's Wi-Fi IPv4 address from `ipconfig`, not `localhost`. The phone must reach TCP port 3000; if Windows prompts, allow only the intended private development network.

From `app/`, run this single line, substituting your PC address and the same local ingestion secret:

```powershell
flutter pub get
flutter run --dart-define=CLOUD_API_BASE_URL=http://YOUR_PC_LAN_IP:3000 --dart-define=TELEMETRY_TRANSPORT=http --dart-define=TELEMETRY_INGEST_TOKEN=YOUR_DEMO_SECRET --dart-define=AMBULANCE_ID=SIM-AMB-001
```

If cloud API access control is enabled, append `--dart-define=GATEWAY_API_TOKEN=YOUR_GATEWAY_TOKEN`. These build-time development credentials can be extracted from the app binary; use only demo credentials on the trusted test network. Do not save real secrets in tracked command files.

On the phone: **Find device → Smart_Ambulance → pair → choose hospital → Start trip**. Allow Bluetooth and location permissions when asked. The app requests ESP32 streaming automatically. The driver screen intentionally does not show vital values. Open http://localhost:5173 on the PC and select **SIM-AMB-001** (or enter that ID and press **View**). The hospital dashboard shows values, trends, model labels and any phone GPS updates for the active trip. Route ETA remains unavailable unless OSRM is configured. Keep the app running during the test.

## 5. Switch uploads to MQTT

After HTTP works, configure the existing [EMQX setup](../cloud/EMQX.md) and set `MQTT_URL`, `MQTT_USERNAME` and `MQTT_PASSWORD` in `cloud/.env`. Use separate phone/cloud credentials and the documented topic permissions. Restart the launcher. On `/health`, confirm `mqtt.configured`, `mqtt.connected` and `mqtt.subscribed` are all true.

Replace the HTTP transport/ingestion-token defines with the existing phone configuration:

```powershell
flutter run --dart-define=CLOUD_API_BASE_URL=http://YOUR_PC_LAN_IP:3000 --dart-define=MQTT_URL=mqtts://YOUR_EMQX_HOST:8883 --dart-define=MQTT_USERNAME=YOUR_PHONE_USERNAME --dart-define=MQTT_PASSWORD=YOUR_PHONE_PASSWORD --dart-define=MQTT_GATEWAY_ID=phone-1 --dart-define=AMBULANCE_ID=SIM-AMB-001
```

Append the gateway API token when enabled. Check that the phone queue drains after durable application acknowledgements, then briefly disconnect/reconnect and verify recovery. CoAP is optional and not required to see vitals or AI results.

## Models, checks and troubleshooting

The model service health endpoint is http://127.0.0.1:8001/health; it lists loaded and missing models and returns 503 if any are absent. The launcher requires `heart_rate.joblib`, `spo2.joblib`, `temperature.joblib` and `evaluation.json`. Generated artifacts and `.venv` are ignored by Git. On a clean machine, install the pinned requirements and train from the trusted labelled workbook:

```powershell
./cloud/.venv/Scripts/python.exe cloud/ml/train.py "C:/path/to/patients_data_with_alerts.xlsx"
```

Load only trusted model files and use the same training/serving dependencies. The model comparison and holdout metrics are in `cloud/ml/models/`; high holdout scores for dataset-derived labels do not establish medical accuracy. See [Python virtual environments](https://docs.python.org/3/library/venv.html) and [Flutter CLI](https://docs.flutter.dev/reference/flutter-cli) for tooling details.

| Symptom | Check |
| --- | --- |
| Port already in use | Stop the earlier launcher. No unrelated service is killed. Override `PORT`, `MODEL_PORT`, `DASHBOARD_PORT` in the launcher environment if needed. |
| Python dependencies missing | Install with `cloud/.venv/Scripts/python.exe -m pip install -r cloud/ml/requirements.txt`. |
| Models unavailable | Check `/health` on port 8001, all model files, and matching scikit-learn version. |
| Database unavailable | Verify `MONGODB_URI`, database user, network and Atlas IP access list; use `--demo` while fixing it. |
| No ambulances | Start a trip in the phone app, then refresh the dashboard. Preview uses DEMO-AMB-001. |
| Trip starts but no vitals | Check BLE connection, firmware streaming logs, upload transport settings, ingestion token or MQTT permissions, and pending phone queue. |
| Phone cannot reach cloud | Use PC LAN IPv4, same Wi-Fi, reachable port 3000, and check private-network firewall access. |
| Vitals visible, AI unavailable | Check model health, active trip, source flag and that prediction observation IDs match the current displayed values. Real readings are intentionally unsupported by these demo models. |
| No GPS / ETA | Allow phone GPS; ETA additionally requires the configured OSRM service. |

Verification commands (from repository root): `npm --prefix cloud test`, `npm --prefix dashboard test`, and `npm --prefix dashboard run check`. The preview verifies the local software path only. Hardware pairing, actual phone delivery and MongoDB persistence require the physical setup above.
