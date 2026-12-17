#!/usr/bin/env python3
"""
MyFarm Multi-Gateway Auto-Discovering USB Mesh Gateway <-> Mosquitto MQTT Bridge

Supports:
  1. Multiple USB Mesh Gateways plugged into the same workstation (auto-discovered
     across /dev/ttyUSB* and /dev/ttyACM*, one worker thread per gateway).
  2. Multiple remote zone bridges (e.g., Barn Pi, Greenhouse Pi, Workstation)
     connecting concurrently to the same Mosquitto broker using unique client IDs.

Single telemetry bus — publishes EVERYTHING to Mosquitto (:1883):
  - Per-Gateway Heartbeat : myfarm/<farmId>/gateway/<gatewayId>/heartbeat (retained)
  - Sensor Telemetry      : myfarm/<farmId>/sensor/<assetId>/telemetry (retained)
  - Valve State           : myfarm/<farmId>/valve/<assetId>/state (retained)
  - Valve Commands        : subscribes to myfarm/+/valve/+/cmd -> Mesh downlink

Acquires an exclusive non-blocking `flock` on each Gateway USB port so MyFarm's
USB Node Provisioner never collides with or overwrites any active Gateway.
"""

from __future__ import annotations

import fcntl
import glob
import json
import os
import select
import socket
import struct
import termios
import threading
import time
import zlib
from dataclasses import dataclass, field
from typing import Any

import paho.mqtt.client as mqtt
import serial

# Optional comma-separated list of explicit serial ports (empty = auto-discover all)
EXPLICIT_PORTS = [
    p.strip()
    for p in os.environ.get("MYFARM_SERIAL_PORT", "").split(",")
    if p.strip()
]
FARM_ID = os.environ.get("MYFARM_FARM_ID", "farm_myfarm")
BAUD_RATE = int(os.environ.get("MYFARM_BAUD_RATE", "115200"))
MQTT_HOST = os.environ.get("MYFARM_MQTT_HOST", "127.0.0.1")
MQTT_PORT = int(os.environ.get("MYFARM_MQTT_PORT", "1883"))
GATEWAY_ID_OVERRIDE = os.environ.get("MYFARM_GATEWAY_ID", "").strip()
GATEWAY_NAME = os.environ.get("MYFARM_GATEWAY_NAME", "").strip()
GATEWAY_ZONE = os.environ.get("MYFARM_GATEWAY_ZONE", "").strip()
BRIDGE_HOST = socket.gethostname()
BRIDGE_CLIENT_ID = os.environ.get(
    "MYFARM_BRIDGE_CLIENT_ID", f"myfarm-bridge-{BRIDGE_HOST}-{os.getpid()}"
)
ASSET_ROUTE_TTL_SEC = int(os.environ.get("MYFARM_ASSET_ROUTE_TTL_SEC", "600"))


def _now_iso() -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


def _derive_gateway_id(port: str, mac: str | None) -> str:
    if GATEWAY_ID_OVERRIDE and len(EXPLICIT_PORTS) <= 1:
        return GATEWAY_ID_OVERRIDE
    if mac:
        clean_mac = mac.lower().replace(":", "").replace("-", "")
        if clean_mac:
            return f"gw_{clean_mac}"
    port_slug = os.path.basename(port).replace(".", "_")
    return f"gw_{BRIDGE_HOST}_{port_slug}"


def _deterministic_cmd_id(data: dict[str, Any], asset_id: str) -> int:
    existing = data.get("cmdId")
    if isinstance(existing, int) and existing > 0:
        return existing & 0xFFFFFFFF
    seed = (
        f"{asset_id}:{data.get('state', '')}:{data.get('durationSec', '')}:"
        f"{data.get('timestamp', int(time.time()))}"
    )
    crc = zlib.crc32(seed.encode("utf-8")) & 0xFFFFFFFF
    return crc if crc != 0 else 1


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


def _candidate_ports() -> list[str]:
    if EXPLICIT_PORTS:
        return [p for p in EXPLICIT_PORTS if os.path.exists(p)]
    return sorted(glob.glob("/dev/ttyUSB*") + glob.glob("/dev/ttyACM*"))


