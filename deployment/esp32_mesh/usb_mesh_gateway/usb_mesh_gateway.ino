/*
 * MyFarm — USB-Plugged ESP32 ESP-NOW Mesh Root Gateway
 *
 * Plug this ESP32 into your MyFarm Linux Workstation USB port (/dev/ttyUSB0).
 * - Emits `{"kind":"gateway_hello","role":"mesh_gateway","mac":"..."}` on boot,
 *   every 3s, and immediately when queried with `PING\n`, so the Workstation
 *   always distinguishes the Mesh Gateway from new field sensor/valve boards.
 * - Bridges native ESP-NOW multi-hop mesh <-> USB Serial JSON in both directions.
 */

#include <Arduino.h>
#include <ArduinoJson.h>
#include <WiFi.h>
#include <esp_now.h>
#include <esp_wifi.h>

#ifndef MYFARM_FARM_ID
#define MYFARM_FARM_ID "farm_myfarm"
#endif

static const uint8_t MESH_CHANNEL     = 1;
static const uint8_t MESH_TTL         = 5;
static const uint8_t BROADCAST_MAC[6] = {0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF};

struct MeshPacket {
  uint32_t msgId;
  uint8_t ttl;
  char json[235];
};

static uint32_t seenMsgIds[32] = {0};
static uint8_t seenCursor = 0;
static uint32_t seqCounter = 0;
static uint32_t lastBeaconMs = 0;

volatile bool hasIncoming = false;
MeshPacket incomingCopy;
String serialLine;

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

void emitGatewayHello() {
  JsonDocument doc;
  doc["kind"] = "gateway_hello";
  doc["role"] = "mesh_gateway";
  doc["farmId"] = MYFARM_FARM_ID;
  doc["mac"] = WiFi.macAddress();
  doc["channel"] = MESH_CHANNEL;
  String out;
  serializeJson(doc, out);
  Serial.println(out);
}

void onEspNowRecv(const esp_now_recv_info_t* info, const uint8_t* data, int len) {
  (void)info;
  if (len != (int)sizeof(MeshPacket)) return;
  MeshPacket pkt;
  memcpy(&pkt, data, sizeof(MeshPacket));
  pkt.json[sizeof(pkt.json) - 1] = '\0';

  if (alreadySeen(pkt.msgId)) return;
  markSeen(pkt.msgId);

  if (!hasIncoming) {
    memcpy(&incomingCopy, &pkt, sizeof(MeshPacket));
    hasIncoming = true;
  }
}

void setup() {
  Serial.begin(115200);
  delay(250);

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

  emitGatewayHello();
  lastBeaconMs = millis();
}

void loop() {
  if (hasIncoming) {
    Serial.println(incomingCopy.json);
    hasIncoming = false;
  }

  if (millis() - lastBeaconMs >= 3000) {
    lastBeaconMs = millis();
    emitGatewayHello();
  }

  while (Serial.available()) {
    char c = (char)Serial.read();
    if (c == '\n') {
      serialLine.trim();
      if (serialLine == "PING") {
        emitGatewayHello();
      } else if (serialLine.startsWith("{")) {
        MeshPacket pkt;
        uint32_t deterministicId = 0;
        JsonDocument cmdDoc;
        if (deserializeJson(cmdDoc, serialLine) == DeserializationError::Ok) {
          deterministicId = cmdDoc["cmdId"] | (uint32_t)0;
        }
        pkt.msgId = deterministicId != 0
            ? deterministicId
            : ((uint32_t)esp_random() ^ (++seqCounter));
        pkt.ttl = MESH_TTL;
        strncpy(pkt.json, serialLine.c_str(), sizeof(pkt.json) - 1);
        pkt.json[sizeof(pkt.json) - 1] = '\0';
        markSeen(pkt.msgId);
        esp_now_send(BROADCAST_MAC, reinterpret_cast<const uint8_t*>(&pkt), sizeof(pkt));
      }
      serialLine = "";
    } else if (c != '\r') {
      serialLine += c;
    }
  }
}
