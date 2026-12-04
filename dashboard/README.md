# Hospital Dashboard

Local hospital-facing dashboard for the Smart Ambulance cloud telemetry feed.

## Responsibilities

- Display the selected ambulance/session and its latest readings with units, source, and simulation labels. Measurement-quality fields are not currently available.
- Show historical trends without treating replayed data as current telemetry.
- Show location and its age, plus ETA when a defined backend calculation is available.
- Alerts and prediction results are planned.
- Distinguish live, stale, disconnected, and unavailable states.
- Retrieve data through authorized backend interfaces rather than direct BLE connections or embedded database credentials.

The backend owns ingestion, durable storage, and authoritative processing. The dashboard owns presentation and user interaction.

## Run locally

1. Start the cloud service from `../cloud` with `npm start`.
2. In this folder, run `npm start`.
3. Open `http://localhost:5173`.

The dashboard proxies requests to `http://localhost:3000`, so the browser only communicates with the local dashboard origin. Use `API_ORIGIN` to change the backend target when needed.

The dashboard listens on `127.0.0.1`, so it is available only on this computer.
When cloud API access control is enabled, set the dashboard server's
`DASHBOARD_API_TOKEN` environment variable to the value configured in the cloud
before running `npm start`. For example, in PowerShell:

```powershell
$env:DASHBOARD_API_TOKEN = 'your-dashboard-token'
npm start
```

The server adds that token to the cloud's read-only requests, including the live
stream; it is not sent to the browser. Keep it out of source control and shell
history. The app and cloud must be configured with their matching tokens before
enabling cloud access control. Without a dashboard token, the existing local
demo continues to work while cloud access control is disabled. Use HTTPS for a
remote cloud connection. This proxy does not authenticate dashboard users and
is not a production access-control solution.

## Current dashboard behavior

- Displays ESP32-origin observations for the selected active trip, using cloud history and live server-sent updates. The current ESP32 firmware produces simulated observations, which are labelled as such.
- Shows heart rate, SpO₂ and temperature independently with their own observation age and source, with trends on Command centre and a table on Recent readings. Older replayed observations do not replace newer values.
- Shows the selected ambulance's last GPS coordinates, accuracy, destination, route distance and ETA when available, with the age of the fix and route. Data older than two minutes is labelled stale.
- Enter an ambulance ID using **Other ID** when it does not appear in the simulated telemetry list. Live updates arrive over the existing stream, with a 30-second refresh as a fallback.
- Shows unavailable location and ETA without placeholder clinical values. Alerts and ML are not implemented.
- Shows connection and storage state, with error feedback when the cloud service is unavailable.

No third-party dependencies are required.

The cloud service must include the device-observation and trip lifecycle endpoints and stream events from the `cloud` branch, and the app must use the corresponding integrations from the `app` branch. The dashboard clears vitals, location and ETA when it receives a trip-ended event. It only displays updates belonging to the current active trip. If a stream event is missed, the next refresh reconciles the current state. Telemetry labels rely on the device gateway's reported metadata; they are not independently verified.
