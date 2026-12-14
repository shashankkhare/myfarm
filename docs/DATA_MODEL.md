# MyFarm Data Model & Offline Sync Architecture

This document defines the Entity-Relationship (ER) model and Couchbase Lite / Couchbase Server storage strategy for **MyFarm** — an offline-first, distributed organic farm asset management system for **Humans, Software Bots, and Autonomous Robots**.

---

## 1. Entity-Relationship (ER) Diagram

```mermaid
erDiagram
    FARM {
        string id PK
        string name
        double totalAreaAcres
        json center_geoPoint
        json boundary_polygon
        bool organicCertified
        string certificationId
        json audit
    }

    ACTOR {
        string id PK
        string farmId FK
        string name
        string actorType "human | bot | robot"
        string role "admin | manager | worker | bot | robot"
        bool active
        string hardwareId
        json capabilities
        datetime lastSeenAt
        json audit
    }

    LOCATION_NODE {
        string id PK
        string farmId FK
        string parentId FK "nullable self-ref"
        string zoneId FK "denormalized top-level Zone"
        string subZoneId FK "denormalized Sub-Zone"
        string kind "zone | subZone | bed | tree | line"
        string geometryType "point | polyline | polygon"
        string name
        string code
        double areaSqMeters
        string soilType
        json geoPoint
        json boundary_vertices "polygon ring or polyline path"
        json audit
    }

    STRUCTURE_CATALOG {
        string id PK "structure_catalog_farmId (global JSON)"
        string farmId FK
        json types "map of typeId -> {name, geometryType, colorValue, defaultFieldValues, isPredefined}"
        json audit
    }

    STRUCTURE {
        string id PK "struct_uuid"
        string farmId FK
        string typeId FK "key in STRUCTURE_CATALOG.types"
        string name
        string code
        string zoneId FK "optional enclosing Zone"
        string subZoneId FK "optional enclosing Sub-Zone"
        json geometry "{type: point|polyline|polygon, point, coordinates}"
        double areaSqMeters
        double lengthMeters
        json fieldValues "instance overrides merged with global catalog defaults"
        json audit
    }

    PLANTING {
        string id PK
        string farmId FK
        string locationNodeId FK "bed | subZone | zone"
        string kind "perennial_tree | seasonal_crop"
        string speciesOrVariety
        string organicSeedLot
        datetime plantedAt
        datetime expectedHarvestAt
        string status "planned | growing | fruiting | harvested | removed"
        json geoPoint
        json audit
    }

    FARM_ASSET {
        string id PK
        string farmId FK
        string category "equipment | tool | machinery | input_catalog | livestock | sensor | robot | infrastructure"
        string mobility "immovable | movable"
        string name
        string code "QR or NFC tag"
        string status "active | inUse | maintenance | retired"
        string unit "kg | L | head | unit"
        string locationNodeId FK "optional current node"
        string zoneId FK "denormalized Zone"
        string subZoneId FK "denormalized Sub-Zone"
        json geoPoint "optional field GPS (pinned if immovable)"
        string fieldLabel
        string assignedActorId FK "optional"
        json attributes
        json audit
    }

    INVENTORY_TRANSACTION {
        string id PK "append-only (rev-1)"
        string farmId FK
        string assetId FK "input_catalog or livestock"
        string locationNodeId FK "where applied or moved"
        string actorId FK "human | bot | robot"
        double delta "+stock in / -stock used"
        string unit
        string reason "purchase | compost_harvest | applied_to_bed | loss"
        string batchCode
        datetime timestamp
    }

    HARVEST_LOG {
        string id PK "append-only (rev-1)"
        string farmId FK
        string plantingId FK
        string locationNodeId FK
        string actorId FK
        double quantityKg
        string qualityGrade
        string batchCode
        datetime timestamp
    }

    FARM_TASK {
        string id PK
        string farmId FK
        string title
        string description
        string priority "low | medium | high | urgent"
        string locationNodeId FK "optional"
        string assetId FK "optional"
        string plantingId FK "optional"
        string assignedActorId FK "human | bot | robot"
        datetime dueDate
        json audit
    }

    TASK_EVENT {
        string id PK "append-only (rev-1)"
        string farmId FK
        string taskId FK
        string actorId FK
        string eventType "claimed | started | progress | blocked | completed"
        string notes
        json geoPoint
        datetime timestamp
    }

    FIELD_OBSERVATION {
        string id PK "obs_uuid (append-only rev-1)"
        string farmId FK
        string actorId FK "human | bot | robot"
        string actorType "human | bot | robot"
        string category "pestDisease | irrigationLeak | soilMoisture | cropHealth | equipmentIssue | wildlife | weather | general"
        string summary
        string notes
        string locationNodeId FK "optional"
        string assetId FK "optional"
        json geoPoint "optional GPS pin"
        json metrics "optional sensor/visual readings"
        datetime timestamp
    }

    BOT_EVENT {
        string id PK "botevt_uuid (append-only rev-1)"
        string farmId FK
        string botActorId FK "AI bot that generated alert"
        string severity "info | warning | critical"
        string title
        string recommendation
        json sourceObservationIds "linked FIELD_OBSERVATION ids"
        string locationNodeId FK "optional"
        string assetId FK "optional"
        json geoPoint "optional map pin"
        datetime timestamp
    }

    TELEMETRY_PING {
        string id PK "tel_targetId_epochMs (rev-1 + TTL)"
        string farmId FK
        string targetType "Actor | Asset"
        string targetId FK "links to main doc"
        string source "gps | camera | beacon | manual"
        string sourceDeviceId "rover GPS or camera ID"
        json geoPoint
        double headingDegrees
        double speedMps
        double batteryPercent
        datetime timestamp
        datetime expiresAt "CBL setDocumentExpiration + CB maxTTL"
    }

    ACTIVITY_LOG {
        string id PK "append-only (rev-1)"
        string farmId FK
        string actorId FK
        string actorType "human | bot | robot"
        string action
        string targetType
        string targetId
        string summary
        json geoPoint
        datetime timestamp
    }

    FARM ||--o{ ACTOR : "has"
    FARM ||--o{ LOCATION_NODE : "divided into"
    FARM ||--|| STRUCTURE_CATALOG : "global structure JSON"
    FARM ||--o{ STRUCTURE : "contains structures"
    STRUCTURE_CATALOG ||--o{ STRUCTURE : "defines typeId & default fields"
    LOCATION_NODE ||--o{ LOCATION_NODE : "parent of (Zone -> Sub-Zone -> Bed)"
    LOCATION_NODE ||--o{ PLANTING : "hosts trees & crops"
    LOCATION_NODE ||--o{ FARM_ASSET : "currently holds"

    FARM ||--o{ FARM_ASSET : "owns"
    ACTOR ||--o{ FARM_ASSET : "assigned to"

    FARM_ASSET ||--o{ INVENTORY_TRANSACTION : "ledger of stock"
    LOCATION_NODE ||--o{ INVENTORY_TRANSACTION : "input applied at"
    ACTOR ||--o{ INVENTORY_TRANSACTION : "recorded by"

    PLANTING ||--o{ HARVEST_LOG : "yields"
    LOCATION_NODE ||--o{ HARVEST_LOG : "harvested from"
    ACTOR ||--o{ HARVEST_LOG : "harvested by"

    FARM ||--o{ FARM_TASK : "schedules"
    ACTOR ||--o{ FARM_TASK : "assigned to"
    LOCATION_NODE ||--o{ FARM_TASK : "targets"
    FARM_ASSET ||--o{ FARM_TASK : "uses or maintains"
    PLANTING ||--o{ FARM_TASK : "tends"

    FARM_TASK ||--o{ TASK_EVENT : "status history"
    ACTOR ||--o{ TASK_EVENT : "executed by"

    ACTOR ||--o{ FIELD_OBSERVATION : "logs field observation"
    LOCATION_NODE ||--o{ FIELD_OBSERVATION : "observed at"
    FARM_ASSET ||--o{ FIELD_OBSERVATION : "observed on"
    ACTOR ||--o{ BOT_EVENT : "AI bot interprets observations"
    FIELD_OBSERVATION }o--o{ BOT_EVENT : "triggers admin alert"

    ACTOR ||--o{ TELEMETRY_PING : "TTL-linked telemetry"
    FARM_ASSET ||--o{ TELEMETRY_PING : "TTL-linked telemetry"
    ACTOR ||--o{ ACTIVITY_LOG : "audit trail"
```

