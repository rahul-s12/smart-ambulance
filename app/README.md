# Phone Application

This folder is the starting point for the Flutter application running on the ambulance phone. The phone acts as the gateway between ESP32 BLE telemetry and cloud services.

## Responsibilities

- Discover and connect to the ESP32 through standard Bluetooth SIG GATT, decode Generic Health Sensor Service observations, and detect sequence gaps and device restarts.
- Associate readings with the active demonstration session while preserving device and reading identity.
- Add phone location, location accuracy, and its timestamp when available. Missing GPS must not block telemetry upload.
- Persist accepted readings locally before upload and retain pending readings across application restarts.
- Upload through MQTT, use CoAP according to the agreed fallback policy, and process backend acceptance or rejection messages.
- Display BLE connection, upload state, pending readings, cloud results, and data freshness.

Physical sensor acquisition and OLED output are implemented in `esp32/`. Durable server storage and authoritative processing belong to `cloud/`.

## How to use this folder

1. Review `../docs/` for the agreed BLE layout, telemetry contract, session rules, and acknowledgment behavior.
2. Follow the run and configuration instructions below to use the existing Flutter project.
3. Verify disconnection, reconnection, unavailable GPS, repeated uploads, and transport switching against the shared requirements.

## Current state

An Android Flutter project is present. The driver interface connects to the ESP32 demonstration firmware:

- scans for the Generic Health Sensor Service (`0x1840`);
- connects to `Smart_Ambulance`, discovers `0x2B8B` and `0x2BF4`, and enables their notification / indication subscriptions;
- sends `0x01` to start telemetry and `0x02` to stop it; and
- decodes ESP32 heart-rate, SpO2, and temperature observations for cloud upload; driver screens do not show vital values.
- includes phone-GPS tracking, displaying latitude, longitude, accuracy, speed when available.
- includes assigned-hospital selection using a configured ambulance ID. The
  demo destination is General Hospital Yelahanka, using an approximate hospital
  location; its ambulance entrance must be verified before real-world use.
- uploads GPS during an active trip to the cloud location endpoint and displays
  the server-calculated route distance, ETA, and arrival time when available.

## Run the BLE gateway

1. Install Android Studio and its Android SDK, then run `flutter doctor` until the Android toolchain is available.
2. Connect an Android phone with developer mode and USB debugging enabled, or use an Android emulator with Bluetooth support where available.
3. From this folder, run `flutter pub get` and then `flutter run`.
4. Start the ESP32 firmware, tap **Find device**, select the device, and complete the phone pairing prompt.
5. With cloud configuration supplied below, choose the hospital and tap **Start trip**. GPS starts and the app automatically sends the `0x01` telemetry command.

Android reuses an existing ESP32 bond and prompts for pairing only when the
phone reports the device is not bonded. A transient Android GATT connection
failure is retried once. If repeated pairing prompts continue, check that the
ESP32 also retained its bond and identity; the app does not remove either bond.

## Run with live location upload

Start the cloud service first, then supply its reachable base URL when running
Flutter. For an Android emulator use `10.0.2.2` to reach a server on this
computer; a physical phone must use this computer’s LAN address.

```powershell
flutter run --dart-define=CLOUD_API_BASE_URL=http://10.0.2.2:3000
```

The Android development manifest allows clear-text HTTP so the local server can
be tested. Use HTTPS and remove `android:usesCleartextTraffic="true"` before a
production build. GPS updates are sent only after a trip has started. The app
keeps at most one request in flight and then sends the newest GPS fix, avoiding
a backlog when the network is slow.

During an active trip the latest unsent GPS fix is saved on the phone, retaining
its capture time across an app restart. The app retries while open; newer fixes
replace older pending ones. Ending the trip discards the pending location and
stops GPS upload. This does not record a complete offline journey history.
Ending a trip clears the displayed GPS fix. For a new trip, cached phone fixes
captured before that trip started are ignored; the app waits for a new fix.
On restart, a pending fix saved for the same active trip remains eligible for
recovery and upload.

## BLE telemetry upload

The current ESP32 frames are decoded by `lib/observations/simulated_esp32_adapter.dart`
into the common `SensorObservation` format in `lib/observations/`. The adapter
uses the explicitly configured ESP32 source mode, and its timestamp is the phone's
reception time. The queue preserves that flag and timestamp in its existing
payload. The BLE transport and cloud schema remain specific to the current demo;
the adapter interface alone does not add support for a medical instrument.
Future devices need their own verified decoder, source metadata, timestamp and
quality handling, and any necessary cloud/dashboard schema changes before use.

