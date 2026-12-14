/*
 * MyFarm — Unified ESP32 Field Node Firmware (Auto-Detect Sensors + Optional Valve)
 *
 * ONE sketch for every field ESP32 on your farm (all LilyGO TTGO T-Higrow
 * revisions OR standard ESP32 DevKit):
 *   - Native Espressif ESP-NOW Multi-Hop Mesh (TTL flood + deduplication)
 *   - Automatic I2C bus scan & sensor detection:
 *       * BME280 (0x76 / 0x77)  -> temp_c, humidity, pressure_hpa
 *       * SHT30/31/35 (0x44/45) -> temp_c, humidity
 *       * DHT12 I2C (0x5C)      -> temp_c, humidity
 *       * BH1750 (0x23)         -> lux (ambient light)
 *   - DHT11 1-wire fallback (GPIO 16 on T-Higrow / GPIO 4 on DevKit)
 *   - Capacitive Soil Moisture probe (ADC1) + Battery voltage
 *   - Optional Solenoid Valve Relay with hard 30-min `millis()` failsafe timer
 *   - Any unconnected/disabled sensor or valve is safely ignored!
 */

#include <Arduino.h>
#include <Adafruit_BME280.h>
#include <ArduinoJson.h>
#include <DHT.h>
#include <WiFi.h>
#include <Wire.h>
#include <esp_now.h>
#include <esp_wifi.h>

// ============================================================================
// 1. Node Identity (overridable via arduino-cli build flags during USB register)
// ============================================================================
#ifndef MYFARM_FARM_ID
#define MYFARM_FARM_ID "farm_myfarm"
#endif
#ifndef MYFARM_ASSET_ID
#define MYFARM_ASSET_ID "asset_node_bed1"
#endif
#ifndef MYFARM_LOCATION_ID
#define MYFARM_LOCATION_ID "loc_bed_1"
#endif

static const char* FARM_ID          = MYFARM_FARM_ID;
static const char* ASSET_ID         = MYFARM_ASSET_ID;
static const char* LOCATION_NODE_ID = MYFARM_LOCATION_ID;
static const uint8_t MESH_CHANNEL   = 1;
static const uint8_t MESH_TTL       = 5;  // max multi-hop relays across farm

// ============================================================================
// 2. Board Profile & Attached Peripherals
// ============================================================================
#ifndef IS_T_HIGROW
#define IS_T_HIGROW       1   // 1 = LilyGO TTGO T-Higrow; 0 = standard ESP32 DevKit
#endif
#ifndef HAS_SOIL_SENSOR
#define HAS_SOIL_SENSOR   1
#endif
#ifndef HAS_DHT11
#define HAS_DHT11         1
#endif
#ifndef HAS_I2C_AUTO
#define HAS_I2C_AUTO      1   // auto-detects BME280, SHT3x, DHT12, BH1750
#endif
#ifndef HAS_BATTERY_ADC
#define HAS_BATTERY_ADC   1
#endif
#ifndef HAS_VALVE_RELAY
#define HAS_VALVE_RELAY   0   // set 1 if a 5V relay / solenoid valve is wired
#endif

#if IS_T_HIGROW
  static const int POWER_CTRL_PIN  = 4;   // T-Higrow sensor power enable
  static const int DHT_PIN         = 16;  // T-Higrow DHT11 pin
  static const int SOIL_ADC_PIN    = 32;  // T-Higrow capacitive soil probe (ADC1)
  static const int BAT_ADC_PIN     = 33;  // T-Higrow battery divider
  static const int I2C_SDA_PIN     = 25;  // T-Higrow I2C SDA
  static const int I2C_SCL_PIN     = 26;  // T-Higrow I2C SCL
  static const int VALVE_RELAY_PIN = 17;  // optional external relay pin
#else
  static const int POWER_CTRL_PIN  = -1;
  static const int DHT_PIN         = 4;
  static const int SOIL_ADC_PIN    = 34;  // ADC1 (safe with Wi-Fi/ESP-NOW)
  static const int BAT_ADC_PIN     = 35;
  static const int I2C_SDA_PIN     = 21;
  static const int I2C_SCL_PIN     = 22;
  static const int VALVE_RELAY_PIN = 26;
#endif

// Soil calibration (higher ADC = drier soil on capacitive probes)
static const int SOIL_DRY_ADC = 3300;
static const int SOIL_WET_ADC = 1400;

// Valve relay safety settings
static const bool RELAY_ACTIVE_LOW     = true;
static const uint32_t MAX_DURATION_SEC = 1800; // hard 30-min failsafe auto-shutoff