---

## 2. Couchbase Storage, Versioning & TTL Strategy

To prevent Couchbase revision-tree bloat (`_rev` growth, `_sync` xattr overhead, and replication storms) while maintaining 100% offline-first operation:

| Tier | Collection / Transport | Mutability | TTL / Retention | Document Types |
| :--- | :--- | :--- | :--- | :--- |
| **1. Master & GIS Data** | Main synced collection (`_default`) | Low-churn versioned (Admin-owned) | Permanent | `FARM`, `ACTOR`, `LOCATION_NODE`, `STRUCTURE_CATALOG`, `STRUCTURE`, `PLANTING`, `FARM_ASSET`, `FARM_TASK` |
| **2. Operational Ledgers & AI Signals** | Main synced collection (`_default`) | **Append-only (Rev-1 only)** — zero offline merge conflicts | Permanent (organic audit trail) | `INVENTORY_TRANSACTION`, `TASK_EVENT`, `FIELD_OBSERVATION`, `BOT_EVENT`, `HARVEST_LOG`, `ACTIVITY_LOG` |
| **3. Offline Telemetry / Breadcrumbs** | Dedicated **`telemetry` collection** | **Unversioned / Single-revision (Rev-1 only, never mutated)** linked via `targetId` | **TTL expiration** (`collection.setDocumentExpiration` in CBL + `maxTTL` on Couchbase Server, e.g. 1h–24h). Purges with **zero `_deleted` tombstones**. | `TELEMETRY_PING` |
| **4. Real-Time Live Tracking (1 Hz+)** | Unversioned LAN ephemeral channel (MQTT / WebSocket / Couchbase Ephemeral Bucket) | Ephemeral (in-memory, no sync revision history) | 60s–5m | High-frequency robot RTK-GPS & camera detections |

