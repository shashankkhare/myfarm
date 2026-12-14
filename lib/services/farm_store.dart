import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:latlong2/latlong.dart';
import 'package:myfarm_shared/myfarm_shared.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import 'esp32_node_provisioner.dart';
import 'gis_geometry.dart';
import 'natural_language_bot_compiler.dart';
import 'offline_tile_manager.dart';

/// Central offline-first application store for MyFarm.
/// Backed by embedded Couchbase Lite (`cbl`) and replicates over the farm's
/// local network to the central Couchbase Server + Sync Gateway.
class FarmStore extends ChangeNotifier {
  static const _uuid = Uuid();

  static const _prefGatewayUrl = 'myfarm_gateway_url';
  static const _prefSyncUser = 'myfarm_sync_user';
  static const _prefSyncPass = 'myfarm_sync_pass';
  static const _prefContinuous = 'myfarm_sync_continuous';
  static const _prefActiveActorId = 'myfarm_active_actor_id';
  static const _prefTileServerUrl = 'myfarm_tile_server_url';

  FarmDatabaseBackend? _backend;
  StreamSubscription<void>? _dataSub;
  StreamSubscription<SyncStatusSnapshot>? _syncSub;

  bool _initialized = false;
  String? _initError;

  Farm? _farm;
  List<Actor> _actors = [];
  List<LocationNode> _locations = [];
  StructureCatalog? _structureCatalog;
  List<FarmStructure> _structures = [];
  List<FarmAsset> _assets = [];
  List<FarmTask> _tasks = [];
  List<TaskEvent> _taskEvents = [];
  List<FieldObservation> _observations = [];
  List<BotEvent> _botEvents = [];
  List<BotDefinition> _botDefinitions = [];
  List<ActivityLog> _logs = [];
  List<TelemetryPing> _telemetryPings = [];
  Actor? _activeActor;

  SyncStatusSnapshot _syncStatus = const SyncStatusSnapshot();
  String _gatewayUrl =
      Platform.isLinux ? 'ws://127.0.0.1:4984/myfarm' : 'ws://192.168.1.50:4984/myfarm';
  String _syncUsername = 'myfarm_sync';
  String _syncPassword = 'myfarm_sync_pass';
  bool _continuousSync = true;
  String _tileServerUrl = OfflineTilePackManager.defaultTileTemplate;

  bool get initialized => _initialized;
  String? get initError => _initError;
  Farm? get farm => _farm;
  List<Actor> get actors => _actors;
  List<LocationNode> get locations => _locations;
  StructureCatalog get structureCatalog =>
      _structureCatalog ?? StructureCatalog.defaults(_farm?.id ?? 'default');
  List<StructureTypeDef> get structureTypes =>
      structureCatalog.types.values.toList();
  List<FarmStructure> get structures => _structures;
  List<FarmAsset> get assets => _assets;
  List<FarmTask> get tasks => _tasks;
  List<TaskEvent> get taskEvents => _taskEvents;
  List<FieldObservation> get observations => _observations;
  List<BotEvent> get botEvents => _botEvents;
  List<BotDefinition> get botDefinitions => _botDefinitions;

  BotDefinition? botDefinitionForActor(String actorId) {
    for (final d in _botDefinitions) {
      if (d.actorId == actorId) return d;
    }
    return null;
  }

  List<ActivityLog> get logs => _logs;
  List<TelemetryPing> get telemetryPings => _telemetryPings;
  Actor? get activeActor => _activeActor;
  bool get needsFarmSetup => _initialized && _farm == null;
  bool get isAdmin => _farm == null ? true : (_activeActor?.isAdmin ?? false);

  /// Tasks visible to the active actor:
  /// - Admin sees all farm tasks
  /// - Non-Admin actors (Workers, Bots, Robots) see only their own assigned tasks
  List<FarmTask> get visibleTasks {
    if (isAdmin || _activeActor == null) return _tasks;
    final uid = _activeActor!.id;
    return _tasks.where((t) => t.assignedActorId == uid).toList();
  }

  /// Assets assigned directly to the active actor (or linked to their assigned tasks).
  List<FarmAsset> get assignedAssetsForActiveActor {
    final uid = _activeActor?.id;
    if (uid == null) return const [];
    final taskAssetIds = _tasks
        .where((t) => t.assignedActorId == uid && t.assetId != null)
        .map((t) => t.assetId!)
        .toSet();
    return _assets
        .where((a) => a.assignedActorId == uid || taskAssetIds.contains(a.id))
        .toList();
  }

  TaskEvent? latestEventForTask(String taskId) {
    for (final e in _taskEvents) {
      if (e.taskId == taskId) return e;
    }
    return null;
  }

  /// Conflict-free task status derived from the latest append-only [TaskEvent].
  TaskStatus effectiveTaskStatus(FarmTask task) {
    final latest = latestEventForTask(task.id);
    if (latest != null) return latest.eventType.resultingStatus;
    return task.status;
  }

  /// Currently running (in-progress or blocked) tasks visible to the active actor.
  List<FarmTask> get runningTasks => visibleTasks.where((t) {
        final s = effectiveTaskStatus(t);
        return s == TaskStatus.inProgress || s == TaskStatus.blocked;
      }).toList();

  /// Upcoming (todo / scheduled) tasks visible to the active actor,
  /// ordered by earliest due date first, then priority.
  List<FarmTask> get upcomingTasks {
    final list = visibleTasks
        .where((t) => effectiveTaskStatus(t) == TaskStatus.todo)
        .toList();
    list.sort((a, b) {
      if (a.dueDate != null && b.dueDate != null) {
        return a.dueDate!.compareTo(b.dueDate!);
      }
      if (a.dueDate != null) return -1;
      if (b.dueDate != null) return 1;
      return b.priority.index.compareTo(a.priority.index);
    });
    return list;
  }

  SyncStatusSnapshot get syncStatus => _syncStatus;
  String get gatewayUrl => _gatewayUrl;
  String get syncUsername => _syncUsername;
  String get syncPassword => _syncPassword;
  bool get continuousSync => _continuousSync;
  String get tileServerUrl => _tileServerUrl;

  String get _deviceId => '${Platform.operatingSystem}_${Platform.localHostname}';

  List<LocationNode> get zones =>
      _locations.where((l) => l.kind == LocationKind.zone).toList();

  List<FarmAsset> get immovableAssets =>
      _assets.where((a) => a.isImmovable).toList();

  List<FarmAsset> get movableAssets =>
      _assets.where((a) => a.isMovable).toList();

  List<LocationNode> childrenOf(String? parentId) =>
      _locations.where((l) => l.parentId == parentId).toList();

  LocationNode? locationById(String? id) {
    if (id == null) return null;
    for (final l in _locations) {
      if (l.id == id) return l;
    }
    return null;
  }

  Actor? actorById(String? id) {
    if (id == null) return null;
    for (final a in _actors) {
      if (a.id == id) return a;
    }
    return null;
  }

  List<FarmAsset> assetsAtLocation(String locationId) {
    return _assets.where((a) {
      return a.placement.locationNodeId == locationId ||
          a.placement.subZoneId == locationId ||
          a.placement.zoneId == locationId;
    }).toList();
  }

  String describePlacement(AssetPlacement placement) {
    final parts = <String>[];
    final node = locationById(placement.locationNodeId);
    final subZone = locationById(placement.subZoneId);
    final zone = locationById(placement.zoneId);

    if (zone != null) parts.add(zone.name);
    if (subZone != null && subZone.id != zone?.id) parts.add(subZone.name);
    if (node != null && node.id != subZone?.id && node.id != zone?.id) {
      parts.add(node.name);
    }
    if (placement.fieldLabel != null && placement.fieldLabel!.isNotEmpty) {
      parts.add(placement.fieldLabel!);
    }
    if (parts.isEmpty && placement.geoPoint != null) {
      return 'GPS (${placement.geoPoint})';
    }
    return parts.isEmpty ? 'Unplaced' : parts.join(' › ');
  }

