# MyFarm Offline-First & Ollama MCP Bot Architecture

MyFarm runs **100% offline on the Farm LAN** with zero internet dependence.

## 1. System Architecture

```mermaid
flowchart TB
    subgraph EDGE["Field Edge Devices (Offline-Capable)"]
        WORKER["Worker Mobile App (Flutter + Couchbase Lite)"]
        ROBOT["Autonomous Robot / Edge Pi (Couchbase Lite + GPS/Vision)"]
        IOT["IoT Sensors & Cameras (Soil, Weather, Pasture Cam)"]
    end

    subgraph WORKSTATION["Admin Farm Workstation (Linux Desktop)"]
        ADMIN_UI["MyFarm Flutter App (Home GIS Map + Assets + Tasks + Workers + Logs & AI + Settings + Embedded CBL)"]
    end

    subgraph SERVER["On-Farm Central Server (LAN Only)"]
        SG["Couchbase Sync Gateway (Channels: layout, actor:id:tasks, observations, admin)"]
        CB["Couchbase Server (_default Master/Ledgers + TTL telemetry)"]
        MQTT["LAN Telemetry Broker (Unversioned 1 Hz+ GPS & Sensors)"]
        MCP["MyFarm MCP Server (Python FastMCP)"]
        RUNNER["Ollama MCP Bot Runner (BotDefinitions + ADK/LangGraph/n8n)"]
        OLLAMA["Local Ollama Server (qwen2.5 / llama3.1 / gemma3)"]

        SG <--> CB
        MCP <--> SG
        MCP <--> MQTT
        RUNNER <--> MCP
        RUNNER <--> OLLAMA
    end

    ADMIN_UI <--> SG
    WORKER <--> SG
    ROBOT <--> SG
    ROBOT --> MQTT
    IOT --> MQTT
    MQTT -.-> ADMIN_UI
```

## 2. Natural-Language Bot Creation & Execution Flow

```mermaid
sequenceDiagram
    participant A as Admin Workstation
    participant O as Local Ollama
    participant SG as Sync Gateway (Farm LAN)
    participant R as Ollama MCP Bot Runner
    participant M as MyFarm MCP Server

    A->>O: Plain English ("Check humidity on Bed 1 every 30m, alert if < 40%")
    O-->>A: Structured BotDefinition JSON preview
    A->>SG: Approve -> Save Bot Actor + BotDefinition
    SG-->>R: Sync BotDefinition (farm:<id>:observations)
    R->>M: Query get_latest_telemetry / get_recent_observations
    R->>O: Evaluate rule with MCP tools
    O->>M: emit_bot_event(warning, title, recommended_action)
    M->>SG: Write append-only BotEvent (farm:<id>:admin)
    SG-->>A: AI Bot Alert appears in Logs & AI (1-click Make Task)
```