---

## 3. Offline Conflict-Free Design Rules & Multi-Actor Sync Channels

1. **Never mutate inventory stock counts directly:** Record `+delta` / `-delta` as append-only `INVENTORY_TRANSACTION` documents so concurrent offline workers never overwrite each other's stock updates.
2. **Never mutate `FARM_TASK` from workers/robots for progress:** Admin creates/edits `FARM_TASK`; Humans, Bots, and Robots append `TASK_EVENT` (`claimed`, `started`, `progress`, `blocked`, `completed`) documents.
3. **Never write telemetry onto `ACTOR` or `FARM_ASSET`:** Keep high-frequency positions in unversioned/TTL-expiring documents linked by `targetId`.
4. **Admin-Only Governance:** Only Admins can create `ACTOR` documents (inside Settings), assign `FARM_ASSET.assignedActorId`, draw/edit farm layout, and create `FARM_TASK`s.
5. **Observation → AI Bot → Admin Event Pipeline:** Any actor (Human, Robot, or Bot) logs append-only `FIELD_OBSERVATION` docs (with optional map GPS pin). AI Bots subscribe to `farm:<farmId>:observations` and emit append-only `BOT_EVENT` alerts routed to `farm:<farmId>:admin`.
6. **Role-Scoped Sync Gateway Channels (`deployment/sync_function.js`):**
   - `farm:<farmId>:layout` — **All actors (Admin, Workers, Bots, Robots):** Farm boundary, Zones/Sub-Zones/Beds/Trees/Lines, Structures & Catalog, Assets (so actors see their assigned assets on the offline map), and Actors directory.
   - `actor:<actorId>:tasks` — **Per-actor private channel:** Only `FARM_TASK` and `TASK_EVENT` documents assigned to that specific actor.
   - `farm:<farmId>:observations` — **AI Bots & Admin:** Append-only `FIELD_OBSERVATION` documents logged by field actors.
   - `farm:<farmId>:admin` — **Admin Workstation only:** Full visibility of all tasks, all `TASK_EVENT`s, `BOT_EVENT` AI alerts, and `ACTIVITY_LOG` audit trail.