  Future<void> init({String? customDbDirectory}) async {
    if (_initialized) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      _gatewayUrl = prefs.getString(_prefGatewayUrl) ?? _gatewayUrl;
      _syncUsername = prefs.getString(_prefSyncUser) ?? _syncUsername;
      _syncPassword = prefs.getString(_prefSyncPass) ?? _syncPassword;
      _continuousSync = prefs.getBool(_prefContinuous) ?? true;
      final savedTileUrl = prefs.getString(_prefTileServerUrl);
      if (savedTileUrl != null &&
          !savedTileUrl.contains('tile.openstreetmap.org')) {
        _tileServerUrl = savedTileUrl;
      } else {
        _tileServerUrl = OfflineTilePackManager.defaultTileTemplate;
      }

      final appDocDir = await getApplicationDocumentsDirectory();
      farmLog.attachLogDir('${appDocDir.path}/myfarm_logs');

      final dbDirPath = customDbDirectory ?? '${appDocDir.path}/myfarm_cblite';
      final dbDir = Directory(dbDirPath);
      if (!dbDir.existsSync()) {
        dbDir.createSync(recursive: true);
      }

      farmLog.i('Initializing FarmStore (device=$_deviceId)');
      _backend = await FarmDatabaseBackend.open(
        name: 'myfarm_db',
        directory: dbDirPath,
      );

      _syncSub = _backend!.syncStatusStream.listen((status) {
        _syncStatus = status;
        notifyListeners();
      });

      _dataSub = _backend!.onDataChanged.listen((_) {
        refreshAll();
      });

      final farms = await _backend!.getFarms();
      if (farms.isNotEmpty) {
        _farm = farms.first;
      }

      await refreshAll();

      final savedActorId = prefs.getString(_prefActiveActorId);
      if (savedActorId != null) {
        _activeActor = actorById(savedActorId);
      }
      _activeActor ??= _actors.isNotEmpty ? _actors.first : null;

      _initialized = true;
      farmLog.i(
        'FarmStore initialized (farm=${_farm?.name ?? 'NOT_SET'}, locations=${_locations.length}, assets=${_assets.length})',
      );
      notifyListeners();
    } catch (e, st) {
      farmLog.e('FarmStore initialization failed', error: e, stackTrace: st);
      _initError = e.toString();
      notifyListeners();
    }
  }

  /// First-time Admin setup: creates the Farm with its drawn GIS boundary and
  /// initializes the default Farm Admin actor in Couchbase Lite.
  Future<Farm> setupNewFarm({
    required String name,
    String? description,
    required GeoPoint center,
    required List<GeoPoint> boundary,
    double? totalAreaAcres,
  }) async {
    final backend = _backend!;
    final farmId = 'farm_${_uuid.v4().substring(0, 8)}';
    const adminId = 'actor_human_admin';
    final audit = AuditMetadata.create(
      actorId: adminId,
      actorType: ActorType.human,
      deviceId: _deviceId,
    );

    final farm = Farm(
      id: farmId,
      name: name.trim(),
      description:
          description?.trim().isEmpty == true ? null : description?.trim(),
      center: center,
      boundary: boundary,
      totalAreaAcres: totalAreaAcres,
      organicCertified: true,
      audit: audit,
    );
    await backend.saveFarm(farm);
    _farm = farm;

    final adminActor = Actor(
      id: adminId,
      farmId: farmId,
      name: 'Farm Admin',
      actorType: ActorType.human,
      role: ActorRole.admin,
      capabilities: const ['admin', 'gis_mapping', 'actor_management'],
      lastSeenAt: DateTime.now().toUtc(),
      audit: audit,
    );
    await backend.saveActor(adminActor);
    _activeActor = adminActor;

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefActiveActorId, adminActor.id);

    await _recordLog(
      action: 'farm_created',
      targetType: DocType.farm,
      targetId: farmId,
      summary:
          'Created farm "${farm.name}" with ${boundary.length}-point GIS boundary',
      geoPoint: center,
    );

    await refreshAll();
    return farm;
  }

  /// Updates an existing farm's boundary polygon and/or metadata from the GIS Map Editor.
  Future<void> updateFarmBoundary({
    required GeoPoint center,
    required List<GeoPoint> boundary,
    double? totalAreaAcres,
  }) async {
    final current = _farm;
    if (current == null) return;
    final actor = _activeActor;
    final updated = current.copyWith(
      center: center,
      boundary: boundary,
      totalAreaAcres: totalAreaAcres ?? current.totalAreaAcres,
      audit: current.audit.touch(
        actorId: actor?.id ?? 'actor_human_admin',
        actorType: actor?.actorType ?? ActorType.human,
        deviceId: _deviceId,
      ),
    );
    await _backend!.saveFarm(updated);
    await _recordLog(
      action: 'farm_boundary_updated',
      targetType: DocType.farm,
      targetId: updated.id,
      summary:
          'Updated "${updated.name}" GIS boundary (${boundary.length} vertices)',
      geoPoint: center,
    );
    await refreshAll();
  }

  /// Updates an existing Plot, Zone, Bed, Tree, or Structure from the GIS Map Editor.
  Future<void> updateLocation(LocationNode updated) async {
    final actor = _activeActor;
    final stamped = updated.copyWith(
      audit: updated.audit.touch(
        actorId: actor?.id ?? 'actor_human_admin',
        actorType: actor?.actorType ?? ActorType.human,
        deviceId: _deviceId,
      ),
    );
    await _backend!.saveLocation(stamped);
    await _recordLog(
      action: 'location_updated',
      targetType: DocType.locationNode,
      targetId: stamped.id,
      summary: 'Edited ${stamped.kind.displayName} "${stamped.name}" on map',
      geoPoint: stamped.effectiveCenter,
    );
    await refreshAll();
  }

  /// Deletes a Plot, Zone, Bed, Tree, or Structure from Couchbase Lite.
  Future<void> deleteLocation(LocationNode node) async {
    await _backend!.deleteDocument(node.id);
    await _recordLog(
      action: 'location_deleted',
      targetType: DocType.locationNode,
      targetId: node.id,
      summary: 'Deleted ${node.kind.displayName} "${node.name}"',
      geoPoint: node.effectiveCenter,
    );
    await refreshAll();
  }

  // =========================================================================
  // Structures & Global Structure Catalog JSON
  // =========================================================================

  Future<StructureTypeDef> saveStructureTypeDef({
    required String name,
    String? description,
    required GisGeometryType geometryType,
    int colorValue = 0xFF7B4B2A,
    Map<String, dynamic> defaultFieldValues = const {},
  }) async {
    final slug = name
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
        .replaceAll(RegExp(r'^_|_$'), '');
    final typeId = 'user_${slug.isEmpty ? _uuid.v4().substring(0, 6) : slug}';
    final def = StructureTypeDef(
      typeId: typeId,
      name: name.trim(),
      description:
          description?.trim().isEmpty == true ? null : description?.trim(),
      geometryType: geometryType,
      colorValue: colorValue,
      defaultFieldValues: defaultFieldValues,
      isPredefined: false,
    );
    final updatedCatalog = structureCatalog.withType(def, _newAudit());
    await _backend!.saveStructureCatalog(updatedCatalog);
    await _recordLog(
      action: 'structure_type_defined',
      targetType: DocType.structureCatalog,
      targetId: updatedCatalog.id,
      summary:
          'Added structure type "${def.name}" (${def.typeId}, ${geometryType.displayName}) to global catalog',
    );
    await refreshAll();
    return def;
  }

  Future<void> deleteStructureTypeDef(String typeId) async {
    final existing = structureCatalog.typeById(typeId);
    if (existing == null || existing.isPredefined) return;
    final updatedCatalog = structureCatalog.withoutType(typeId, _newAudit());
    await _backend!.saveStructureCatalog(updatedCatalog);
    await _recordLog(
      action: 'structure_type_deleted',
      targetType: DocType.structureCatalog,
      targetId: updatedCatalog.id,
      summary: 'Removed custom structure type "${existing.name}" ($typeId)',
    );
    await refreshAll();
  }

  Future<FarmStructure> createStructure({
    required String typeId,
    required String name,
    String? code,
    String? zoneId,
    String? subZoneId,
    required StructureGeometry geometry,
    double? areaSqMeters,
    double? lengthMeters,
    Map<String, dynamic> fieldValues = const {},
  }) async {
    final farmId = _farm!.id;
    final structure = FarmStructure(
      id: 'struct_${_uuid.v4().substring(0, 8)}',
      farmId: farmId,
      typeId: typeId,
      name: name.trim(),
      code: code?.trim().isEmpty == true ? null : code?.trim(),
      zoneId: zoneId,
      subZoneId: subZoneId,
      geometry: geometry,
      areaSqMeters: areaSqMeters,
      lengthMeters: lengthMeters,
      fieldValues: fieldValues,
      audit: _newAudit(),
    );
    await _backend!.saveStructure(structure);
    await _recordLog(
      action: 'structure_created',
      targetType: DocType.structure,
      targetId: structure.id,
      summary:
          'Created structure "${structure.name}" (typeId=$typeId, ${geometry.type.displayName})',
      geoPoint: geometry.effectiveCenter,
    );
    await refreshAll();
    return structure;
  }

  Future<void> updateStructure(FarmStructure updated) async {
    final actor = _activeActor;
    final stamped = updated.copyWith(
      audit: updated.audit.touch(
        actorId: actor?.id ?? 'actor_human_admin',
        actorType: actor?.actorType ?? ActorType.human,
        deviceId: _deviceId,
      ),
    );
    await _backend!.saveStructure(stamped);
    await _recordLog(
      action: 'structure_updated',
      targetType: DocType.structure,
      targetId: stamped.id,
      summary: 'Edited structure "${stamped.name}" on map',
      geoPoint: stamped.geometry.effectiveCenter,
    );
    await refreshAll();
  }

  Future<void> deleteStructure(FarmStructure structure) async {
    await _backend!.deleteDocument(structure.id);
    await _recordLog(
      action: 'structure_deleted',
      targetType: DocType.structure,
      targetId: structure.id,
      summary: 'Deleted structure "${structure.name}"',
      geoPoint: structure.geometry.effectiveCenter,
    );
    await refreshAll();
  }

  /// Optional helper to populate sample organic farm data for testing/demos.
  Future<void> loadSampleOrganicFarm() async {
    await _seedInitialOrganicFarm();
    await refreshAll();
    if (_actors.isNotEmpty) {
      await setActiveActor(_actors.first);
    }
  }

  Future<void> refreshAll() async {
    final backend = _backend;
    if (backend == null) return;

    final farms = await backend.getFarms();
    if (farms.isNotEmpty) {
      _farm = farms.first;
    }
    final farmId = _farm?.id;
    if (farmId == null) return;

    _actors = await backend.getActors(farmId);
    _locations = await backend.getLocations(farmId);
    _structureCatalog = await backend.getStructureCatalog(farmId);
    _structures = await backend.getStructures(farmId);
    _assets = await backend.getAssets(farmId);
    _tasks = await backend.getTasks(farmId);
    _taskEvents = await backend.getTaskEvents(farmId);
    _observations = await backend.getObservations(farmId);
    _botEvents = await backend.getBotEvents(farmId);
    _botDefinitions = await backend.getBotDefinitions(farmId);
    _logs = await backend.getActivityLogs(farmId);
    _telemetryPings = await backend.getTelemetryPings(farmId);

    if (_activeActor != null) {
      _activeActor = actorById(_activeActor!.id) ??
          (_actors.isNotEmpty ? _actors.first : null);
    } else if (_actors.isNotEmpty) {
      _activeActor = _actors.first;
    }

    notifyListeners();
  }

  /// Resolves an actor's current spatial location as `Zone > Sub-Zone`,
  /// `Zone`, `On Farm`, or `Outside` using live [TelemetryPing] coordinates
  /// (falling back to latest geo-tagged [TaskEvent] / [FieldObservation]) and
  /// `turf`-backed polygon containment.
  String resolveActorLocationLabel(Actor actor) {
    GeoPoint? pt;
    for (final ping in _telemetryPings) {
      if (ping.targetId == actor.id) {
        pt = ping.geoPoint;
        break;
      }
    }
    if (pt == null) {
      for (final evt in _taskEvents) {
        if (evt.actorId == actor.id && evt.geoPoint != null) {
          pt = evt.geoPoint;
          break;
        }
      }
    }
    if (pt == null) {
      for (final obs in _observations) {
        if (obs.actorId == actor.id && obs.geoPoint != null) {
          pt = obs.geoPoint;
          break;
        }
      }
    }
    if (pt == null) return 'Outside';

    final latLng = LatLng(pt.latitude, pt.longitude);

    LocationNode? matchedSubZone;
    for (final loc in _locations) {
      if (loc.kind == LocationKind.subZone && loc.boundary.length >= 3) {
        final poly =
            loc.boundary.map((p) => LatLng(p.latitude, p.longitude)).toList();
        if (GisGeometry.containsPoint(poly, latLng)) {
          matchedSubZone = loc;
          break;
        }
      }
    }

    LocationNode? matchedZone;
    if (matchedSubZone != null) {
      matchedZone = locationById(matchedSubZone.zoneId) ??
          locationById(matchedSubZone.parentId);
    }
    if (matchedZone == null) {
      for (final loc in _locations) {
        if (loc.kind == LocationKind.zone && loc.boundary.length >= 3) {
          final poly =
              loc.boundary.map((p) => LatLng(p.latitude, p.longitude)).toList();
          if (GisGeometry.containsPoint(poly, latLng)) {
            matchedZone = loc;
            break;
          }
        }
      }
    }

    if (matchedZone != null && matchedSubZone != null) {
      return '${matchedZone.name} > ${matchedSubZone.name}';
    }
    if (matchedZone != null) {
      return matchedZone.name;
    }
    if (matchedSubZone != null) {
      return matchedSubZone.name;
    }

    final farmBoundary = _farm?.boundary ?? const <GeoPoint>[];
    if (farmBoundary.length >= 3) {
      final poly =
          farmBoundary.map((p) => LatLng(p.latitude, p.longitude)).toList();
      if (GisGeometry.containsPoint(poly, latLng)) {
        return 'On Farm';
      }
    }
    return 'Outside';
  }

  Future<void> setActiveActor(Actor actor) async {
    final updated = actor.copyWith(lastSeenAt: DateTime.now().toUtc());
    _activeActor = updated;
    if (_backend != null) {
      await _backend!.saveActor(updated);
      final idx = _actors.indexWhere((a) => a.id == updated.id);
      if (idx != -1) _actors[idx] = updated;
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefActiveActorId, updated.id);
    notifyListeners();
  }

  AuditMetadata _newAudit() {
    final actor = _activeActor;
    return AuditMetadata.create(
      actorId: actor?.id ?? 'actor_admin',
      actorType: actor?.actorType ?? ActorType.human,
      deviceId: _deviceId,
    );
  }

  Future<void> _recordLog({
    required String action,
    required String targetType,
    required String targetId,
    required String summary,
    GeoPoint? geoPoint,
  }) async {
    final backend = _backend;
    final farmId = _farm?.id;
    if (backend == null || farmId == null) return;

    final actor = _activeActor;
    final log = ActivityLog(
      id: 'log_${_uuid.v4()}',
      farmId: farmId,
      actorId: actor?.id ?? 'actor_admin',
      actorName: actor?.name ?? 'Farm Admin',
      actorType: actor?.actorType ?? ActorType.human,
      action: action,
      targetType: targetType,
      targetId: targetId,
      summary: summary,
      timestamp: DateTime.now().toUtc(),
      geoPoint: geoPoint,
      deviceId: _deviceId,
    );
    await backend.appendLog(log);
  }

  // =========================================================================
  // Admin Actor Management (Humans, Bots, Robots)
  // =========================================================================

  Future<Actor> createActor({
    required String name,
    required ActorType actorType,
    required ActorRole role,
    List<String> capabilities = const [],
    String? hardwareId,
  }) async {
    if (!isAdmin) {
      throw StateError('Only an Admin can create new actors.');
    }
    final farmId = _farm!.id;
    final actor = Actor(
      id: 'actor_${actorType.name}_${_uuid.v4().substring(0, 8)}',
      farmId: farmId,
      name: name.trim(),
      actorType: actorType,
      role: role,
      capabilities: capabilities,
      hardwareId: hardwareId?.trim().isEmpty == true ? null : hardwareId?.trim(),
      lastSeenAt: DateTime.now().toUtc(),
      audit: _newAudit(),
    );
    await _backend!.saveActor(actor);
    await _recordLog(
      action: 'actor_created',
      targetType: DocType.actor,
      targetId: actor.id,
      summary:
          'Created ${actor.actorType.displayName} actor "${actor.name}" (${actor.role.displayName})',
    );
    await refreshAll();
    return actor;
  }

  Future<void> toggleActorActive(Actor actor) async {
    if (!isAdmin) {
      throw StateError('Only an Admin can modify actors.');
    }
    final updated = actor.copyWith(
      active: !actor.active,
      audit: actor.audit.touch(
        actorId: _activeActor!.id,
        actorType: _activeActor!.actorType,
        deviceId: _deviceId,
      ),
    );
    await _backend!.saveActor(updated);
    await _recordLog(
      action: 'actor_updated',
      targetType: DocType.actor,
      targetId: actor.id,
      summary: '${updated.active ? 'Enabled' : 'Disabled'} actor "${actor.name}"',
    );
    await refreshAll();
  }

  /// Admin-only: edits an existing [Actor]'s details.
  Future<Actor> updateActor(
    Actor existing, {
    required String name,
    required ActorType actorType,
    required ActorRole role,
    List<String> capabilities = const [],
    String? hardwareId,
    bool? active,
  }) async {
    if (!isAdmin) {
      throw StateError('Only an Admin can edit actors.');
    }
    final updated = Actor(
      id: existing.id,
      farmId: existing.farmId,
      name: name.trim(),
      actorType: actorType,
      role: role,
      active: active ?? existing.active,
      capabilities: capabilities,
      hardwareId:
          hardwareId?.trim().isEmpty == true ? null : hardwareId?.trim(),
      lastSeenAt: existing.lastSeenAt,
      audit: existing.audit.touch(
        actorId: _activeActor?.id ?? 'actor_admin',
        actorType: _activeActor?.actorType ?? ActorType.human,
        deviceId: _deviceId,
      ),
    );
    await _backend!.saveActor(updated);
    await _recordLog(
      action: 'actor_updated',
      targetType: DocType.actor,
      targetId: updated.id,
      summary:
          'Updated ${updated.actorType.displayName} actor "${updated.name}" (${updated.role.displayName})',
    );
    await refreshAll();
    return updated;
  }

  /// Admin-only: deletes an [Actor] (cannot delete the currently active actor).
  Future<void> deleteActor(Actor actor) async {
    if (!isAdmin) {
      throw StateError('Only an Admin can delete actors.');
    }
    if (_activeActor?.id == actor.id) {
      throw StateError('Cannot delete the currently active actor.');
    }
    await _backend!.deleteActor(actor.id);
    for (final def in _botDefinitions.where((d) => d.actorId == actor.id)) {
      await _backend!.deleteBotDefinition(def.id);
    }
    await _recordLog(
      action: 'actor_deleted',
      targetType: DocType.actor,
      targetId: actor.id,
      summary:
          'Deleted ${actor.actorType.displayName} actor "${actor.name}" (${actor.role.displayName})',
    );
    await refreshAll();
  }

  /// Admin-only: creates a Bot [Actor] and its compiled [BotDefinition] from a
  /// plain-English [CompiledBotDraft] so the local Ollama + MCP Bot Runner can
  /// execute it automatically on the Farm LAN.
  Future<BotDefinition> createBotFromDraft(CompiledBotDraft draft) async {
    if (!isAdmin) {
      throw StateError('Only an Admin can create bots.');
    }
    final farmId = _farm!.id;
    final shortId = _uuid.v4().substring(0, 8);
    final actorId = 'actor_bot_$shortId';
    final audit = _newAudit();

    final capabilities = <String>[
      if (draft.metric != null) draft.metric!,
      if (draft.observationCategory != null) draft.observationCategory!.name,
      draft.triggerKind.name,
      'ollama_mcp',
    ];

    final botActor = Actor(
      id: actorId,
      farmId: farmId,
      name: draft.name,
      actorType: ActorType.bot,
      role: ActorRole.bot,
      capabilities: capabilities,
      lastSeenAt: DateTime.now().toUtc(),
      audit: audit,
    );

    final def = BotDefinition(
      id: 'botdef_$shortId',
      farmId: farmId,
      actorId: actorId,
      name: draft.name,
      naturalLanguagePrompt: draft.naturalLanguagePrompt,
      triggerKind: draft.triggerKind,
      intervalMinutes: draft.intervalMinutes,
      locationNodeId: draft.locationNodeId,
      locationLabel: draft.locationLabel,
      assetId: draft.assetId,
      assetLabel: draft.assetLabel,
      observationCategory: draft.observationCategory,
      metric: draft.metric,
      operator: draft.operator,
      threshold: draft.threshold,
      unit: draft.unit,
      keyword: draft.keyword,
      allowedTools: draft.allowedTools,
      alertSeverity: draft.alertSeverity,
      enabled: true,
      audit: audit,
    );

    await _backend!.saveActor(botActor);
    await _backend!.saveBotDefinition(def);
    await _recordLog(
      action: 'bot_created',
      targetType: DocType.botDefinition,
      targetId: def.id,
      summary: 'Created English bot "${def.name}" (${def.ruleSummary})',
    );
    await refreshAll();
    return def;
  }

  /// Admin-only: saves a verified ESP32 sensor/valve node after USB flashing
  /// and receiving its live MAC ID + sensor handshake.
  Future<FarmAsset> registerEsp32Node({
    required String assetId,
    required String name,
    required NodeRegistrationHandshake handshake,
    required bool isTHigrow,
    required bool hasValveRelay,
    LocationNode? location,
  }) async {
    if (!isAdmin) {
      throw StateError('Only an Admin can register sensor/valve nodes.');
    }
    final farmId = _farm!.id;
    final placement = AssetPlacement(
      locationNodeId: location?.id,
      zoneId: location?.kind == LocationKind.zone
          ? location?.id
          : location?.zoneId,
      subZoneId: location?.kind == LocationKind.subZone
          ? location?.id
          : location?.subZoneId,
      geoPoint: location?.effectiveCenter ?? _farm?.center,
      fieldLabel: location?.name,
    );

    final asset = FarmAsset(
      id: assetId,
      farmId: farmId,
      name: name.trim(),
      code: handshake.macAddress,
      category: handshake.isGateway || (hasValveRelay && !isTHigrow)
          ? AssetCategory.infrastructure
          : AssetCategory.sensor,
      mobility: AssetMobility.immovable,
      placement: placement,
      attributes: {
        'nodeType': handshake.isGateway ? 'esp32_gateway' : 'esp32_mesh',
        'role': handshake.isGateway ? 'mesh_gateway' : 'field_node',
        'mac': handshake.macAddress,
        'boardProfile': handshake.isGateway
            ? 'USB Mesh Root Gateway'
            : (isTHigrow ? 'LilyGO T-Higrow' : 'ESP32 DevKit'),
        'hasValveRelay': handshake.isGateway ? false : hasValveRelay,
        'registeredPort': handshake.port,
        'registeredAt': DateTime.now().toUtc().toIso8601String(),
        'initialReadings': handshake.initialReadings,
        'readingsSummary': handshake.readingsSummary,
        if (handshake.i2cSummary != null && handshake.i2cSummary!.isNotEmpty)
          'i2cAddrs': handshake.i2cSummary,
      },
      audit: _newAudit(),
    );

    await _backend!.saveAsset(asset);
    await _recordLog(
      action: handshake.isGateway ? 'gateway_registered' : 'node_registered',
      targetType: DocType.asset,
      targetId: asset.id,
      summary:
          'Registered ${handshake.isGateway ? 'Mesh Gateway' : 'ESP32 node'} "${asset.name}" (MAC ${handshake.macAddress} • ${handshake.readingsSummary})',
      geoPoint: placement.geoPoint,
    );
    await refreshAll();
    return asset;
  }

  /// Admin-only: deregisters a previously registered ESP32 sensor/valve node.
  Future<void> deregisterEsp32Node(FarmAsset asset) async {
    if (!isAdmin) {
      throw StateError('Only an Admin can deregister sensor/valve nodes.');
    }
    final mac = asset.attributes['mac'] ?? asset.code ?? 'unknown';
    await _backend!.deleteDocument(asset.id);
    await _recordLog(
      action: 'node_deregistered',
      targetType: DocType.asset,
      targetId: asset.id,
      summary: 'Deregistered ESP32 node "${asset.name}" (MAC $mac)',
    );
    await refreshAll();
  }

  // =========================================================================
  // Spatial Hierarchy (Plots -> Zones -> Beds / Trees / Structures)
  // =========================================================================

  Future<LocationNode> createLocation({
    required LocationKind kind,
    required String name,
    String? code,
    LocationNode? parent,
    double? areaSqMeters,
    String? soilType,
    String? speciesOrCrop,
    String? templateId,
    String? templateName,
    Map<String, dynamic> attributes = const {},
    GisGeometryType? geometryType,
    GeoPoint? geoPoint,
    List<GeoPoint> boundary = const [],
    String? notes,
  }) async {
    final farmId = _farm!.id;
    String? zoneId;
    String? subZoneId;
    if (parent != null) {
      if (parent.kind == LocationKind.zone) {
        zoneId = parent.id;
      } else if (parent.kind == LocationKind.subZone) {
        zoneId = parent.zoneId;
        subZoneId = parent.id;
      } else {
        zoneId = parent.zoneId;
        subZoneId = parent.subZoneId;
      }
    }

    final node = LocationNode(
      id: 'loc_${kind.name}_${_uuid.v4().substring(0, 8)}',
      farmId: farmId,
      kind: kind,
      name: name.trim(),
      code: code?.trim().isEmpty == true ? null : code?.trim(),
      parentId: parent?.id,
      zoneId: zoneId,
      subZoneId: subZoneId,
      areaSqMeters: areaSqMeters,
      soilType: soilType?.trim().isEmpty == true ? null : soilType?.trim(),
      speciesOrCrop:
          speciesOrCrop?.trim().isEmpty == true ? null : speciesOrCrop?.trim(),
      templateId: templateId,
      templateName: templateName,
      attributes: attributes,
      geometryType: geometryType ?? kind.defaultGeometryType,
      geoPoint: geoPoint,
      boundary: boundary,
      notes: notes?.trim().isEmpty == true ? null : notes?.trim(),
      audit: _newAudit(),
    );

    await _backend!.saveLocation(node);
    await _recordLog(
      action: 'location_created',
      targetType: DocType.locationNode,
      targetId: node.id,
      summary:
          'Added ${kind.displayName} "${node.name}"${parent != null ? ' inside ${parent.name}' : ''}',
      geoPoint: node.effectiveCenter,
    );
    await refreshAll();
    return node;
  }

  // =========================================================================
  // Assets (Equipment, Inputs, Livestock, Trees/Crops, Sensors, Robots)
  // =========================================================================

  Future<FarmAsset> createAsset({
    required String name,
    required AssetCategory category,
    AssetMobility? mobility,
    AssetStatus status = AssetStatus.active,
    String? code,
    AssetPlacement placement = const AssetPlacement(),
    double? quantity,
    String? unit,
    String? assignedActorId,
    String? notes,
  }) async {
    final farmId = _farm!.id;
    final resolvedMobility =
        mobility ?? AssetMobility.defaultForCategory(category);
    final asset = FarmAsset(
      id: 'asset_${_uuid.v4().substring(0, 8)}',
      farmId: farmId,
      name: name.trim(),
      code: code?.trim().isEmpty == true ? null : code?.trim(),
      category: category,
      mobility: resolvedMobility,
      status: status,
      placement: placement,
      quantity: quantity,
      unit: unit?.trim().isEmpty == true ? null : unit?.trim(),
      assignedActorId: assignedActorId,
      notes: notes?.trim().isEmpty == true ? null : notes?.trim(),
      audit: _newAudit(),
    );

    await _backend!.saveAsset(asset);
    await _recordLog(
      action: 'asset_created',
      targetType: DocType.asset,
      targetId: asset.id,
      summary:
          'Registered ${resolvedMobility.displayName} ${category.displayName} "${asset.name}" at ${describePlacement(placement)}',
      geoPoint: placement.geoPoint,
    );
    await refreshAll();
    return asset;
  }

  Future<void> updateAssetStatus(FarmAsset asset, AssetStatus newStatus) async {
    final actor = _activeActor;
    final updated = asset.copyWith(
      status: newStatus,
      audit: asset.audit.touch(
        actorId: actor?.id ?? 'actor_admin',
        actorType: actor?.actorType ?? ActorType.human,
        deviceId: _deviceId,
      ),
    );
    await _backend!.saveAsset(updated);
    await _recordLog(
      action: 'asset_status_changed',
      targetType: DocType.asset,
      targetId: asset.id,
      summary: 'Changed "${asset.name}" status to ${newStatus.displayName}',
      geoPoint: asset.placement.geoPoint,
    );
    await refreshAll();
  }

  /// Attaches or repositions an existing [FarmAsset] directly onto a GPS point
  /// on the workstation GIS map.
  Future<void> attachAssetToMap(
    FarmAsset asset,
    GeoPoint geoPoint, {
    String? fieldLabel,
  }) async {
    final actor = _activeActor;
    final updated = asset.copyWith(
      placement: asset.placement.copyWith(
        geoPoint: geoPoint,
        fieldLabel: fieldLabel ?? asset.placement.fieldLabel,
      ),
      audit: asset.audit.touch(
        actorId: actor?.id ?? 'actor_admin',
        actorType: actor?.actorType ?? ActorType.human,
        deviceId: _deviceId,
      ),
    );
    await _backend!.saveAsset(updated);
    await _recordLog(
      action: 'asset_attached_to_map',
      targetType: DocType.asset,
      targetId: asset.id,
      summary: 'Attached "${asset.name}" to map at $geoPoint',
      geoPoint: geoPoint,
    );
    await refreshAll();
  }

  /// Deletes a [FarmAsset] from Couchbase Lite and logs the action.
  Future<void> deleteAsset(FarmAsset asset) async {
    await _backend!.deleteDocument(asset.id);
    await _recordLog(
      action: 'asset_deleted',
      targetType: DocType.asset,
      targetId: asset.id,
      summary: 'Deleted ${asset.mobility.displayName} asset "${asset.name}"',
      geoPoint: asset.placement.geoPoint,
    );
    await refreshAll();
  }

  /// Records a live position update from GPS, field camera vision, or local beacon.
  Future<void> updateTelemetry(TelemetryPing ping) async {
    await _backend!.saveTelemetry(ping);
    await refreshAll();
  }

  /// Workstation demo helper: nudges tracked moving entities slightly so the
  /// Admin can verify live GPS & Camera tracking markers on the offline map.
  Future<void> simulateLiveMovementStep() async {
    final backend = _backend;
    if (backend == null || _telemetryPings.isEmpty) return;
    final now = DateTime.now().toUtc();
    for (var i = 0; i < _telemetryPings.length; i++) {
      final p = _telemetryPings[i];
      final dLat = (i.isEven ? 1 : -1) * 0.00005;
      final dLng = (i % 3 == 0 ? 1 : -1) * 0.00006;
      final moved = TelemetryPing(
        id: p.id,
        farmId: p.farmId,
        targetType: p.targetType,
        targetId: p.targetId,
        label: p.label,
        actorType: p.actorType,
        geoPoint: GeoPoint(
          latitude: p.geoPoint.latitude + dLat,
          longitude: p.geoPoint.longitude + dLng,
        ),
        source: p.source,
        sourceDeviceId: p.sourceDeviceId,
        headingDegrees: ((p.headingDegrees ?? 0) + 18) % 360,
        speedMps: p.speedMps,
        accuracyMeters: p.accuracyMeters,
        batteryPercent: p.batteryPercent,
        timestamp: now,
      );
      await backend.saveTelemetry(moved);
    }
    await refreshAll();
  }

  // =========================================================================
  // Tasks
  // =========================================================================

  Future<FarmTask> createTask({
    required String title,
    String? description,
    TaskPriority priority = TaskPriority.medium,
    String? assetId,
    String? locationNodeId,
    Actor? assignedActor,
    DateTime? dueDate,
  }) async {
    final farmId = _farm!.id;
    final task = FarmTask(
      id: 'task_${_uuid.v4().substring(0, 8)}',
      farmId: farmId,
      title: title.trim(),
      description:
          description?.trim().isEmpty == true ? null : description?.trim(),
      priority: priority,
      assetId: assetId,
      locationNodeId: locationNodeId,
      assignedActorId: assignedActor?.id,
      assignedActorType: assignedActor?.actorType,
      dueDate: dueDate?.toUtc(),
      audit: _newAudit(),
    );
    await _backend!.saveTask(task);
    await _recordLog(
      action: 'task_created',
      targetType: DocType.task,
      targetId: task.id,
      summary:
          'Created task "${task.title}"${assignedActor != null ? ' → ${assignedActor.name} (${assignedActor.actorType.displayName})' : ''}',
    );
    await refreshAll();
    return task;
  }

  /// Admin-only: assigns or unassigns a [FarmAsset] to a Human, Bot, or Robot.
  Future<void> assignAssetToActor(FarmAsset asset, Actor? actor) async {
    if (!isAdmin) {
      throw StateError('Only an Admin can assign assets to actors.');
    }
    final updated = FarmAsset(
      id: asset.id,
      farmId: asset.farmId,
      name: asset.name,
      code: asset.code,
      category: asset.category,
      mobility: asset.mobility,
      status: asset.status,
      placement: asset.placement,
      quantity: asset.quantity,
      unit: asset.unit,
      assignedActorId: actor?.id,
      notes: asset.notes,
      tags: asset.tags,
      attributes: asset.attributes,
      audit: asset.audit.touch(
        actorId: _activeActor!.id,
        actorType: _activeActor!.actorType,
        deviceId: _deviceId,
      ),
    );
    await _backend!.saveAsset(updated);
    await _recordLog(
      action: 'asset_assigned',
      targetType: DocType.asset,
      targetId: asset.id,
      summary: actor != null
          ? 'Assigned "${asset.name}" to ${actor.name} (${actor.actorType.displayName})'
          : 'Unassigned "${asset.name}"',
      geoPoint: asset.placement.geoPoint,
    );
    await refreshAll();
  }

  /// Appends an immutable, conflict-free [TaskEvent] for [task] by the active actor.
  Future<TaskEvent> recordTaskEvent(
    FarmTask task,
    TaskEventType eventType, {
    String? notes,
    GeoPoint? geoPoint,
  }) async {
    final actor = _activeActor;
    final event = TaskEvent(
      id: 'tevt_${_uuid.v4()}',
      farmId: _farm!.id,
      taskId: task.id,
      actorId: actor?.id ?? 'actor_human_admin',
      actorName: actor?.name ?? 'Farm Admin',
      actorType: actor?.actorType ?? ActorType.human,
      eventType: eventType,
      notes: notes?.trim().isEmpty == true ? null : notes?.trim(),
      geoPoint: geoPoint,
      timestamp: DateTime.now().toUtc(),
    );
    await _backend!.appendTaskEvent(event);
    await _recordLog(
      action: 'task_${eventType.name}',
      targetType: DocType.task,
      targetId: task.id,
      summary: '${event.actorName} marked "${task.title}" as ${eventType.displayName}',
      geoPoint: geoPoint,
    );
    await refreshAll();
    return event;
  }

  /// Any actor (Human, Robot, Bot) can log an append-only [FieldObservation]
  /// offline for local AI Bots to interpret and escalate to Admin.
  Future<FieldObservation> logObservation({
    required ObservationCategory category,
    required String notes,
    GeoPoint? geoPoint,
    String? locationNodeId,
    String? structureId,
    String? assetId,
  }) async {
    final actor = _activeActor;
    final obs = FieldObservation(
      id: 'obs_${_uuid.v4()}',
      farmId: _farm!.id,
      actorId: actor?.id ?? 'actor_human_admin',
      actorName: actor?.name ?? 'Farm Admin',
      actorType: actor?.actorType ?? ActorType.human,
      category: category,
      notes: notes.trim(),
      geoPoint: geoPoint,
      locationNodeId: locationNodeId,
      structureId: structureId,
      assetId: assetId,
      timestamp: DateTime.now().toUtc(),
    );
    await _backend!.appendObservation(obs);
    await _recordLog(
      action: 'observation_logged',
      targetType: DocType.observation,
      targetId: obs.id,
      summary:
          '${obs.actorName} logged ${category.displayName} observation: "${obs.notes}"',
      geoPoint: geoPoint,
    );
    await refreshAll();
    return obs;
  }

  /// Records an AI Bot-generated alert/event for the Admin referencing an observation.
  Future<BotEvent> createBotEvent({
    required String title,
    required String summary,
    AlertSeverity severity = AlertSeverity.warning,
    String? recommendedAction,
    String? observationId,
    GeoPoint? geoPoint,
    String? locationNodeId,
    String? assetId,
    Actor? botActor,
  }) async {
    final bot = botActor ??
        _actors.cast<Actor?>().firstWhere(
              (a) => a?.isBot == true,
              orElse: () => null,
            );
    final event = BotEvent(
      id: 'bevt_${_uuid.v4()}',
      farmId: _farm!.id,
      botActorId: bot?.id ?? 'actor_bot_ai',
      botName: bot?.name ?? 'Farm AI Bot',
      observationId: observationId,
      severity: severity,
      title: title.trim(),
      summary: summary.trim(),
      recommendedAction: recommendedAction?.trim().isEmpty == true
          ? null
          : recommendedAction?.trim(),
      geoPoint: geoPoint,
      locationNodeId: locationNodeId,
      assetId: assetId,
      timestamp: DateTime.now().toUtc(),
    );
    await _backend!.appendBotEvent(event);
    await refreshAll();
    return event;
  }

  Future<void> advanceTaskStatus(FarmTask task) async {
    final current = effectiveTaskStatus(task);
    final nextEvent = switch (current) {
      TaskStatus.todo => TaskEventType.started,
      TaskStatus.inProgress => TaskEventType.completed,
      TaskStatus.blocked => TaskEventType.started,
      TaskStatus.done => TaskEventType.started,
    };
    await recordTaskEvent(task, nextEvent);
  }

  // =========================================================================
  // GIS GeoJSON Export (QGIS / OpenStreetMap / ROS2 compatible)
  // =========================================================================

  String exportFarmGeoJson() {
    final features = <Map<String, dynamic>>[];

    if (_farm != null && _farm!.boundary.length >= 3) {
      final ring = [
        ..._farm!.boundary.map((p) => [p.longitude, p.latitude]),
        [_farm!.boundary.first.longitude, _farm!.boundary.first.latitude],
      ];
      features.add({
        'type': 'Feature',
        'id': _farm!.id,
        'properties': {'name': _farm!.name, 'kind': 'farm'},
        'geometry': {
          'type': 'Polygon',
          'coordinates': [ring],
        },
      });
    }

    for (final loc in _locations) {
      final f = loc.toGeoJsonFeature();
      if (f != null) features.add(f);
    }

    for (final s in _structures) {
      final f = s.toGeoJsonFeature(structureCatalog);
      if (f != null) features.add(f);
    }

    for (final asset in _assets) {
      final pt = asset.placement.geoPoint ??
          locationById(asset.placement.locationNodeId)?.effectiveCenter;
      if (pt != null) {
        features.add({
          'type': 'Feature',
          'id': asset.id,
          'properties': {
            'name': asset.name,
            'kind': 'asset',
            'category': asset.category.name,
            'status': asset.status.name,
          },
          'geometry': {
            'type': 'Point',
            'coordinates': [pt.longitude, pt.latitude],
          },
        });
      }
    }

    return const JsonEncoder.withIndent('  ').convert({
      'type': 'FeatureCollection',
      'features': features,
    });
  }

  // =========================================================================
  // Local LAN Sync Gateway Controls
  // =========================================================================

  Future<void> saveSyncSettings({
    required String gatewayUrl,
    required String username,
    required String password,
    required bool continuous,
  }) async {
    _gatewayUrl = gatewayUrl.trim();
    _syncUsername = username.trim();
    _syncPassword = password;
    _continuousSync = continuous;

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefGatewayUrl, _gatewayUrl);
    await prefs.setString(_prefSyncUser, _syncUsername);
    await prefs.setString(_prefSyncPass, _syncPassword);
    await prefs.setBool(_prefContinuous, _continuousSync);
    notifyListeners();
  }

  Future<void> saveTileServerUrl(String url) async {
    _tileServerUrl = url.trim();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefTileServerUrl, _tileServerUrl);
    notifyListeners();
  }

  Future<void> startLanSync({bool? continuousOverride}) async {
    final backend = _backend;
    final farmId = _farm?.id;
    if (backend == null || farmId == null) return;

    await backend.startSync(
      FarmSyncConfig(
        gatewayUrl: _gatewayUrl,
        username: _syncUsername,
        password: _syncPassword,
        farmId: farmId,
        actorId: _activeActor?.id,
        isAdmin: isAdmin,
        isBot: _activeActor?.isBot ?? false,
        continuous: continuousOverride ?? _continuousSync,
      ),
    );
  }

  Future<void> stopLanSync() async {
    await _backend?.stopSync();
  }

  // =========================================================================
  // Initial Organic Farm Seed (Runs once on a brand-new local DB)
  // =========================================================================

  Future<void> _seedInitialOrganicFarm() async {
    final backend = _backend!;
    const farmId = 'farm_organic_main';
    final audit = AuditMetadata.create(
      actorId: 'actor_human_admin',
      actorType: ActorType.human,
      deviceId: _deviceId,
    );

    // Sample farm centered around a realistic organic farm layout (~5 acres)
    const centerLat = 12.97160;
    const centerLng = 77.59460;

    final farm = Farm(
      id: farmId,
      name: 'MyFarm Organic Estate',
      description: 'Offline-first organic farm with distributed LAN sync',
      totalAreaAcres: 5.2,
      center: const GeoPoint(latitude: centerLat, longitude: centerLng),
      boundary: const [
        GeoPoint(latitude: 12.97260, longitude: 77.59340),
        GeoPoint(latitude: 12.97260, longitude: 77.59580),
        GeoPoint(latitude: 12.97060, longitude: 77.59580),
        GeoPoint(latitude: 12.97060, longitude: 77.59340),
      ],
      organicCertified: true,
      audit: audit,
    );
    await backend.saveFarm(farm);
    _farm = farm;

    // Seed Actors: Admin (Human), Field Worker (Human), Irrigation Bot, Weeding Robot
    final actors = [
      Actor(
        id: 'actor_human_admin',
        farmId: farmId,
        name: 'Farm Admin',
        actorType: ActorType.human,
        role: ActorRole.admin,
        capabilities: const ['admin', 'gis_mapping', 'actor_management'],
        audit: audit,
      ),
      Actor(
        id: 'actor_human_worker1',
        farmId: farmId,
        name: 'Asha (Field Lead)',
        actorType: ActorType.human,
        role: ActorRole.worker,
        capabilities: const ['harvesting', 'composting', 'inspection'],
        audit: audit,
      ),
      Actor(
        id: 'actor_bot_irrigation',
        farmId: farmId,
        name: 'DripScheduler Bot',
        actorType: ActorType.bot,
        role: ActorRole.bot,
        capabilities: const ['moisture_rules', 'valve_scheduling'],
        audit: audit,
      ),
      Actor(
        id: 'actor_robot_rover1',
        farmId: farmId,
        name: 'AgriRover-01',
        actorType: ActorType.robot,
        role: ActorRole.robot,
        capabilities: const ['weeding', 'soil_scouting', 'gps_navigation'],
        hardwareId: 'ROVER-SN-001',
        audit: audit,
      ),
    ];
    for (final a in actors) {
      await backend.saveActor(a);
    }

    // Seed Spatial Hierarchy: Zones -> Sub-Zones -> Beds & Trees (with GIS polygons)
    final zoneNorth = LocationNode(
      id: 'loc_zone_north',
      farmId: farmId,
      kind: LocationKind.zone,
      name: 'North Orchard Zone',
      code: 'Z-01',
      areaSqMeters: 8500,
      soilType: 'Red Loam (Organic Mulched)',
      boundary: const [
        GeoPoint(latitude: 12.97250, longitude: 77.59350),
        GeoPoint(latitude: 12.97250, longitude: 77.59570),
        GeoPoint(latitude: 12.97165, longitude: 77.59570),
        GeoPoint(latitude: 12.97165, longitude: 77.59350),
      ],
      audit: audit,
    );

    final zoneSouth = LocationNode(
      id: 'loc_zone_south',
      farmId: farmId,
      kind: LocationKind.zone,
      name: 'South Vegetable Zone',
      code: 'Z-02',
      areaSqMeters: 7800,
      soilType: 'Compost-Enriched Silt',
      boundary: const [
        GeoPoint(latitude: 12.97155, longitude: 77.59350),
        GeoPoint(latitude: 12.97155, longitude: 77.59570),
        GeoPoint(latitude: 12.97070, longitude: 77.59570),
        GeoPoint(latitude: 12.97070, longitude: 77.59350),
      ],
      audit: audit,
    );

    final subZoneMango = LocationNode(
      id: 'loc_subzone_mango',
      farmId: farmId,
      kind: LocationKind.subZone,
      name: 'Mango & Neem Sub-Zone A',
      code: 'Z01-SA',
      parentId: zoneNorth.id,
      zoneId: zoneNorth.id,
      areaSqMeters: 4200,
      boundary: const [
        GeoPoint(latitude: 12.97242, longitude: 77.59360),
        GeoPoint(latitude: 12.97242, longitude: 77.59460),
        GeoPoint(latitude: 12.97172, longitude: 77.59460),
        GeoPoint(latitude: 12.97172, longitude: 77.59360),
      ],
      audit: audit,
    );

    final subZoneGreens = LocationNode(
      id: 'loc_subzone_greens',
      farmId: farmId,
      kind: LocationKind.subZone,
      name: 'Raised Beds Sub-Zone B',
      code: 'Z02-SB',
      parentId: zoneSouth.id,
      zoneId: zoneSouth.id,
      areaSqMeters: 3600,
      boundary: const [
        GeoPoint(latitude: 12.97148, longitude: 77.59360),
        GeoPoint(latitude: 12.97148, longitude: 77.59465),
        GeoPoint(latitude: 12.97080, longitude: 77.59465),
        GeoPoint(latitude: 12.97080, longitude: 77.59360),
      ],
      audit: audit,
    );

    final treeMango1 = LocationNode(
      id: 'loc_tree_mango_01',
      farmId: farmId,
      kind: LocationKind.tree,
      name: 'Alphonso Mango #1',
      code: 'TR-001',
      parentId: subZoneMango.id,
      zoneId: zoneNorth.id,
      subZoneId: subZoneMango.id,
      speciesOrCrop: 'Mangifera indica (Alphonso)',
      geoPoint: const GeoPoint(latitude: 12.97215, longitude: 77.59405),
      audit: audit,
    );

    final bedTomato1 = LocationNode(
      id: 'loc_bed_tomato_01',
      farmId: farmId,
      kind: LocationKind.bed,
      name: 'Heirloom Tomato Bed 1',
      code: 'BD-101',
      parentId: subZoneGreens.id,
      zoneId: zoneSouth.id,
      subZoneId: subZoneGreens.id,
      speciesOrCrop: 'Heirloom Tomato + Marigold',
      areaSqMeters: 48,
      geoPoint: const GeoPoint(latitude: 12.97118, longitude: 77.59412),
      audit: audit,
    );

    for (final loc in [
      zoneNorth,
      zoneSouth,
      subZoneMango,
      subZoneGreens,
      treeMango1,
      bedTomato1,
    ]) {
      await backend.saveLocation(loc);
    }

    // Seed Polymorphic Assets (Immovable infrastructure + Movable machinery/livestock/robots)
    final sampleAssets = [
      FarmAsset(
        id: 'asset_pumphouse_01',
        farmId: farmId,
        name: 'Solar Borewell & Pump House',
        code: 'INF-001',
        category: AssetCategory.infrastructure,
        mobility: AssetMobility.immovable,
        status: AssetStatus.active,
        placement: AssetPlacement(
          zoneId: zoneNorth.id,
          geoPoint: const GeoPoint(latitude: 12.97225, longitude: 77.59515),
          fieldLabel: 'North-East Wellhead',
        ),
        audit: audit,
      ),
      FarmAsset(
        id: 'asset_compost_pit_01',
        farmId: farmId,
        name: 'Vermicompost Pit & Shade Shed',
        code: 'INF-002',
        category: AssetCategory.infrastructure,
        mobility: AssetMobility.immovable,
        status: AssetStatus.active,
        quantity: 450,
        unit: 'kg',
        placement: AssetPlacement(
          zoneId: zoneNorth.id,
          geoPoint: const GeoPoint(latitude: 12.97190, longitude: 77.59530),
          fieldLabel: 'Compost Pit East',
        ),
        audit: audit,
      ),
      FarmAsset(
        id: 'asset_tractor_01',
        farmId: farmId,
        name: 'Electric Mini-Tiller',
        code: 'EQ-001',
        category: AssetCategory.machinery,
        mobility: AssetMobility.movable,
        status: AssetStatus.active,
        placement: AssetPlacement(
          zoneId: zoneSouth.id,
          subZoneId: subZoneGreens.id,
          locationNodeId: subZoneGreens.id,
          geoPoint: const GeoPoint(latitude: 12.97135, longitude: 77.59445),
          fieldLabel: 'South Shed Bay',
        ),
        audit: audit,
      ),
      FarmAsset(
        id: 'asset_livestock_01',
        farmId: farmId,
        name: 'Desi Gir Cows',
        code: 'LS-001',
        category: AssetCategory.livestock,
        mobility: AssetMobility.movable,
        status: AssetStatus.active,
        quantity: 6,
        unit: 'head',
        placement: AssetPlacement(
          zoneId: zoneSouth.id,
          geoPoint: const GeoPoint(latitude: 12.97100, longitude: 77.59525),
          fieldLabel: 'Pasture Enclosure East',
        ),
        audit: audit,
      ),
      FarmAsset(
        id: 'asset_robot_01',
        farmId: farmId,
        name: 'AgriRover-01 Weeding Unit',
        code: 'RB-001',
        category: AssetCategory.robot,
        mobility: AssetMobility.movable,
        status: AssetStatus.inUse,
        assignedActorId: 'actor_robot_rover1',
        placement: AssetPlacement(
          zoneId: zoneSouth.id,
          subZoneId: subZoneGreens.id,
          locationNodeId: bedTomato1.id,
          geoPoint: const GeoPoint(latitude: 12.97112, longitude: 77.59425),
          fieldLabel: 'Bed 1 Row 2',
        ),
        audit: audit,
      ),
    ];
    for (final asset in sampleAssets) {
      await backend.saveAsset(asset);
    }

    // Seed Tasks (assigned to human, bot, and robot)
    final sampleTasks = [
      FarmTask(
        id: 'task_01',
        farmId: farmId,
        title: 'Apply 25 kg vermicompost to Heirloom Tomato Bed 1',
        priority: TaskPriority.high,
        locationNodeId: bedTomato1.id,
        assetId: 'asset_compost_pit_01',
        assignedActorId: 'actor_human_worker1',
        assignedActorType: ActorType.human,
        audit: audit,
      ),
      FarmTask(
        id: 'task_02',
        farmId: farmId,
        title: 'Run morning drip irrigation check on Sub-Zone A',
        priority: TaskPriority.medium,
        locationNodeId: subZoneMango.id,
        assignedActorId: 'actor_bot_irrigation',
        assignedActorType: ActorType.bot,
        audit: audit,
      ),
      FarmTask(
        id: 'task_03',
        farmId: farmId,
        title: 'Autonomous inter-row weeding pass on South Vegetable Zone',
        priority: TaskPriority.high,
        locationNodeId: subZoneGreens.id,
        assetId: 'asset_robot_01',
        assignedActorId: 'actor_robot_rover1',
        assignedActorType: ActorType.robot,
        audit: audit,
      ),
    ];
    for (final t in sampleTasks) {
      await backend.saveTask(t);
    }

    // Seed Live Moving Telemetry (GPS human, RTK-GPS robot, Camera-tracked livestock)
    final now = DateTime.now().toUtc();
    final sampleTelemetry = [
      TelemetryPing(
        id: TelemetryPing.docIdFor('actor_robot_rover1'),
        farmId: farmId,
        targetType: DocType.actor,
        targetId: 'actor_robot_rover1',
        label: 'AgriRover-01',
        actorType: ActorType.robot,
        geoPoint: const GeoPoint(latitude: 12.97114, longitude: 77.59428),
        source: TrackingSource.gps,
        sourceDeviceId: 'ROVER-RTK-01',
        headingDegrees: 72,
        speedMps: 0.65,
        accuracyMeters: 0.05,
        batteryPercent: 84,
        timestamp: now,
      ),
      TelemetryPing(
        id: TelemetryPing.docIdFor('actor_human_worker1'),
        farmId: farmId,
        targetType: DocType.actor,
        targetId: 'actor_human_worker1',
        label: 'Asha (Field Lead)',
        actorType: ActorType.human,
        geoPoint: const GeoPoint(latitude: 12.97195, longitude: 77.59418),
        source: TrackingSource.gps,
        sourceDeviceId: 'ANDROID-FIELD-02',
        speedMps: 1.1,
        accuracyMeters: 2.5,
        batteryPercent: 71,
        timestamp: now,
      ),
      TelemetryPing(
        id: TelemetryPing.docIdFor('asset_livestock_01'),
        farmId: farmId,
        targetType: DocType.asset,
        targetId: 'asset_livestock_01',
        label: 'Desi Gir Cows (Herd)',
        geoPoint: const GeoPoint(latitude: 12.97104, longitude: 77.59518),
        source: TrackingSource.camera,
        sourceDeviceId: 'CAM-PASTURE-01',
        accuracyMeters: 1.2,
        timestamp: now,
      ),
    ];
    for (final ping in sampleTelemetry) {
      await backend.saveTelemetry(ping);
    }

    await backend.appendLog(
      ActivityLog(
        id: 'log_seed_01',
        farmId: farmId,
        actorId: 'actor_human_admin',
        actorName: 'Farm Admin',
        actorType: ActorType.human,
        action: 'farm_initialized',
        targetType: DocType.farm,
        targetId: farmId,
        summary: 'Initialized offline-first MyFarm database with GIS layout',
        timestamp: DateTime.now().toUtc(),
        geoPoint: farm.center,
        deviceId: _deviceId,
      ),
    );
  }

  @override
  void dispose() {
    _dataSub?.cancel();
    _syncSub?.cancel();
    _backend?.close();
    super.dispose();
  }
}
