#!/usr/bin/env python3
"""
MyFarm Workstation Auto-Discovering USB Mesh Gateway <-> Mosquitto MQTT Bridge

Single telemetry bus — publishes EVERYTHING to Mosquitto (:1883):
  - Gateway Heartbeat : myfarm/<farmId>/gateway/heartbeat (retained + LWT offline)
  - Sensor Telemetry  : myfarm/<farmId>/sensor/<assetId>/telemetry (retained)
  - Valve State       : myfarm/<farmId>/valve/<assetId>/state (retained)
  - Valve Commands    : subscribes to myfarm/+/valve/+/cmd -> Mesh downlink

Acquires an exclusive non-blocking `flock` on the Gateway USB port so MyFarm's
USB Node Provisioner never collides with or overwrites the active Gateway.
"""

from __future__ import annotations

import fcntl
import glob
import json
import os
import select
import struct
import termios
import time
from typing import Any

import paho.mqtt.client as mqtt
import serial

EXPLICIT_PORT = os.environ.get("MYFARM_SERIAL_PORT", "").strip()
FARM_ID = os.environ.get("MYFARM_FARM_ID", "farm_myfarm")
BAUD_RATE = int(os.environ.get("MYFARM_BAUD_RATE", "115200"))
MQTT_HOST = os.environ.get("MYFARM_MQTT_HOST", "127.0.0.1")
MQTT_PORT = int(os.environ.get("MYFARM_MQTT_PORT", "1883"))


def _now_iso() -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


