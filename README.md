# MyFarm — Offline-First Distributed Organic Farm Asset Management

MyFarm is an offline-first, distributed asset management application for organic farms, built with Flutter and **Couchbase Lite (`cbl`) + Couchbase Server / Sync Gateway** (the same distributed sync architecture as MoonyPanda).

- **Zero internet dependence:** All phones, tablets, Linux farm workstations, software bots, and autonomous field robots read/write to their own embedded Couchbase Lite database and sync over the farm's local Wi-Fi/LAN with the central on-farm Couchbase server.
- **Spatial GIS layout:** Organize the farm into **Plots → Zones → Beds / Trees / Structures**, with GIS polygon boundaries (`GeoPoint` rings) and GeoJSON export (QGIS / ROS2 ready).
- **Offline open-source GIS map & Farm Workstation Dashboard:** Built on `flutter_map` + `latlong2` with a strictly offline local tile provider (`OfflineFileTileProvider`), optional offline tile pack downloader (OpenStreetMap or local farm LAN tile server), docked Farm Workstation KPI & tracker sidebar on wide screens, **Attach Existing Asset to Map**, and **Live Moving Trackers** (Humans via GPS, Robots via RTK-GPS, Livestock/Machinery via field Camera Vision or local Beacons).
- **Polymorphic field assets:** Track equipment, tools, machinery, organic inputs & inventory (compost, seeds, bio-inputs), livestock, trees/crops, sensors, robots, and infrastructure placed either in a Plot/Zone/Bed/Tree or anywhere in the field by GPS coordinate.
- **Actors & Audit Trail:** Admins create and manage **Humans**, **Software Bots**, and **Autonomous Robots**. Every action appends to an immutable, conflict-free `ActivityLog`.

## Project Structure

- `lib/` — Flutter application (Android, iOS, Linux Desktop)
  - `lib/services/farm_store.dart` — Local Couchbase Lite state store, Admin actor controls, LAN sync controls, GeoJSON export
  - `lib/services/offline_tile_manager.dart` — Strictly offline GIS tile provider + offline region downloader
  - `lib/ui/screens/farm_map_tab.dart` — Interactive offline GIS farm layout map
  - `lib/ui/screens/land_hierarchy_tab.dart` — Plots → Zones → Beds & Trees explorer
  - `lib/ui/screens/assets_tab.dart` — Searchable & filterable asset registry
  - `lib/ui/screens/tasks_logs_tab.dart` — Tasks (humans/bots/robots) & immutable Audit Log
  - `lib/ui/screens/sync_actors_tab.dart` — Farm LAN Sync Gateway config & Admin actor creation
- `myfarm_shared/` — Shared Dart package (models + `FarmDatabaseBackend`) reusable by future Dart bots/robots
- `deployment/` — On-farm Couchbase Server + Sync Gateway setup scripts (`databasesetup.sh`, `sync_function.js`)

## Running Locally

```bash
cd myfarm
flutter run -d linux   # or -d android / -d ios
```

## Setting Up the Central On-Farm Server

See [`deployment/README.md`](deployment/README.md) for installing Couchbase Server & Sync Gateway on your local farm server.
