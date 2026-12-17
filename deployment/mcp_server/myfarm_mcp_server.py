#!/usr/bin/env python3
"""
MyFarm Local MCP Server (100% Offline Farm LAN)

Exposes audited MyFarm tools over the Model Context Protocol (MCP) backed by
the on-farm Couchbase Sync Gateway REST API. Any MCP-compatible client
(Ollama Bot Runner, Google ADK, LangGraph, Open WebUI, n8n) can connect to
read farm layout / observations / telemetry and emit append-only BotEvent or
TaskEvent documents.
"""

from __future__ import annotations

import json
import os
import uuid
import zlib
from datetime import datetime, timezone
from typing import Any

import httpx
from mcp.server.fastmcp import FastMCP

from kb_index import search_kb

SG_URL = os.environ.get("MYFARM_SG_URL", "http://127.0.0.1:4984/myfarm").rstrip("/")
SG_USER = os.environ.get("MYFARM_SG_USER", "myfarm_sync")
SG_PASS = os.environ.get("MYFARM_SG_PASS", "myfarm_sync_pass")
MQTT_HOST = os.environ.get("MYFARM_MQTT_HOST", "127.0.0.1")
MQTT_PORT = int(os.environ.get("MYFARM_MQTT_PORT", "1883"))

# In-memory live cache of ESP32/MQTT sensor & valve telemetry (zero Couchbase _rev bloat)
_LIVE_MQTT_CACHE: dict[str, dict[str, Any]] = {}
_LIVE_GATEWAYS: dict[str, dict[str, Any]] = {}
_MQTT_CLIENT: Any = None


def _ensure_mqtt_listener() -> None:
    global _MQTT_CLIENT
    if _MQTT_CLIENT is not None:
        return
    try:
        import paho.mqtt.client as mqtt

        client = mqtt.Client(
            mqtt.CallbackAPIVersion.VERSION2,
            client_id=f"myfarm-mcp-server-{os.getpid()}",
        )

        def on_connect(c: Any, userdata: Any, flags: Any, rc: Any, props: Any = None) -> None:
            c.subscribe("myfarm/+/sensor/+/telemetry")
            c.subscribe("myfarm/+/valve/+/state")
            c.subscribe("myfarm/+/gateway/+/heartbeat")
            c.subscribe("myfarm/+/gateway/heartbeat")

        def on_message(c: Any, userdata: Any, msg: Any) -> None:
            try:
                data = json.loads(msg.payload.decode("utf-8"))
                parts = msg.topic.split("/")
                if len(parts) == 5 and parts[2] == "gateway" and parts[4] == "heartbeat":
                    gw_id = data.get("gatewayId") or parts[3]
                    _LIVE_GATEWAYS[gw_id] = data
                    _LIVE_MQTT_CACHE["mesh_gateway"] = data
                elif msg.topic.endswith("/gateway/heartbeat"):
                    gw_id = data.get("gatewayId") or data.get("mac") or "default"
                    _LIVE_GATEWAYS[gw_id] = data
                    _LIVE_MQTT_CACHE["mesh_gateway"] = data
                else:
                    asset_id = data.get("assetId") or parts[3]
                    _LIVE_MQTT_CACHE[asset_id] = data
            except Exception:
                pass

        client.on_connect = on_connect
        client.on_message = on_message
        client.connect_async(MQTT_HOST, MQTT_PORT, keepalive=60)
        client.loop_start()
        _MQTT_CLIENT = client
    except Exception:
        pass


_ensure_mqtt_listener()

mcp = FastMCP("myfarm-mcp")


def _auth() -> tuple[str, str]:
    return (SG_USER, SG_PASS)


def _all_docs(doc_type: str, farm_id: str | None = None) -> list[dict[str, Any]]:
    with httpx.Client(timeout=10.0) as client:
        res = client.get(
            f"{SG_URL}/_all_docs",
            params={"include_docs": "true"},
            auth=_auth(),
        )
        res.raise_for_status()
        rows = res.json().get("rows", [])
    docs: list[dict[str, Any]] = []
    for row in rows:
        doc = row.get("doc")
        if not isinstance(doc, dict) or doc.get("_deleted"):
            continue
        if doc.get("type") != doc_type:
            continue
        if farm_id and doc.get("farmId") != farm_id and doc.get("id") != farm_id:
            continue
        docs.append(doc)
    return docs


