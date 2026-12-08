# Simulation model setup

The ESP32 produces simulated observations. The cloud adapts the latest active-trip heart-rate, SpO₂ and temperature observations to a local Python model service, and the dashboard displays research demonstration labels. These models reproduce dataset labels and are not clinically validated. Real device observations are not sent to the model.

## Models and environment

The trained `.joblib` files and `evaluation.json` are ignored by Git. Obtain them from the trusted ML handoff, then copy its `cloud/ml/models` directory into this repository's `cloud/ml/models`. Never load model files from an untrusted source. The supplied dataset's provenance and redistribution permissions have not been established. The historical training environment was only partly recovered; the handoff's serving lock is not a complete record of the original training environment.

From the repository root in PowerShell, with Python 3.12 installed:

```powershell
python -m venv cloud/ml/.venv
.\cloud\ml\.venv\Scripts\python.exe -m pip install -r .\docs\ml\smart-ambulance-ml-handoff\requirements-serving-lock.txt
```

The handoff directory is supplied separately and is not tracked by Git. Without it, use `cloud/ml/requirements.txt` for the branch's dependency constraints and obtain the trusted models separately. Do not assume that retraining reproduces the supplied artifacts.

## Start services

In three PowerShell windows, from the repository root:

```powershell
.\cloud\ml\.venv\Scripts\python.exe .\cloud\ml\model_service.py
```

```powershell
cd cloud
$env:MODEL_SERVICE_URL = "http://127.0.0.1:8001"
npm start
```

```powershell
cd dashboard
$env:DASHBOARD_API_TOKEN = node --env-file=../cloud/.env -p "process.env.DASHBOARD_API_TOKEN || ''"
npm start
```

The Python service listens only on loopback and has no authentication. Keep it local. Configure the existing cloud MongoDB, MQTT and dashboard credentials as described in the component READMEs. Start the configured phone app, connect the ESP32, and start a trip. Open `http://localhost:5173` to view the simulated results.

The dashboard permits one prediction request at a time, identifies the observation time for each model output, and clears results when a trip ends or observations become stale. Failed requests retry while the dashboard is open. The cloud's three-second model request timeout does not interrupt telemetry ingestion.

## Verify

- Run `npm test` in both `cloud` and `dashboard`.
- Check `http://127.0.0.1:8001/health` for the three loaded models. A 503 means at least one model is missing.
- During an active simulated trip, confirm that model labels and observation times update. End the trip and confirm the labels clear.
- Stop the Python service and confirm the dashboard reports predictions unavailable while vitals continue. Restart it and confirm predictions recover.
- Stop sensor data long enough for readings to become stale and confirm the results become unavailable. The demo freshness limit is two minutes.

The model service is optional and is not used to acknowledge or store telemetry. Model outputs and evaluation scores are for research demonstrations, not clinical decisions.