@dataclass
class GatewayWorker:
    port: str
    gateway_id: str
    farm_id: str
    mac: str | None = None
    channel: int = 1
    ser: serial.Serial | None = None
    seen_nodes: set[str] = field(default_factory=set)
    seen_assets_at: dict[str, float] = field(default_factory=dict)
    packets_received: int = 0
    last_heartbeat_at: str | None = None
    last_packet_at: str | None = None
    write_lock: threading.Lock = field(default_factory=threading.Lock)
    stop_event: threading.Event = field(default_factory=threading.Event)

    def heartbeat_topic(self) -> str:
        return f"myfarm/{self.farm_id}/gateway/{self.gateway_id}/heartbeat"

    def publish_heartbeat(
        self, client: mqtt.Client, *, status: str, reason: str | None = None
    ) -> None:
        payload: dict[str, Any] = {
            "kind": "gateway_heartbeat",
            "gatewayId": self.gateway_id,
            "name": GATEWAY_NAME or f"{BRIDGE_HOST} ({os.path.basename(self.port)})",
            "zone": GATEWAY_ZONE or None,
            "host": BRIDGE_HOST,
            "protocol": "espnow",
            "farmId": self.farm_id,
            "status": status,
            "port": self.port,
            "mac": self.mac,
            "channel": self.channel,
            "nodesSeen": len(self.seen_nodes),
            "packetsReceived": self.packets_received,
            "lastHeartbeatAt": self.last_heartbeat_at,
            "lastPacketAt": self.last_packet_at,
            "updatedAt": _now_iso(),
        }
        if reason:
            payload["reason"] = reason
        client.publish(
            self.heartbeat_topic(),
            json.dumps(payload),
            qos=0,
            retain=True,
        )

    def send_downlink(self, line: str) -> bool:
        with self.write_lock:
            if self.ser is None or not self.ser.is_open:
                return False
            self.ser.write(line.encode("utf-8"))
            return True


