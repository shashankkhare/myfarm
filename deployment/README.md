# MyFarm Turnkey Farm Workstation Deployment (Zero-Touch)

MyFarm installs as a **single turnkey offline stack** on any Ubuntu/Debian Linux Farm Workstation. Once installed, **Couchbase Server**, **Sync Gateway**, **Mosquitto MQTT**, **Ollama**, and the **MyFarm MCP Bot Runner** all start automatically on boot with **zero internet dependence at runtime**.

---

## Option 1: Single `.deb` Package (Recommended for Farm Deployment)

Build the turnkey `.deb` once:
```bash
chmod +x deployment/*.sh
./deployment/build_deb.sh
```

Install on any Farm Workstation PC:
```bash
sudo apt install ./build/myfarm-workstation_1.0.0_amd64.deb
```
The package's `postinst` hook automatically installs and starts:
1. **Couchbase Server Community** (`:8091`) + **`myfarm` bucket**
2. **Couchbase Sync Gateway** (`0.0.0.0:4984/myfarm`, `myfarm-sync-gateway.service`) with role-scoped channels (`sync_function.js`)
3. **Mosquitto MQTT Broker** (`0.0.0.0:1883`) for ESP32 sensors & valves
4. **Ollama** (`:11434`) + local tool-calling model (`qwen2.5:7b`)
5. **MyFarm MCP Server & Ollama Bot Runner** (`myfarm-bot-runner.service`)
6. **MyFarm Workstation Desktop App** (`/usr/local/bin/myfarm` + desktop launcher)

---

## Option 2: Direct Script Install (Dev / Existing Linux Machine)

```bash
chmod +x deployment/*.sh
sudo ./deployment/install_workstation.sh
```
*(Idempotent — safe to re-run without wiping existing farm data.)*

---

## Role-Scoped Sync Gateway Channels (`sync_function.js`)
- `farm:<farmId>:layout` — Shared map, Zones, Sub-Zones, Beds, Trees, Lines, Structures, Assets, and Actors.
- `actor:<actorId>:tasks` — Private per-actor assigned `FarmTask`s and append-only `TaskEvent`s.
- `farm:<farmId>:observations` — `FieldObservation`s and `BotDefinition`s consumed by AI Bots & Admin.
- `farm:<farmId>:admin` — Admin-only channel for full visibility, `BotEvent` alerts, and `ActivityLog`.