def _put_doc(doc_id: str, doc: dict[str, Any]) -> dict[str, Any]:
    with httpx.Client(timeout=10.0) as client:
        res = client.put(f"{SG_URL}/{doc_id}", json=doc, auth=_auth())
        res.raise_for_status()
        return res.json()


@mcp.tool()
def get_farm_layout(farm_id: str | None = None) -> dict[str, Any]:
    """Return the farm's Zones, Sub-Zones, Beds, Trees, Lines, Structures, and Assets."""
    locations = _all_docs("LocationNode", farm_id)
    structures = _all_docs("Structure", farm_id)
    assets = _all_docs("Asset", farm_id)
    return {
        "locations": [
            {
                "id": l.get("id"),
                "name": l.get("name"),
                "kind": l.get("kind"),
                "zoneId": l.get("zoneId"),
                "subZoneId": l.get("subZoneId"),
            }
            for l in locations
        ],
        "structures": [
            {"id": s.get("id"), "name": s.get("name"), "typeId": s.get("typeId")}
            for s in structures
        ],
        "assets": [
            {
                "id": a.get("id"),
                "name": a.get("name"),
                "category": a.get("category"),
                "mobility": a.get("mobility"),
                "assignedActorId": a.get("assignedActorId"),
            }
            for a in assets
        ],
    }


@mcp.tool()
def get_recent_observations(
    farm_id: str | None = None,
    category: str | None = None,
    location_node_id: str | None = None,
    limit: int = 20,
) -> list[dict[str, Any]]:
    """Return recent append-only FieldObservation documents logged by farm actors."""
    docs = _all_docs("Observation", farm_id)
    if category:
        docs = [d for d in docs if d.get("category") == category]
    if location_node_id:
        docs = [d for d in docs if d.get("locationNodeId") == location_node_id]
    docs.sort(key=lambda d: d.get("timestamp", ""), reverse=True)
    return docs[:limit]


@mcp.tool()
def get_assigned_tasks(
    actor_id: str,
    farm_id: str | None = None,
) -> list[dict[str, Any]]:
    """Return FarmTasks assigned to a specific Human, Bot, or Robot actor."""
    tasks = _all_docs("Task", farm_id)
    return [t for t in tasks if t.get("assignedActorId") == actor_id]


@mcp.tool()
def get_latest_telemetry(
    target_id: str | None = None,
    farm_id: str | None = None,
) -> list[dict[str, Any]]:
    """Return latest live ESP32/MQTT sensor snapshots + Couchbase TelemetryPing records."""
    live: list[dict[str, Any]] = []
    if target_id and target_id in _LIVE_MQTT_CACHE:
        live.append(_LIVE_MQTT_CACHE[target_id])
    elif not target_id:
        live.extend(_LIVE_MQTT_CACHE.values())

    try:
        pings = _all_docs("TelemetryPing", farm_id)
        if target_id:
            pings = [p for p in pings if p.get("targetId") == target_id]
        pings.sort(key=lambda p: p.get("timestamp", ""), reverse=True)
    except Exception:
        pings = []
    return live + pings


@mcp.tool()
def list_gateways(farm_id: str | None = None) -> list[dict[str, Any]]:
    """Return live heartbeat snapshots for all discovered farm mesh/IoT gateways."""
    _ensure_mqtt_listener()
    gateways = list(_LIVE_GATEWAYS.values())
    if farm_id:
        gateways = [g for g in gateways if g.get("farmId") in (None, farm_id)]
    return gateways