def main() -> None:
    workers_lock = threading.Lock()
    workers_by_port: dict[str, GatewayWorker] = {}
    stop_all = threading.Event()

    client = mqtt.Client(
        mqtt.CallbackAPIVersion.VERSION2, client_id=BRIDGE_CLIENT_ID
    )
    # Bridge-level LWT on a unique bridge status topic so other bridges are untouched.
    client.will_set(
        f"myfarm/{FARM_ID}/bridge/{BRIDGE_CLIENT_ID}/status",
        payload=json.dumps(
            {
                "kind": "bridge_status",
                "bridgeId": BRIDGE_CLIENT_ID,
                "host": BRIDGE_HOST,
                "status": "offline",
                "updatedAt": _now_iso(),
            }
        ),
        qos=1,
        retain=True,
    )

    def on_connect(
        c: mqtt.Client, userdata: Any, flags: Any, rc: Any, props: Any = None
    ) -> None:
        print(
            f"[SerialBridge:{BRIDGE_CLIENT_ID}] Connected to Mosquitto "
            f"{MQTT_HOST}:{MQTT_PORT} (rc={rc})"
        )
        c.subscribe("myfarm/+/valve/+/cmd")
        c.publish(
            f"myfarm/{FARM_ID}/bridge/{BRIDGE_CLIENT_ID}/status",
            json.dumps(
                {
                    "kind": "bridge_status",
                    "bridgeId": BRIDGE_CLIENT_ID,
                    "host": BRIDGE_HOST,
                    "status": "online",
                    "updatedAt": _now_iso(),
                }
            ),
            qos=1,
            retain=True,
        )

    def _select_target_workers(
        asset_id: str, target_gateway_id: str | None
    ) -> list[GatewayWorker]:
        with workers_lock:
            active = [
                w for w in workers_by_port.values() if w.ser is not None and w.ser.is_open
            ]
        if not active:
            return []
        if target_gateway_id:
            return [w for w in active if w.gateway_id == target_gateway_id]

        # Prefer the gateway on this bridge that most recently heard from asset_id.
        now = time.time()
        best: GatewayWorker | None = None
        best_ts = 0.0
        for w in active:
            seen_at = w.seen_assets_at.get(asset_id, 0.0)
            if seen_at > best_ts and (now - seen_at) <= ASSET_ROUTE_TTL_SEC:
                best_ts = seen_at
                best = w
        if best is not None:
            return [best]
        # Unknown asset on this bridge -> broadcast on all local gateways (deduped via cmdId).
        return active

    def on_message(c: mqtt.Client, userdata: Any, msg: mqtt.MQTTMessage) -> None:
        try:
            parts = msg.topic.split("/")
            asset_id = parts[3] if len(parts) >= 5 else ""
            data = json.loads(msg.payload.decode("utf-8"))
            data["kind"] = "valve_cmd"
            if asset_id and "assetId" not in data:
                data["assetId"] = asset_id
            data["cmdId"] = _deterministic_cmd_id(data, asset_id)

            target_gw = data.get("gatewayId")
            targets = _select_target_workers(asset_id, target_gw)
            if not targets:
                return

            line = json.dumps(data) + "\n"
            for worker in targets:
                if worker.send_downlink(line):
                    print(
                        f"[SerialBridge:{worker.gateway_id}] Downlink -> Mesh: "
                        f"{line.strip()}"
                    )
        except Exception as exc:
            print(f"[SerialBridge] Downlink error: {exc}")

    def run_worker(worker: GatewayWorker) -> None:
        port = worker.port
        try:
            ser = serial.Serial()
            ser.port = port
            ser.baudrate = BAUD_RATE
            ser.timeout = 1.0
            ser.dtr = False
            ser.rts = False
            ser.open()
            fcntl.flock(ser.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
            worker.ser = ser
            worker.last_heartbeat_at = _now_iso()
            worker.publish_heartbeat(client, status="online")
            print(
                f"[SerialBridge:{worker.gateway_id}] Gateway online on {port} "
                f"(MAC={worker.mac}, ch={worker.channel})"
            )

            while not stop_all.is_set() and not worker.stop_event.is_set():
                raw = ser.readline().decode("utf-8", errors="ignore").strip()
                if not raw.startswith("{"):
                    continue
                try:
                    doc = json.loads(raw)
                except json.JSONDecodeError:
                    continue

                kind = doc.get("kind", "sensor")
                if kind == "gateway_hello":
                    worker.mac = doc.get("mac") or worker.mac
                    worker.channel = doc.get("channel", worker.channel)
                    if doc.get("farmId"):
                        worker.farm_id = doc["farmId"]
                    worker.last_heartbeat_at = _now_iso()
                    worker.publish_heartbeat(client, status="online")
                    continue
                if kind == "boot_i2c":
                    continue

                farm_id = doc.get("farmId", worker.farm_id)
                asset_id = doc.get("assetId", "unknown_asset")
                node_mac = doc.get("mac")
                if node_mac:
                    worker.seen_nodes.add(node_mac)
                worker.seen_assets_at[asset_id] = time.time()
                worker.packets_received += 1
                worker.last_packet_at = _now_iso()
                doc["receivedAt"] = worker.last_packet_at
                doc["gatewayId"] = worker.gateway_id

                if kind == "valve_state":
                    topic = f"myfarm/{farm_id}/valve/{asset_id}/state"
                else:
                    topic = f"myfarm/{farm_id}/sensor/{asset_id}/telemetry"

                client.publish(topic, json.dumps(doc), qos=0, retain=True)
                worker.publish_heartbeat(client, status="online")
                print(f"[SerialBridge:{worker.gateway_id}] Uplink {topic} -> {doc}")
        except (serial.SerialException, OSError) as exc:
            print(f"[SerialBridge:{worker.gateway_id}] Disconnected on {port}: {exc}")
        finally:
            if worker.ser is not None:
                try:
                    worker.ser.close()
                except Exception:
                    pass
                worker.ser = None
            worker.publish_heartbeat(client, status="offline", reason="disconnected")
            with workers_lock:
                workers_by_port.pop(port, None)

    client.on_connect = on_connect
    client.on_message = on_message
    client.connect_async(MQTT_HOST, MQTT_PORT, keepalive=30)
    client.loop_start()

    try:
        while not stop_all.is_set():
            for port in _candidate_ports():
                with workers_lock:
                    if port in workers_by_port:
                        continue
                hello = _probe_port_for_gateway(port)
                if hello is None:
                    continue
                gw_mac = hello.get("mac")
                gw_channel = int(hello.get("channel", 1))
                gw_farm_id = hello.get("farmId") or FARM_ID
                gw_id = _derive_gateway_id(port, gw_mac)
                worker = GatewayWorker(
                    port=port,
                    gateway_id=gw_id,
                    farm_id=gw_farm_id,
                    mac=gw_mac,
                    channel=gw_channel,
                )
                with workers_lock:
                    if port in workers_by_port:
                        continue
                    workers_by_port[port] = worker
                t = threading.Thread(
                    target=run_worker,
                    args=(worker,),
                    name=f"gw-{gw_id}",
                    daemon=True,
                )
                t.start()
            time.sleep(3.0)
    except KeyboardInterrupt:
        print(f"[SerialBridge:{BRIDGE_CLIENT_ID}] Stopping...")
    finally:
        stop_all.set()
        with workers_lock:
            active_workers = list(workers_by_port.values())
        for w in active_workers:
            w.stop_event.set()
            w.publish_heartbeat(client, status="offline", reason="bridge_stopped")
        time.sleep(0.25)
        client.loop_stop()
        client.disconnect()


if __name__ == "__main__":
    main()