The phone queues individual BLE observations in SQLite and removes them only
after the cloud returns a matching durable acknowledgement. Pending observations
survive app restarts and continue retrying while the app is open, including
after the trip ends. Observations are queued only when a trip is active and the
ESP32 is connected. Set the source mode to match the firmware; the current sensor firmware uses `real`. Readings are shown on the dashboard, not in the driver app.

By default, telemetry uses EMQX over MQTT with TLS. Create a separate MQTT
username/password for this phone in EMQX, and authorize it to publish only to
`smart-ambulance/v1/gateways/phone-1/observations` and subscribe only to
`smart-ambulance/v1/gateways/phone-1/acknowledgements` (replace `phone-1` with
this phone's unique gateway ID). The cloud subscriber must be the only client
authorized to publish acknowledgement messages. MQTT QoS 1 broker delivery
alone does not delete a reading; the app requires the cloud's matching durable
acknowledgement. A rejected reading remains queued and stops draining so it can
be investigated. A lost connection or unconfirmed acknowledgement is retried.

Start the cloud HTTP service for trip and GPS management, and run for a phone:

```powershell
flutter run --dart-define=CLOUD_API_BASE_URL=http://YOUR_PC_LAN_IP:3000 --dart-define=MQTT_URL=mqtts://YOUR_EMQX_HOST:8883 --dart-define=MQTT_USERNAME=YOUR_PHONE_USERNAME --dart-define=MQTT_PASSWORD=YOUR_PHONE_PASSWORD --dart-define=MQTT_GATEWAY_ID=phone-1
```

For the Android emulator, use `10.0.2.2` as the HTTP server host. Never put
production credentials into build-time defines: they can be extracted from the
app binary. Local HTTP trip/GPS traffic is unencrypted; production requires
HTTPS, provisioned device-specific credentials, and server-side authorization.
When cloud API access control is enabled, also supply
`--dart-define=GATEWAY_API_TOKEN=YOUR_GATEWAY_TOKEN` using the same value as the
cloud's `GATEWAY_API_TOKEN`. This credential is sent with trip, location, and
trip-end recovery requests. Leave cloud access control disabled until the
dashboard is also configured to authenticate; avoid putting real secrets in
shell history or version-controlled files. Build-time tokens are for this demo
only and must be protected by HTTPS in transit.
MQTT requires `mqtts://` and uses normal certificate verification. Retries run
while the app is open. The dashboard must run the device-observation version
from the `dashboard` branch.

For development only, `--dart-define=TELEMETRY_TRANSPORT=http` selects the
previous HTTP uploader; also supply `CLOUD_API_BASE_URL` and the matching
`TELEMETRY_INGEST_TOKEN`. Automatic CoAP fallback is disabled by default. Phone-to-cloud switching was demonstrated with simulated data; recheck it when changing configuration.

### CoAP fallback for an isolated demo

With the cloud's CoAP demo receiver explicitly enabled and reachable over UDP,
append these defines to the existing MQTT/cloud `flutter run` command:

```text
--dart-define=COAP_DEMO_INSECURE=true
--dart-define=COAP_URL=coap://YOUR_PRIVATE_LAN_IP:5683
--dart-define=COAP_INGEST_TOKEN=YOUR_COAP_DEMO_TOKEN
```

Use the computer's private IPv4 address rather than `localhost` on the phone,
and the same separate demo token as the cloud's `COAP_INGEST_TOKEN`. The cloud
receiver must bind a reachable interface and the network/firewall must allow
<<<<<<< HEAD
UDP. Use an isolated trusted network; the phone's fallback only sends simulated
readings, including app-demo observations. The cloud receiver does not independently enforce that restriction. Plain CoAP exposes the token and data and cannot authenticate the
=======
UDP. Use an isolated trusted network; this fallback can send both real sensor
and simulated demo readings. Plain CoAP exposes the token and data and cannot authenticate the
>>>>>>> app
acknowledgement, so do not use it for real patient data or production. Only
private IPv4 or loopback destinations are accepted. The simulated flag comes
from the gateway and is not independently verified.

MQTT is attempted first. On failure, the app tries CoAP and probes MQTT again
after 30 seconds while new readings are available. Both failure paths retain
the queue; confirmed permanent rejections are not automatically downgraded.
Each successful transport must return the matching reading ID and a durable
storage confirmation. Transport changes are logged as `Telemetry transport:`
in the Flutter console. CoAP neither replaces offline queuing nor works without
a network path to the receiver.


## Minimal driver interface

The app has three stages: connect the sensor, select the assigned hospital, and
view the active trip. Starting a trip starts GPS and requests sensor telemetry
automatically. There are no manual telemetry controls or patient vital values in
the driver interface. The top bar provides appearance (Light/Dark/System, saved
on the phone) and a Disconnect action while connected.

During an active trip the app checks sensor readiness every 5 seconds. If no
valid observation has arrived within 15 seconds it requests streaming again,
without overlapping a pending control request. Command acknowledgement alone
does not claim that readings are arriving. Disconnecting the sensor keeps the
trip and GPS running; use Reconnect to find it again. Once reconnected, telemetry
resumes automatically. Ending a trip stops new observation collection and GPS;
already queued observations still drain to the cloud. These retries operate
while the Flutter app process remains running.

## Android trip tracking in the background

When location tracking starts during a trip, Android runs the geolocator
location foreground service with an ongoing **Smart Ambulance trip active**
notification and a wake lock. The phone can continue processing GPS, connected
BLE observations and upload retries when the screen is locked or another app is
open, as long as Android keeps the Flutter app process alive. The notification
and wake lock stop when location tracking stops at the end of a trip. Android
13+ asks for notification permission; allow it to see the notification in the
notification drawer. If notifications are denied, Android still shows the
foreground service in its active-apps system interface.

This does not implement a separate background Flutter engine or automatic BLE
reconnection. Swiping the app away, force-stopping it, restarting the phone, or
Android killing its process can stop telemetry and uploads. Reopen the app and
reconnect the device; the saved active trip can then be restored. The location
service also needs location permission and enabled GPS; if it cannot start,
background BLE/upload continuity is not provided. Phone-vendor power management
and connectivity can affect operation, so verify on the actual device.

The ambulance identity is configured with `--dart-define=AMBULANCE_ID=AMB-001`.
The existing demo default remains `SIM-AMB-001`; hospital selection is the only
trip form field.

Before moving to another branch, test on the phone:
1. Launch disconnected: only device setup is visible. Connect: hospital setup
   appears, with Disconnect at the top right and no vital readings.
2. Choose Light, Dark and System. Restart the app and verify the choice persists;
   in System mode change the phone theme and verify the app follows it.
3. Select the hospital and start a trip. Check automatic GPS and telemetry,
   latitude/longitude, accuracy, speed, route distance, ETA and arrival.
4. Interrupt sensor data: the waiting status should appear within 20 seconds.
   Restore data and verify telemetry recovers without a separate Start button.
5. Disconnect or power-cycle the ESP32 during a trip. GPS and End trip must stay
   available. Reconnect and verify telemetry uploads resume for the same trip.
6. Disable internet briefly. Restore it and verify pending uploads recover.
7. End the trip: return to hospital selection if still connected; no new
   observations or GPS fixes should be uploaded for the ended trip. Queued
   observations may finish uploading. Start another trip and verify it works.
8. Deny GPS permission or disable phone location, then restore it and use Retry
   GPS. Check the interface at large text size and in both orientations.

### App-generated abnormal demonstration

To enable the demonstration, append `--dart-define=ENABLE_APP_DEMO=true` and the appropriate `--dart-define=ESP32_SENSOR_MODE=real` or `--dart-define=ESP32_SENSOR_MODE=simulated` to the usual configured Flutter run command. During a trip, tap the demo button for a ten-second sequence, or hold it for longer than half a second and release to stop. The app stops the sequence if it leaves the foreground or the trip ends. The app-generated readings are separately identified as `app-demo`, travel through the same durable upload queue, and are labelled on the dashboard. ESP32 sensor observations are not queued during the sequence and resume afterward; this pauses live sensor uploads during the demo. Already queued readings may arrive later. The control is disabled by default and the model output is only for a research demonstration.


### ESP32 sensor source mode

The ESP32 BLE frames do not identify whether readings are simulated. Set `--dart-define=ESP32_SENSOR_MODE=real` for the MAX30102/DS18B20 firmware, or `--dart-define=ESP32_SENSOR_MODE=simulated` for the earlier simulated firmware. Match this value to the firmware actually installed. If missing or invalid, sensor observations are not decoded or queued and the trip screen reports that uploads are disabled. The app cannot independently verify this setting.

<<<<<<< HEAD
The abnormal demo control is available in either explicitly configured sensor mode with `ENABLE_APP_DEMO=true`; the app visibly indicates that sensor uploads are paused while it runs. Real sensor observations have `simulated: false`; they use MQTT and cannot fall back to the unencrypted demo CoAP transport. The research model service rejects real observations by default; an explicit cloud and model-service opt-in enables research-only results. Values from the sensors and their processing are prototype measurements and are not clinically validated.
=======
The abnormal demo control is available in either explicitly configured sensor mode with `ENABLE_APP_DEMO=true`; the app visibly indicates that sensor uploads are paused while it runs. Real sensor observations have `simulated: false` and can fall back to unencrypted demo CoAP when explicitly enabled. Research-only predictions on real sensor observations require the corresponding cloud and model-service opt-in. Values from the sensors and their processing are prototype measurements and are not clinically validated.
>>>>>>> app