static const uint32_t READ_INTERVAL_MS = 5000; // 5s for testing; 60000 in field

// ============================================================================
// Native ESP-NOW Multi-Hop Mesh Framing (<= 250 bytes per frame)
// ============================================================================
static const uint8_t BROADCAST_MAC[6] = {0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF};

struct MeshPacket {
  uint32_t msgId;
  uint8_t ttl;
  char json[235];
};

static uint32_t seenMsgIds[32] = {0};
static uint8_t seenCursor = 0;

bool alreadySeen(uint32_t id) {
  for (int i = 0; i < 32; i++) {
    if (seenMsgIds[i] == id) return true;
  }
  return false;
}

void markSeen(uint32_t id) {
  seenMsgIds[seenCursor] = id;
  seenCursor = (seenCursor + 1) % 32;
}

// ============================================================================
// Auto-Detected Sensor State
// ============================================================================
#if HAS_DHT11
DHT dhtPrimary(DHT_PIN, DHT11);
#if IS_T_HIGROW
DHT dhtAlt(22, DHT11); // Original LilyGO T-Higrow Rev 1 puts DHT11 on GPIO 22
#endif
#endif

Adafruit_BME280 bme;
bool hasBme280 = false;
uint8_t sht3xAddr = 0;
bool hasDht12 = false;
bool hasBh1750 = false;

bool valveOpen = false;
uint32_t valveCloseAtMs = 0;
uint32_t lastReadMs = 0;
uint32_t seqCounter = 0;

volatile bool hasPendingMsg = false;
MeshPacket pendingPacket;

bool i2cProbe(uint8_t addr) {
  Wire.beginTransmission(addr);
  return Wire.endTransmission() == 0;
}

bool readSht3x(uint8_t addr, float& tempC, float& humidity) {
  Wire.beginTransmission(addr);
  Wire.write(0x2C);
  Wire.write(0x06);
  if (Wire.endTransmission() != 0) return false;
  delay(15);
  if (Wire.requestFrom((int)addr, 6) != 6) return false;
  uint16_t rawT = ((uint16_t)Wire.read() << 8) | Wire.read();
  Wire.read(); // CRC
  uint16_t rawH = ((uint16_t)Wire.read() << 8) | Wire.read();
  Wire.read(); // CRC
  tempC = -45.0f + 175.0f * ((float)rawT / 65535.0f);
  humidity = 100.0f * ((float)rawH / 65535.0f);
  return true;
}

bool readDht12(float& tempC, float& humidity) {
  Wire.beginTransmission(0x5C);
  Wire.write(0x00);
  if (Wire.endTransmission() != 0) return false;
  if (Wire.requestFrom(0x5C, 5) != 5) return false;
  uint8_t b[5];
  for (int i = 0; i < 5; i++) b[i] = Wire.read();
  if (((b[0] + b[1] + b[2] + b[3]) & 0xFF) != b[4]) return false;
  humidity = b[0] + (b[1] * 0.1f);
  tempC = (b[2] & 0x7F) + (b[3] * 0.1f);
  if (b[2] & 0x80) tempC = -tempC;
  return true;
}

bool readBh1750(float& lux) {
  Wire.beginTransmission(0x23);
  Wire.write(0x10); // Continuous H-Resolution mode
  if (Wire.endTransmission() != 0) return false;
  delay(120);
  if (Wire.requestFrom(0x23, 2) != 2) return false;
  uint16_t raw = ((uint16_t)Wire.read() << 8) | Wire.read();
  lux = raw / 1.2f;
  return true;
}

void detectI2cSensors() {
#if HAS_I2C_AUTO
  Wire.begin(I2C_SDA_PIN, I2C_SCL_PIN);
  delay(50);

  String foundList;
  for (uint8_t addr = 0x03; addr <= 0x77; addr++) {
    if (i2cProbe(addr)) {
      if (foundList.length() > 0) foundList += ",";
      char buf[8];
      snprintf(buf, sizeof(buf), "0x%02X", addr);
      foundList += buf;
    }
  }

  if (i2cProbe(0x76) && bme.begin(0x76, &Wire)) {
    hasBme280 = true;
  } else if (i2cProbe(0x77) && bme.begin(0x77, &Wire)) {
    hasBme280 = true;
  }

  if (i2cProbe(0x44)) {
    sht3xAddr = 0x44;
  } else if (i2cProbe(0x45)) {
    sht3xAddr = 0x45;
  }

  if (i2cProbe(0x5C)) {
    float t, h;
    if (readDht12(t, h)) {
      hasDht12 = true;
    }
  }

  if (i2cProbe(0x23)) {
    hasBh1750 = true;
  }

  JsonDocument info;
  info["kind"] = "boot_i2c";
  info["assetId"] = ASSET_ID;
  info["i2c_addrs"] = foundList;
  info["bme280"] = hasBme280;
  info["sht3x"] = (sht3xAddr != 0);
  info["dht12"] = hasDht12;
  info["bh1750"] = hasBh1750;
  String line;
  serializeJson(info, line);
  Serial.println(line);
#endif
}

