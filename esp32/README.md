# ESP32 Firmware

This folder is the ESP-IDF firmware project for the ESP32-C6, with prototype MAX30102 and DS18B20 acquisition and BLE publication.

## Responsibilities

Measurement-quality metadata, complete device/boot identity and acquisition timestamps, and bounded acquisition queues remain planned.

- Acquire available sensor values and publish them with their units.
- Omit unavailable, invalid or stale sensor readings rather than sending a zero.
- Update the local OLED independently of phone and cloud connectivity.
- Publish telemetry over standard Bluetooth SIG GATT services and characteristics, with defined message framing and reconnect behavior. Do not add a project-specific custom BLE service unless the team explicitly changes this decision.

Phone GPS, persistent phone uploads, MQTT/CoAP fallback, and cloud processing belong to other components.

## How to use this folder

1. Identify the ESP32 board, available sensors, OLED, pin assignments, and electrical requirements using the supporting references.
2. Review the wiring and BLE behavior below before flashing.
3. Configure an ESP-IDF environment and select the target board using `idf.py set-target`.
4. Build with `idf.py build`, flash with `idf.py -p PORT flash`, and inspect logs with `idf.py -p PORT monitor`.
5. `components/input/health_monitor.c` handles sensor acquisition, `components/led/` drives the SH1106 OLED, and `components/ble/` handles BLE.
6. BLE advertises as `Smart_Ambulance`, pairs using LE Secure Connections with Just Works confirmation, persists bond keys in NVS, and exposes the Bluetooth SIG **Generic Health Sensor Service** (GHSS, `0x1840`). Bonding is triggered by the encrypted control-point access, so Android owns one pairing flow per connection. It uses `Live Health Observations` (`0x2B8B`, notifications) for vital observations and `GHS Control Point` (`0x2BF4`, write/indicate) to start or stop streaming. Generic Access (`0x1800`) and Generic Attribute (`0x1801`) are mandatory core services supplied by the BLE stack.
7. The service UUID is standard, not custom. The firmware publishes available MAX30102 and DS18B20 sensor observations once per second after an encrypted client subscribes and writes `0x01` to the control point. Write `0x02` to stop the stream.
8. Control-point writes require link encryption (`WRITE_ENC`), so a client must complete pairing/encryption before it can start or stop telemetry.
9. Verify pairing, encryption, bonded reconnection, service discovery for `0x1840`, notification subscription for `0x2B8B`, control-point indication subscription for `0x2BF4`, available observations after `0x01`, stream stop after `0x02`, and sensor removal and reconnection.

## Current state

The ESP-IDF firmware reads a MAX30102 on I²C SDA GPIO6 and SCL GPIO7 and a separately powered DS18B20 on GPIO2. The SH1106 OLED at address `0x3C` shares the same I²C bus and displays `--` for unavailable readings. The earlier prototype used GPIO4 for the DS18B20; GPIO2 avoids putting its pull-up on an ESP32-C6 strapping pin. The DS18B20 data line requires a 4.7 kΩ pull-up to 3.3 V. Confirm the MAX30102 breakout's supply and logic levels before wiring it; bare MAX30102 chips do not accept 3.3 V logic directly. ECG is not included in this firmware.

Heart rate and SpO₂ are prototype estimates from the earlier sensor code, not clinically validated measurements. No reading is transmitted for a metric when it is unavailable or stale. The sensors, OLED, and real-sensor-to-dashboard path have been demonstrated. The DS18B20 responds to warming and cooling, but its accuracy has not been compared against a reference thermometer. These results do not establish clinical accuracy.

Set `ESP32_SENSOR_MODE=real` in the phone build for this firmware. The phone cannot verify the source setting. The optional app-generated abnormal demo is separately identified as simulated; the research models are not validated for real sensor readings.
