# Hospital Dashboard

Local hospital-facing dashboard for the Smart Ambulance cloud telemetry feed.

## Responsibilities

- Display the selected ambulance/session and its latest readings with units, quality, and simulation labels.
- Show historical trends without treating replayed data as current telemetry.
- Show location and its age, plus ETA when a defined backend calculation is available.
- Present alerts and prediction results with their timestamps and processing context.
- Distinguish live, stale, disconnected, and unavailable states.
- Retrieve data through authorized backend interfaces rather than direct BLE connections or embedded database credentials.

The backend owns ingestion, durable storage, and authoritative processing. The dashboard owns presentation and user interaction.

## Run locally

1. Start the cloud service from `../cloud` with `npm start`.
2. In this folder, run `npm start`.
3. Open `http://localhost:5173`.

The dashboard proxies requests to `http://localhost:3000`, so the browser only communicates with the local dashboard origin. Use `API_ORIGIN` to change the backend target when needed.

## Current dashboard behavior

- Displays MongoDB-backed simulated readings and live server-sent updates.
- Shows heart rate, SpO₂, temperature, reading history, and a trend chart.
- Shows the selected ambulance's last GPS coordinates, accuracy, destination, route distance and ETA when available, with the age of the fix and route. Data older than two minutes is labelled stale.
- Enter an ambulance ID using **Other ID** when it does not appear in the simulated telemetry list. Live updates arrive over the existing stream, with a 30-second refresh as a fallback.
- Makes unavailable location, ETA, alerts, and ML results explicit. It does not create placeholder clinical values.
- Shows connection and storage state, with error feedback when the cloud service is unavailable.

No third-party dependencies are required.

The cloud service must include trip lifecycle endpoints and stream events from the `cloud` branch, and the app must use the corresponding trip integration from the `app` branch. The dashboard clears location and ETA when it receives a trip-ended event. It only displays location updates belonging to the current active trip. If a stream event is missed, the next refresh reconciles the current state.
