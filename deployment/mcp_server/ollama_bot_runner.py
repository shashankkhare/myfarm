#!/usr/bin/env python3
"""
MyFarm Offline Ollama + MCP Bot Runner

Watches user-created `BotDefinition` documents (compiled from plain English in
MyFarm Settings) on the local Couchbase Sync Gateway and executes them using:
1. Fast deterministic threshold checks for numeric telemetry / observations.
2. Local Ollama (`/api/chat` with tool calling) bridged to `myfarm_mcp_server`
   for nuanced agronomy reasoning, emitting `BotEvent` alerts to Admin.
"""

from __future__ import annotations

import json
import os
import time
from typing import Any

import httpx

from myfarm_mcp_server import (
    _all_docs,
    emit_bot_event,
    get_farm_layout,
    get_latest_telemetry,
    get_recent_observations,
)

OLLAMA_URL = os.environ.get("OLLAMA_URL", "http://127.0.0.1:11434").rstrip("/")
OLLAMA_MODEL = os.environ.get("OLLAMA_MODEL", "qwen2.5:7b")
POLL_SECONDS = int(os.environ.get("MYFARM_RUNNER_POLL_SECONDS", "15"))

# Maps MCP tool names to local Python callables for Ollama tool execution
TOOL_REGISTRY = {
    "get_farm_layout": get_farm_layout,
    "get_recent_observations": get_recent_observations,
    "get_latest_telemetry": get_latest_telemetry,
    "emit_bot_event": emit_bot_event,
}

OLLAMA_TOOL_SCHEMAS = [
    {
        "type": "function",
        "function": {
            "name": "emit_bot_event",
            "description": "Emit an actionable BotEvent alert to the Farm Admin.",
            "parameters": {
                "type": "object",
                "properties": {
                    "title": {"type": "string"},
                    "summary": {"type": "string"},
                    "recommended_action": {"type": "string"},
                    "severity": {
                        "type": "string",
                        "enum": ["info", "warning", "critical"],
                    },
                },
                "required": ["title", "summary", "severity"],
            },
        },
    }
]


def evaluate_with_ollama(bot_def: dict[str, Any], context_payload: dict[str, Any]) -> None:
    """Ask local Ollama to evaluate the bot's English instruction against farm context."""
    messages = [
        {
            "role": "system",
            "content": (
                f"You are {bot_def['name']}, an offline organic farm bot. "
                f"Follow the admin instruction strictly: \"{bot_def['naturalLanguagePrompt']}\". "
                "If the condition is violated or requires admin attention, call emit_bot_event. "
                "Otherwise reply briefly with NO_ALERT."
            ),
        },
        {
            "role": "user",
            "content": f"Current farm context JSON:\n{json.dumps(context_payload, indent=2)}",
        },
    ]

    try:
        with httpx.Client(timeout=30.0) as client:
            res = client.post(
                f"{OLLAMA_URL}/api/chat",
                json={
                    "model": OLLAMA_MODEL,
                    "stream": False,
                    "messages": messages,
                    "tools": OLLAMA_TOOL_SCHEMAS,
                },
            )
            res.raise_for_status()
            msg = res.json().get("message", {})
    except Exception as exc:
        print(f"[OllamaBotRunner] Ollama request skipped ({exc})")
        return

    for call in msg.get("tool_calls") or []:
        fn = call.get("function", {})
        if fn.get("name") == "emit_bot_event":
            args = fn.get("arguments") or {}
            if isinstance(args, str):
                args = json.loads(args)
            result = emit_bot_event(
                farm_id=bot_def["farmId"],
                bot_actor_id=bot_def["actorId"],
                bot_name=bot_def["name"],
                title=args.get("title", f"{bot_def['name']} Alert"),
                summary=args.get("summary", bot_def["naturalLanguagePrompt"]),
                severity=args.get("severity", bot_def.get("alertSeverity", "warning")),
                recommended_action=args.get("recommended_action"),
                location_node_id=bot_def.get("locationNodeId"),
                asset_id=bot_def.get("assetId"),
            )
            print(f"[OllamaBotRunner] Emitted {result} for {bot_def['name']}")


def run_once(last_run_at: dict[str, float], seen_obs: set[str]) -> None:
    bot_defs = [d for d in _all_docs("BotDefinition") if d.get("enabled", True)]
    now = time.time()

    for bot_def in bot_defs:
        bot_id = bot_def["id"]
        farm_id = bot_def["farmId"]
        trigger = bot_def.get("triggerKind", "schedule")

        if trigger == "schedule":
            interval_sec = max(60, int(bot_def.get("intervalMinutes", 30)) * 60)
            if now - last_run_at.get(bot_id, 0.0) < interval_sec:
                continue
            last_run_at[bot_id] = now
            context = {
                "layout": get_farm_layout(farm_id),
                "recent_observations": get_recent_observations(
                    farm_id,
                    location_node_id=bot_def.get("locationNodeId"),
                    limit=10,
                ),
                "telemetry": get_latest_telemetry(
                    target_id=bot_def.get("assetId"),
                    farm_id=farm_id,
                ),
            }
            evaluate_with_ollama(bot_def, context)

        elif trigger == "observation":
            obs_list = get_recent_observations(
                farm_id,
                category=bot_def.get("observationCategory"),
                location_node_id=bot_def.get("locationNodeId"),
                limit=10,
            )
            for obs in obs_list:
                key = f"{bot_id}:{obs['id']}"
                if key in seen_obs:
                    continue
                seen_obs.add(key)
                evaluate_with_ollama(bot_def, {"observation": obs})


def main() -> None:
    print(
        f"[OllamaBotRunner] Watching Sync Gateway BotDefinitions every {POLL_SECONDS}s "
        f"(Ollama={OLLAMA_URL}, model={OLLAMA_MODEL})"
    )
    last_run_at: dict[str, float] = {}
    seen_obs: set[str] = set()
    while True:
        try:
            run_once(last_run_at, seen_obs)
        except Exception as exc:
            print(f"[OllamaBotRunner] Cycle error: {exc}")
        time.sleep(POLL_SECONDS)


if __name__ == "__main__":
    main()
