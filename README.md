# MyFarm — AI-Enabled, Offline-First Farm Operation Automation Platform

MyFarm is an **AI-enabled, 100% offline-first farm operation automation platform** built with Flutter, **Local AI (Ollama + MCP)**, **Couchbase Lite (`cbl`) + Couchbase Server / Sync Gateway**, and **ESP32 Multi-Gateway Mesh IoT** — with zero internet dependence.

## Key Capabilities

- **Zero-internet distributed sync:** Phones, tablets, Linux farm workstations, software bots, and autonomous field robots read/write to their own embedded Couchbase Lite database and sync over the farm's local Wi-Fi/LAN with the central on-farm Couchbase server.
- **Natural-language AI automation bots (Local Ollama + MCP):** Define farm monitoring and automation bots in plain English (e.g., *"Check humidity on Bed 1 every 30m, alert if < 40%"*). Bots compile into structured `BotDefinition`s and run locally via the **MyFarm MCP Server (FastMCP)** and **Ollama Bot Runner**, backed by a built-in offline **Organic Agronomy Knowledge Base** (crops, fruit trees, agroforestry, spices, and NCOF bioformulations).
- **ESP32 multi-hop mesh IoT & automated actuation:** Unified ESP32 field node firmware for soil moisture, humidity, temperature, battery telemetry, and solenoid valve relay actuation (with built-in 30-minute hardware failsafe), paired with a USB mesh root gateway, Serial-to-MQTT bridge, and workstation node provisioning.
- **Spatial GIS layout & live tracking:** Organize the farm into **Zones → Sub-Zones**, with **Beds, Trees, Lines, and Structures** as spatial objects contained inside them (`GeoPoint` points, polylines, and polygon boundaries) with GeoJSON export (QGIS / ROS2 ready). Includes a strictly offline `flutter_map` tile viewer, docked Farm Workstation dashboard, and **live moving trackers** (humans via GPS, robots via RTK-GPS, livestock/machinery via field camera vision or local beacons).
- **Workforce, robots, assets & task orchestration:** Coordinate **Humans**, **Software Bots**, and **Autonomous Robots**; dispatch and track tasks (including 1-click task creation from AI bot alerts); manage equipment, machinery, organic inputs/inventory, livestock, crops, sensors, and infrastructure; and record every action in an immutable, conflict-free `ActivityLog`.

## Project Structure

- `lib/` — Flutter application (Android, iOS, Linux Desktop Workstation)
  - `lib/services/farm_store.dart` — Local Couchbase Lite state store, actor controls, LAN sync, GeoJSON export
  - `lib/services/natural_language_bot_compiler.dart` — Plain-English to `BotDefinition` compiler (local Ollama)
  - `lib/services/esp32_node_provisioner.dart` — One-click ESP32 field node & mesh gateway flashing/handshake
  - `lib/services/offline_tile_manager.dart` — Strictly offline GIS tile provider + offline region downloader
  - `lib/ui/screens/` — GIS Map, Land Hierarchy, Assets, Tasks, Workers, Logs & AI, and Sync/Settings screens
- `myfarm_shared/` — Shared Dart package (domain models + `FarmDatabaseBackend`) reusable by Dart bots & robots
- `deployment/` — On-farm infrastructure & automation stack:
  - `deployment/mcp_server/` — Python FastMCP server, Ollama bot runner, and offline Indian organic agronomy knowledge base
  - `deployment/esp32_mesh/` — Unified ESP32 field node firmware, USB mesh gateway firmware, and Serial ↔ MQTT bridge
  - `deployment/databasesetup.sh`, `sync_function.js`, `install_workstation.sh`, `build_deb.sh` — On-farm Couchbase Server, Sync Gateway, and Linux workstation packaging/setup
- `docs/` — [System Architecture](docs/ARCHITECTURE.md) and [Data Model](docs/DATA_MODEL.md)

## Running Locally

```bash
cd myfarm
flutter run -d linux   # or -d android / -d ios
```

## On-Farm Deployment & Automation Setup

- **Central Server & Workstation:** See [`deployment/README.md`](deployment/README.md)
- **Local MCP Server & Ollama Bot Runner:** See [`deployment/mcp_server/README.md`](deployment/mcp_server/README.md)
- **ESP32 Mesh Sensors & Valve Relays:** See [`deployment/esp32_mesh/README.md`](deployment/esp32_mesh/README.md)
- **Architecture & Data Model:** See [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) and [`docs/DATA_MODEL.md`](docs/DATA_MODEL.md)