def _probe_port_for_gateway(port: str) -> dict[str, Any] | None:
    """Return gateway_hello JSON if this port is an unlocked Mesh Root Gateway."""
    fd = -1
    try:
        fd = os.open(port, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return None

        attrs = termios.tcgetattr(fd)
        attrs[0] = attrs[1] = attrs[3] = 0
        attrs[2] = termios.CS8 | termios.CREAD | termios.CLOCAL
        attrs[4] = attrs[5] = termios.B115200
        termios.tcsetattr(fd, termios.TCSANOW, attrs)
        fcntl.ioctl(fd, termios.TIOCMBIC, struct.pack("I", 0x002 | 0x004))

        try:
            os.write(fd, b"PING\n")
        except Exception:
            pass

        deadline = time.time() + 1.5
        buf = ""
        while time.time() < deadline:
            r, _, _ = select.select([fd], [], [], 0.25)
            if not r:
                continue
            chunk = os.read(fd, 1024).decode("utf-8", errors="ignore")
            if not chunk:
                continue
            buf += chunk
            while "\n" in buf:
                line, buf = buf.split("\n", 1)
                line = line.strip()
                if not line.startswith("{"):
                    continue
                try:
                    doc = json.loads(line)
                except Exception:
                    continue
                if doc.get("kind") == "gateway_hello":
                    return doc
        return None
    except Exception:
        return None
    finally:
        if fd >= 0:
            os.close(fd)


def _discover_gateway_port() -> tuple[str | None, dict[str, Any] | None]:
    if EXPLICIT_PORT and os.path.exists(EXPLICIT_PORT):
        hello = _probe_port_for_gateway(EXPLICIT_PORT)
        return EXPLICIT_PORT, hello

    candidates = sorted(glob.glob("/dev/ttyUSB*") + glob.glob("/dev/ttyACM*"))
    for port in candidates:
        hello = _probe_port_for_gateway(port)
        if hello is not None:
            return port, hello
    return None, None


def main() -> None:
    active_ser: serial.Serial | None = None
    seen_nodes: set[str] = set()
    packets_received = 0
    last_heartbeat_at: str | None = None
    last_packet_at: str | None = None
    gw_farm_id = FARM_ID

    heartbeat_topic = f"myfarm/{gw_farm_id}/gateway/heartbeat"

    client = mqtt.Client(
        mqtt.CallbackAPIVersion.VERSION2, client_id="myfarm-serial-bridge"
    )
    # MQTT Last Will & Testament: if the bridge crashes or disconnects, Mosquitto
    # immediately publishes offline status to all subscribers (Settings, MCP, Bots).
    client.will_set(
        heartbeat_topic,
        payload=json.dumps(
            {
                "kind": "gateway_heartbeat",
                "status": "offline",
                "reason": "bridge_disconnected",
                "updatedAt": _now_iso(),
            }
        ),
        qos=1,
        retain=True,
    )

    def publish_heartbeat(
        *,
        status: str,
        port: str | None = None,
        mac: str | None = None,
        channel: int | None = None,
    ) -> None:
        payload = {
            "kind": "gateway_heartbeat",
            "farmId": gw_farm_id,
            "status": status,
            "port": port,
            "mac": mac,
            "channel": channel,
            "nodesSeen": len(seen_nodes),
            "packetsReceived": packets_received,
            "lastHeartbeatAt": last_heartbeat_at,
            "lastPacketAt": last_packet_at,
            "updatedAt": _now_iso(),
        }
        client.publish(
            f"myfarm/{gw_farm_id}/gateway/heartbeat",
            json.dumps(payload),
            qos=0,
            retain=True,
        )

    def on_connect(
        c: mqtt.Client, userdata: Any, flags: Any, rc: Any, props: Any = None
    ) -> None:
        print(f"[SerialBridge] Connected to Mosquitto {MQTT_HOST}:{MQTT_PORT} (rc={rc})")
        c.subscribe("myfarm/+/valve/+/cmd")

    def on_message(c: mqtt.Client, userdata: Any, msg: mqtt.MQTTMessage) -> None:
        if active_ser is None or not active_ser.is_open:
            return
        try:
            parts = msg.topic.split("/")
            asset_id = parts[3] if len(parts) >= 5 else ""
            data = json.loads(msg.payload.decode("utf-8"))
            data["kind"] = "valve_cmd"
            if asset_id and "assetId" not in data:
                data["assetId"] = asset_id
            line = json.dumps(data) + "\n"
            active_ser.write(line.encode("utf-8"))
            print(f"[SerialBridge] Downlink -> Mesh: {line.strip()}")
        except Exception as exc:
            print(f"[SerialBridge] Downlink error: {exc}")

    client.on_connect = on_connect
    client.on_message = on_message
    client.connect_async(MQTT_HOST, MQTT_PORT, keepalive=30)
    client.loop_start()

    try:
        while True:
            port, hello = _discover_gateway_port()
            if port is None:
                publish_heartbeat(status="offline")
                time.sleep(3.0)
                continue

            gw_mac = hello.get("mac") if hello else None
            gw_channel = hello.get("channel", 1) if hello else 1
            if hello and hello.get("farmId"):
                gw_farm_id = hello["farmId"]

            try:
                ser = serial.Serial()
                ser.port = port
                ser.baudrate = BAUD_RATE
                ser.timeout = 1.0
                ser.dtr = False
                ser.rts = False
                ser.open()
                fcntl.flock(ser.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
                active_ser = ser
                last_heartbeat_at = _now_iso()
                publish_heartbeat(
                    status="online",
                    port=port,
                    mac=gw_mac,
                    channel=gw_channel,
                )
                print(
                    f"[SerialBridge] Gateway online on {port} (MAC={gw_mac}, ch={gw_channel})"
                )

                while True:
                    raw = ser.readline().decode("utf-8", errors="ignore").strip()
                    if not raw.startswith("{"):
                        continue
                    try:
                        doc = json.loads(raw)
                    except json.JSONDecodeError:
                        continue

                    kind = doc.get("kind", "sensor")
                    if kind == "gateway_hello":
                        gw_mac = doc.get("mac") or gw_mac
                        gw_channel = doc.get("channel", gw_channel)
                        if doc.get("farmId"):
                            gw_farm_id = doc["farmId"]
                        last_heartbeat_at = _now_iso()
                        publish_heartbeat(
                            status="online",
                            port=port,
                            mac=gw_mac,
                            channel=gw_channel,
                        )
                        continue
                    if kind == "boot_i2c":
                        continue

                    farm_id = doc.get("farmId", gw_farm_id)
                    asset_id = doc.get("assetId", "unknown_asset")
                    node_mac = doc.get("mac")
                    if node_mac:
                        seen_nodes.add(node_mac)
                    packets_received += 1
                    last_packet_at = _now_iso()
                    doc["receivedAt"] = last_packet_at

                    if kind == "valve_state":
                        topic = f"myfarm/{farm_id}/valve/{asset_id}/state"
                    else:
                        topic = f"myfarm/{farm_id}/sensor/{asset_id}/telemetry"

                    client.publish(topic, json.dumps(doc), qos=0, retain=True)
                    publish_heartbeat(
                        status="online",
                        port=port,
                        mac=gw_mac,
                        channel=gw_channel,
                    )
                    print(f"[SerialBridge] Uplink {topic} -> {doc}")
            except (serial.SerialException, OSError) as exc:
                print(f"[SerialBridge] Gateway disconnected on {port}: {exc}")
            finally:
                if active_ser is not None:
                    try:
                        active_ser.close()
                    except Exception:
                        pass
                    active_ser = None
                publish_heartbeat(status="offline")
                time.sleep(2.0)
    except KeyboardInterrupt:
        print("[SerialBridge] Stopping...")
    finally:
        publish_heartbeat(status="offline")
        time.sleep(0.2)
        client.loop_stop()
        client.disconnect()


if __name__ == "__main__":
    main()
