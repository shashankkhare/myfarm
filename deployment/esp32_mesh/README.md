# MyFarm ESP32 Mesh (Unified Field Node + USB Root Gateway)

Zero extra LoRa hardware — uses **one unified firmware** (`myfarm_field_node.ino`) for every field ESP32 (LilyGO TTGO T-Higrow or regular ESP32 DevKit). Enable only the peripherals attached (`HAS_SOIL_SENSOR`, `HAS_DHT11`, `HAS_BATTERY_ADC`, `HAS_VALVE_RELAY`) — anything unconnected or disabled is automatically ignored.

## 1. Quick Single-Board Test (Your LilyGO TTGO T-Higrow on `/dev/ttyUSB0`)
1. Open Arduino IDE and install:
   - Board: **ESP32** (`ESP32 Dev Module`)
   - Libraries: `painlessMesh`, `ArduinoJson`, `DHT sensor library`, `Adafruit Unified Sensor`
2. Open `myfarm_field_node/myfarm_field_node.ino` (defaults to `IS_T_HIGROW true`, `HAS_VALVE_RELAY false`), select port **`/dev/ttyUSB0`** (`115200` baud), and click **Upload**.
3. Run the workstation Serial ↔ MQTT bridge:
   ```bash
   pip install pyserial paho-mqtt
   python deployment/esp32_mesh/serial_mqtt_bridge.py
   ```
4. Live Soil Moisture, Humidity, Temperature, and Battery readings stream immediately to `myfarm/<farmId>/sensor/<assetId>/telemetry` (readable by MyFarm MCP & Ollama English Bots).

## 2. Full Multi-Hop Farm Mesh
1. Flash `usb_mesh_gateway/usb_mesh_gateway.ino` onto **1 ESP32** and plug it into your MyFarm Workstation USB port (`/dev/ttyUSB0`).
2. Flash the **same** `myfarm_field_node/myfarm_field_node.ino` onto every field ESP32 — just set `ASSET_ID`, `LOCATION_NODE_ID`, `IS_T_HIGROW`, and `HAS_VALVE_RELAY` (`true` if a solenoid relay is attached; `false` if sensor-only).
3. Keep `serial_mqtt_bridge.py` running on the workstation — all nodes hop automatically across `MYFARM_MESH`, and valve commands route back down to matching nodes (with a built-in 30-min hardware failsafe shutoff).

## 3. Running Multiple Gateways (Multi-USB or Multi-Zone over LAN)
`serial_mqtt_bridge.py` automatically discovers **all** connected USB Mesh Gateways (`/dev/ttyUSB*`, `/dev/ttyACM*`) on the same machine, and multiple zone bridges (e.g., Barn Pi, Greenhouse Pi, Workstation) can connect concurrently to the same Mosquitto MQTT broker:

```bash
# Example: remote Greenhouse zone gateway pointing to the workstation Mosquitto broker
export MYFARM_MQTT_HOST="192.168.1.50"
export MYFARM_GATEWAY_ID="gw_greenhouse_1"
export MYFARM_GATEWAY_NAME="Greenhouse Gateway"
export MYFARM_GATEWAY_ZONE="Greenhouse North"
python deployment/esp32_mesh/serial_mqtt_bridge.py
```

- Each gateway publishes its own retained heartbeat to `myfarm/<farmId>/gateway/<gatewayId>/heartbeat`.
- Uplink telemetry is tagged with `gatewayId`, and downlink valve commands include a deterministic 32-bit `cmdId` so overlapping gateways deduplicate cleanly on the ESP-NOW mesh.