void sendMeshJson(const String& payload) {
  MeshPacket pkt;
  pkt.msgId = ((uint32_t)esp_random() ^ (++seqCounter));
  pkt.ttl = MESH_TTL;
  strncpy(pkt.json, payload.c_str(), sizeof(pkt.json) - 1);
  pkt.json[sizeof(pkt.json) - 1] = '\0';
  markSeen(pkt.msgId);

  Serial.println(payload);
  esp_now_send(BROADCAST_MAC, reinterpret_cast<const uint8_t*>(&pkt), sizeof(pkt));
}

void onEspNowRecv(const esp_now_recv_info_t* info, const uint8_t* data, int len) {
  (void)info;
  if (len != (int)sizeof(MeshPacket)) return;
  MeshPacket incoming;
  memcpy(&incoming, data, sizeof(MeshPacket));
  incoming.json[sizeof(incoming.json) - 1] = '\0';

  if (alreadySeen(incoming.msgId)) return;
  markSeen(incoming.msgId);

  if (incoming.ttl > 1) {
    incoming.ttl -= 1;
    esp_now_send(BROADCAST_MAC, reinterpret_cast<const uint8_t*>(&incoming), sizeof(incoming));
  }

  if (!hasPendingMsg) {
    memcpy(&pendingPacket, &incoming, sizeof(MeshPacket));
    hasPendingMsg = true;
  }
}

#if HAS_SOIL_SENSOR
int readSoilRaw() {
  long sum = 0;
  for (int i = 0; i < 8; i++) {
    sum += analogRead(SOIL_ADC_PIN);
    delay(5);
  }
  return (int)(sum / 8);
}

float soilRawToPercent(int raw) {
  float pct = 100.0f * (float)(SOIL_DRY_ADC - raw) / (float)(SOIL_DRY_ADC - SOIL_WET_ADC);
  return constrain(pct, 0.0f, 100.0f);
}
#endif

#if HAS_BATTERY_ADC
float readBatteryPercent() {
  int raw = analogRead(BAT_ADC_PIN);
  float volts = (raw / 4095.0f) * 3.3f * 2.0f * 1.1f;
  float pct = (volts - 3.3f) / (4.2f - 3.3f) * 100.0f;
  return constrain(pct, 0.0f, 100.0f);
}
#endif

#if HAS_VALVE_RELAY
void setValveRelay(bool open) {
  valveOpen = open;
  if (RELAY_ACTIVE_LOW) {
    digitalWrite(VALVE_RELAY_PIN, open ? LOW : HIGH);
  } else {
    digitalWrite(VALVE_RELAY_PIN, open ? HIGH : LOW);
  }
}

void publishValveState(const char* reason) {
  JsonDocument doc;
  doc["kind"] = "valve_state";
  doc["farmId"] = FARM_ID;
  doc["assetId"] = ASSET_ID;
  doc["locationNodeId"] = LOCATION_NODE_ID;
  doc["state"] = valveOpen ? "OPEN" : "CLOSED";
  doc["remainingSec"] =
      (valveOpen && valveCloseAtMs > millis()) ? (valveCloseAtMs - millis()) / 1000 : 0;
  doc["reason"] = reason;
  String payload;
  serializeJson(doc, payload);
  sendMeshJson(payload);
}
#endif