@mcp.tool()
def control_valve(
    farm_id: str,
    asset_id: str,
    state: str,
    duration_sec: int = 300,
    issued_by: str = "actor_bot_ai",
    gateway_id: str | None = None,
) -> dict[str, Any]:
    """
    Publish an audited OPEN/CLOSE command to an ESP32 mesh solenoid valve via
    Mosquitto MQTT (hardware-capped at 1800s failsafe). Optionally target a
    specific `gateway_id`; otherwise gateways route automatically with `cmdId`
    deduplication.
    """
    _ensure_mqtt_listener()
    norm_state = "OPEN" if state.upper() == "OPEN" else "CLOSED"
    safe_duration = max(5, min(int(duration_sec), 1800))
    now_iso = datetime.now(timezone.utc).isoformat()
    cmd_id = zlib.crc32(
        f"{farm_id}:{asset_id}:{norm_state}:{safe_duration}:{now_iso}".encode("utf-8")
    ) & 0xFFFFFFFF
    if cmd_id == 0:
        cmd_id = 1
    cmd: dict[str, Any] = {
        "kind": "valve_cmd",
        "cmdId": cmd_id,
        "farmId": farm_id,
        "assetId": asset_id,
        "state": norm_state,
        "durationSec": safe_duration,
        "issuedBy": issued_by,
        "timestamp": now_iso,
    }
    if gateway_id:
        cmd["gatewayId"] = gateway_id
    topic = f"myfarm/{farm_id}/valve/{asset_id}/cmd"
    if _MQTT_CLIENT is not None:
        _MQTT_CLIENT.publish(topic, json.dumps(cmd), qos=1)
    return {"ok": True, "topic": topic, "command": cmd}


@mcp.tool()
def emit_bot_event(
    farm_id: str,
    bot_actor_id: str,
    bot_name: str,
    title: str,
    summary: str,
    severity: str = "warning",
    recommended_action: str | None = None,
    location_node_id: str | None = None,
    asset_id: str | None = None,
    observation_id: str | None = None,
) -> dict[str, Any]:
    """Write an append-only BotEvent alert routed to farm:<farmId>:admin."""
    event_id = f"botevt_{uuid.uuid4().hex[:10]}"
    doc: dict[str, Any] = {
        "type": "BotEvent",
        "schemaVersion": 1,
        "id": event_id,
        "farmId": farm_id,
        "botActorId": bot_actor_id,
        "botName": bot_name,
        "severity": severity,
        "title": title,
        "summary": summary,
        "timestamp": datetime.now(timezone.utc).isoformat(),
    }
    if recommended_action:
        doc["recommendedAction"] = recommended_action
    if location_node_id:
        doc["locationNodeId"] = location_node_id
    if asset_id:
        doc["assetId"] = asset_id
    if observation_id:
        doc["observationId"] = observation_id
    _put_doc(event_id, doc)
    return {"ok": True, "botEventId": event_id}


@mcp.tool()
def append_task_event(
    farm_id: str,
    task_id: str,
    actor_id: str,
    actor_name: str,
    event_type: str,
    notes: str | None = None,
) -> dict[str, Any]:
    """Append a conflict-free TaskEvent (claimed|started|progress|blocked|completed)."""
    event_id = f"tevt_{uuid.uuid4().hex[:10]}"
    doc: dict[str, Any] = {
        "type": "TaskEvent",
        "schemaVersion": 1,
        "id": event_id,
        "farmId": farm_id,
        "taskId": task_id,
        "actorId": actor_id,
        "actorName": actor_name,
        "actorType": "bot",
        "eventType": event_type,
        "timestamp": datetime.now(timezone.utc).isoformat(),
    }
    if notes:
        doc["notes"] = notes
    _put_doc(event_id, doc)
    return {"ok": True, "taskEventId": event_id}


@mcp.tool()
def search_agronomy_kb(
    query: str,
    category: str | None = None,
    limit: int = 5,
) -> list[dict[str, Any]]:
    """
    Search MyFarm's offline Agronomy Knowledge Base (India Organic Crop Packs:
    Basmati Rice, Wheat, Tomato, Mango, Guava, NCOF Jeevamrut/Beejamrut/Panchagavya,
    and any custom dropped KVK/ICAR PDFs).
    """
    return search_kb(query=query, category=category, limit=limit)


if __name__ == "__main__":
    transport = os.environ.get("MYFARM_MCP_TRANSPORT", "stdio")
    mcp.run(transport=transport)