void publishSensorReading() {
  JsonDocument doc;
  doc["kind"] = "sensor";
  doc["role"] = "field_node";
  doc["farmId"] = FARM_ID;
  doc["assetId"] = ASSET_ID;
  doc["locationNodeId"] = LOCATION_NODE_ID;
  doc["mac"] = WiFi.macAddress();

#if HAS_SOIL_SENSOR
  int raw = readSoilRaw();
  doc["soil_raw"] = raw;
  doc["soil_moisture"] = round(soilRawToPercent(raw) * 10.0f) / 10.0f;
#endif

  float tempC = NAN;
  float humidity = NAN;

  if (hasBme280) {
    tempC = bme.readTemperature();
    humidity = bme.readHumidity();
    float pressure = bme.readPressure() / 100.0f;
    if (!isnan(pressure)) {
      doc["pressure_hpa"] = round(pressure * 10.0f) / 10.0f;
    }
  } else if (sht3xAddr != 0) {
    readSht3x(sht3xAddr, tempC, humidity);
  } else if (hasDht12) {
    readDht12(tempC, humidity);
  }

#if HAS_DHT11
  if (isnan(tempC) && isnan(humidity)) {
    humidity = dhtPrimary.readHumidity();
    tempC = dhtPrimary.readTemperature();
#if IS_T_HIGROW
    if (isnan(tempC) && isnan(humidity)) {
      humidity = dhtAlt.readHumidity();
      tempC = dhtAlt.readTemperature();
    }
#endif
  }
#endif

  if (!isnan(humidity)) {
    doc["humidity"] = round(humidity * 10.0f) / 10.0f;
  }
  if (!isnan(tempC)) {
    doc["temp_c"] = round(tempC * 10.0f) / 10.0f;
  }

  if (hasBh1750) {
    float lux = NAN;
    if (readBh1750(lux) && !isnan(lux)) {
      doc["lux"] = round(lux * 10.0f) / 10.0f;
    }
  }

#if HAS_BATTERY_ADC
  doc["battery"] = round(readBatteryPercent());
#endif

#if HAS_VALVE_RELAY
  doc["valve_state"] = valveOpen ? "OPEN" : "CLOSED";
#endif

  String payload;
  serializeJson(doc, payload);
  sendMeshJson(payload);
}

void handleIncomingJson(const char* rawJson) {
#if HAS_VALVE_RELAY
  JsonDocument doc;
  if (deserializeJson(doc, rawJson) != DeserializationError::Ok) return;
  if (String(doc["kind"] | "") != "valve_cmd") return;
  if (String(doc["assetId"] | "") != ASSET_ID) return;

  String state = String(doc["state"] | "CLOSED");
  state.toUpperCase();
  if (state == "OPEN") {
    uint32_t dur = doc["durationSec"] | 300;
    dur = constrain(dur, 5UL, MAX_DURATION_SEC);
    valveCloseAtMs = millis() + (dur * 1000UL);
    setValveRelay(true);
    publishValveState("cmd_open");
  } else {
    valveCloseAtMs = 0;
    setValveRelay(false);
    publishValveState("cmd_close");
  }
#else
  (void)rawJson;
#endif
}

void setup() {
  Serial.begin(115200);
  delay(300);

  if (POWER_CTRL_PIN >= 0) {
    pinMode(POWER_CTRL_PIN, OUTPUT);
    digitalWrite(POWER_CTRL_PIN, HIGH);
    delay(600);
  }

  analogReadResolution(12);

#if HAS_DHT11
  dhtPrimary.begin();
#if IS_T_HIGROW
  dhtAlt.begin();
#endif
#endif

  detectI2cSensors();

#if HAS_VALVE_RELAY
  pinMode(VALVE_RELAY_PIN, OUTPUT);
  setValveRelay(false);
#endif

  WiFi.mode(WIFI_STA);
  esp_wifi_set_channel(MESH_CHANNEL, WIFI_SECOND_CHAN_NONE);
  if (esp_now_init() == ESP_OK) {
    esp_now_register_recv_cb(onEspNowRecv);
    esp_now_peer_info_t peerInfo = {};
    memcpy(peerInfo.peer_addr, BROADCAST_MAC, 6);
    peerInfo.channel = MESH_CHANNEL;
    peerInfo.encrypt = false;
    esp_now_add_peer(&peerInfo);
  }

  publishSensorReading();
  lastReadMs = millis();
}

void loop() {
  if (Serial.available()) {
    String cmd = Serial.readStringUntil('\n');
    cmd.trim();
    if (cmd == "PING") {
      publishSensorReading();
    }
  }

  if (hasPendingMsg) {
    char copy[235];
    strncpy(copy, pendingPacket.json, sizeof(copy));
    hasPendingMsg = false;
    handleIncomingJson(copy);
  }

  if (millis() - lastReadMs >= READ_INTERVAL_MS) {
    lastReadMs = millis();
    publishSensorReading();
  }

#if HAS_VALVE_RELAY
  if (valveOpen && valveCloseAtMs > 0 && (int32_t)(millis() - valveCloseAtMs) >= 0) {
    valveCloseAtMs = 0;
    setValveRelay(false);
    publishValveState("failsafe_timeout");
  }
#endif
}
