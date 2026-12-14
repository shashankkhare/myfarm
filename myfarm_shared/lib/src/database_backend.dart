import 'dart:async';

import 'package:cbl/cbl.dart';

import 'logger.dart';
import 'models/activity_log.dart';
import 'models/actor.dart';
import 'models/bot_definition.dart';
import 'models/common.dart';
import 'models/farm.dart';
import 'models/farm_asset.dart';
import 'models/farm_task.dart';
import 'models/location_node.dart';
import 'models/observation.dart';
import 'models/structure.dart';
import 'models/telemetry_ping.dart';

/// Configuration for syncing with the central on-farm Couchbase Sync Gateway
/// over the farm's local network (no internet required).
class FarmSyncConfig {
  final String gatewayUrl;
  final String username;
  final String password;
  final String farmId;
  final String? actorId;
  final bool isAdmin;
  final bool isBot;
  final bool continuous;

  const FarmSyncConfig({
    required this.gatewayUrl,
    required this.username,
    required this.password,
    required this.farmId,
    this.actorId,
    this.isAdmin = false,
    this.isBot = false,
    this.continuous = true,
  });

  /// Role-scoped Couchbase Sync Gateway channels:
  /// - Everyone pulls `farm:<farmId>:layout` (map, zones, structures, assets)
  /// - Admins pull `farm:<farmId>:admin` (all tasks, events, observations, AI bot alerts)
  /// - AI Bots pull `farm:<farmId>:observations` (field observations to interpret)
  /// - Each actor pulls `actor:<actorId>:tasks` (only their assigned tasks/events)
  List<String> get channels => [
        'farm:$farmId:layout',
        if (isAdmin) 'farm:$farmId:admin',
        if (isAdmin || isBot) 'farm:$farmId:observations',
        if (actorId != null && actorId!.isNotEmpty) 'actor:$actorId:tasks',
      ];
}

/// Live snapshot of the Couchbase Lite replicator state.
class SyncStatusSnapshot {
  final ReplicatorActivityLevel activity;
  final int completed;
  final String? errorMessage;
  final DateTime? lastSyncedAt;
  final bool isContinuous;

  const SyncStatusSnapshot({
    this.activity = ReplicatorActivityLevel.stopped,
    this.completed = 0,
    this.errorMessage,
    this.lastSyncedAt,
    this.isContinuous = false,
  });

  bool get isActive =>
      activity == ReplicatorActivityLevel.busy ||
      activity == ReplicatorActivityLevel.connecting ||
      activity == ReplicatorActivityLevel.idle;

  String get label => switch (activity) {
        ReplicatorActivityLevel.stopped => 'Offline (Local Only)',
        ReplicatorActivityLevel.offline => 'Waiting for Farm LAN',
        ReplicatorActivityLevel.connecting => 'Connecting to Farm DB...',
        ReplicatorActivityLevel.idle => 'Synced with Farm DB',
        ReplicatorActivityLevel.busy => 'Syncing ($completed docs)...',
      };
}

/// Unified Couchbase Lite backend shared by Flutter clients and future Dart
/// bots/robots. All reads and writes hit the local embedded database first
/// (100% offline capable) and replicate with the on-farm Sync Gateway when
/// connected to the farm network.
class FarmDatabaseBackend {
  final AsyncDatabase db;
  Replicator? _replicator;
  ListenerToken? _replicatorToken;
  ListenerToken? _collectionChangeToken;

  final StreamController<SyncStatusSnapshot> _syncStatusController =
      StreamController<SyncStatusSnapshot>.broadcast();
  final StreamController<void> _dataChangedController =
      StreamController<void>.broadcast();

  SyncStatusSnapshot _latestSyncStatus = const SyncStatusSnapshot();
  DateTime? _lastSyncedAt;

  FarmDatabaseBackend._(this.db);

  SyncStatusSnapshot get latestSyncStatus => _latestSyncStatus;
  Stream<SyncStatusSnapshot> get syncStatusStream =>
      _syncStatusController.stream;
  Stream<void> get onDataChanged => _dataChangedController.stream;

  /// Opens the local Couchbase Lite database and ensures secondary indexes.
  static Future<FarmDatabaseBackend> open({
    String name = 'myfarm_db',
    String? directory,
  }) async {
    final config =
        directory != null ? DatabaseConfiguration(directory: directory) : null;
    farmLog.i('Opening Couchbase Lite DB "$name" at ${directory ?? 'default dir'}');
    final db = await AsyncDatabase.open(name, config);
    final backend = FarmDatabaseBackend._(db);
    await backend._ensureIndexes();
    await backend._watchCollectionChanges();
    farmLog.i('Couchbase Lite DB "$name" ready with indexes');
    return backend;
  }

  Future<void> _ensureIndexes() async {
    final col = await db.defaultCollection;
    await col.createIndex(
      'idx_type_farm',
      ValueIndex([
        ValueIndexItem.property('type'),
        ValueIndexItem.property('farmId'),
      ]),
    );
    await col.createIndex(
      'idx_location_parent',
      ValueIndex([
        ValueIndexItem.property('type'),
        ValueIndexItem.property('farmId'),
        ValueIndexItem.property('parentId'),
      ]),
    );
    await col.createIndex(
      'idx_asset_category',
      ValueIndex([
        ValueIndexItem.property('type'),
        ValueIndexItem.property('farmId'),
        ValueIndexItem.property('category'),
      ]),
    );
    await col.createIndex(
      'idx_asset_location',
      ValueIndex([
        ValueIndexItem.property('type'),
        ValueIndexItem.property('farmId'),
        ValueIndexItem.property('locationNodeId'),
      ]),
    );
    await col.createIndex(
      'idx_log_timestamp',
      ValueIndex([
        ValueIndexItem.property('type'),
        ValueIndexItem.property('farmId'),
        ValueIndexItem.property('timestamp'),
      ]),
    );
  }

  Future<void> _watchCollectionChanges() async {
    final col = await db.defaultCollection;
    _collectionChangeToken = await col.addChangeListener((_) {
      if (!_dataChangedController.isClosed) {
        _dataChangedController.add(null);
      }
    });
  }

  Future<void> _saveMap(String id, Map<String, dynamic> data) async {
    final col = await db.defaultCollection;
    final existing = await col.document(id);
    final MutableDocument doc;
    if (existing != null) {
      doc = existing.toMutable();
      doc.setData(data);
    } else {
      doc = MutableDocument(data, id: id);
    }
    await col.saveDocument(doc);
  }

  Future<void> deleteDocument(String id) async {
    final col = await db.defaultCollection;
    final existing = await col.document(id);
    if (existing != null) {
      await col.deleteDocument(existing);
    }
  }

  Future<List<Map<String, dynamic>>> _queryByType(
    String type, {
    String? farmId,
    String? orderByField,
    bool descending = false,
  }) async {
    final whereClauses = <String>['type = "$type"'];
    if (farmId != null) {
      whereClauses.add('farmId = "$farmId"');
    }
    final orderClause = orderByField != null
        ? ' ORDER BY $orderByField ${descending ? 'DESC' : 'ASC'}'
        : '';
    final n1ql =
        'SELECT * FROM _ WHERE ${whereClauses.join(' AND ')}$orderClause';
    final query = await db.createQuery(n1ql);
    final resultSet = await query.execute();
    final rows = await resultSet.allResults();
    final out = <Map<String, dynamic>>[];
    for (final row in rows) {
      final raw = row.toPlainMap();
      final docMap = raw['_'];
      if (docMap is Map) {
        out.add(Map<String, dynamic>.from(docMap));
      }
    }
    return out;
  }

  // =========================================================================
  // Farms
  // =========================================================================

  Future<void> saveFarm(Farm farm) => _saveMap(farm.id, farm.toMap());

  Future<List<Farm>> getFarms() async {
    final maps = await _queryByType(DocType.farm, orderByField: 'name');
    return maps.map(Farm.fromMap).toList();
  }

  // =========================================================================
  // Actors (Humans, Bots, Robots)
  // =========================================================================

  Future<void> saveActor(Actor actor) => _saveMap(actor.id, actor.toMap());

  Future<void> deleteActor(String id) => deleteDocument(id);

  Future<List<Actor>> getActors(String farmId) async {
    final maps = await _queryByType(
      DocType.actor,
      farmId: farmId,
      orderByField: 'name',
    );
    return maps.map(Actor.fromMap).toList();
  }

  // =========================================================================
  // Spatial Hierarchy (Plots -> Zones -> Beds / Trees / Structures)
  // =========================================================================

  Future<void> saveLocation(LocationNode node) =>
      _saveMap(node.id, node.toMap());

  Future<List<LocationNode>> getLocations(String farmId) async {
    final maps = await _queryByType(
      DocType.locationNode,
      farmId: farmId,
      orderByField: 'name',
    );
    return maps.map(LocationNode.fromMap).toList();
  }

  // =========================================================================
  // Structures & Global Structure Catalog JSON
  // =========================================================================

  Future<void> saveStructureCatalog(StructureCatalog catalog) =>
      _saveMap(catalog.id, catalog.toMap());

  Future<StructureCatalog> getStructureCatalog(String farmId) async {
    final col = await db.defaultCollection;
    final doc = await col.document(StructureCatalog.docIdFor(farmId));
    if (doc == null) {
      return StructureCatalog.defaults(farmId);
    }
    return StructureCatalog.fromMap(doc.toPlainMap());
  }

  Future<void> saveStructure(FarmStructure structure) =>
      _saveMap(structure.id, structure.toMap());

  Future<List<FarmStructure>> getStructures(String farmId) async {
    final maps = await _queryByType(
      DocType.structure,
      farmId: farmId,
      orderByField: 'name',
    );
    return maps.map(FarmStructure.fromMap).toList();
  }

  // =========================================================================
  // Farm Assets (Placed anywhere in the field)
  // =========================================================================

  Future<void> saveAsset(FarmAsset asset) => _saveMap(asset.id, asset.toMap());

  Future<List<FarmAsset>> getAssets(String farmId) async {
    final maps = await _queryByType(
      DocType.asset,
      farmId: farmId,
      orderByField: 'name',
    );
    return maps.map(FarmAsset.fromMap).toList();
  }

  // =========================================================================
  // Tasks
  // =========================================================================

  Future<void> saveTask(FarmTask task) => _saveMap(task.id, task.toMap());

  Future<List<FarmTask>> getTasks(String farmId) async {
    final maps = await _queryByType(
      DocType.task,
      farmId: farmId,
      orderByField: 'title',
    );
    return maps.map(FarmTask.fromMap).toList();
  }

  // =========================================================================
  // Task Events (Append-only conflict-free task progress by Humans/Bots/Robots)
  // =========================================================================

  Future<void> appendTaskEvent(TaskEvent event) =>
      _saveMap(event.id, event.toMap());

  Future<List<TaskEvent>> getTaskEvents(String farmId) async {
    final maps = await _queryByType(
      DocType.taskEvent,
      farmId: farmId,
      orderByField: 'timestamp',
      descending: true,
    );
    return maps.map(TaskEvent.fromMap).toList();
  }

  // =========================================================================
  // Field Observations & AI Bot Events (Append-only)
  // =========================================================================

  Future<void> appendObservation(FieldObservation obs) =>
      _saveMap(obs.id, obs.toMap());

  Future<List<FieldObservation>> getObservations(
    String farmId, {
    int limit = 100,
  }) async {
    final maps = await _queryByType(
      DocType.observation,
      farmId: farmId,
      orderByField: 'timestamp',
      descending: true,
    );
    return maps.take(limit).map(FieldObservation.fromMap).toList();
  }

  Future<void> appendBotEvent(BotEvent event) =>
      _saveMap(event.id, event.toMap());

  Future<List<BotEvent>> getBotEvents(
    String farmId, {
    int limit = 100,
  }) async {
    final maps = await _queryByType(
      DocType.botEvent,
      farmId: farmId,
      orderByField: 'timestamp',
      descending: true,
    );
    return maps.take(limit).map(BotEvent.fromMap).toList();
  }

  // =========================================================================
  // User-Created Natural-Language Bot Definitions (Ollama + MCP Runner)
  // =========================================================================

  Future<void> saveBotDefinition(BotDefinition def) =>
      _saveMap(def.id, def.toMap());

  Future<void> deleteBotDefinition(String id) => deleteDocument(id);

  Future<List<BotDefinition>> getBotDefinitions(String farmId) async {
    final maps = await _queryByType(
      DocType.botDefinition,
      farmId: farmId,
      orderByField: 'name',
    );
    return maps.map(BotDefinition.fromMap).toList();
  }

  // =========================================================================
  // Activity Logs (Append-only audit trail)
  // =========================================================================

  Future<void> appendLog(ActivityLog log) => _saveMap(log.id, log.toMap());

  Future<List<ActivityLog>> getActivityLogs(
    String farmId, {
    int limit = 100,
  }) async {
    final maps = await _queryByType(
      DocType.activityLog,
      farmId: farmId,
      orderByField: 'timestamp',
      descending: true,
    );
    return maps.take(limit).map(ActivityLog.fromMap).toList();
  }

  // =========================================================================
  // Live Telemetry (Moving Humans, Robots, Camera-Tracked Assets)
  // =========================================================================

  Future<void> saveTelemetry(TelemetryPing ping) =>
      _saveMap(ping.id, ping.toMap());

  Future<List<TelemetryPing>> getTelemetryPings(String farmId) async {
    final maps = await _queryByType(
      DocType.telemetry,
      farmId: farmId,
      orderByField: 'timestamp',
      descending: true,
    );
    return maps.map(TelemetryPing.fromMap).toList();
  }

  // =========================================================================
  // Local-Network Sync Gateway Replication (No Internet Required)
  // =========================================================================

  Future<void> startSync(FarmSyncConfig syncConfig) async {
    await stopSync();

    final col = await db.defaultCollection;
    final endpoint = UrlEndpoint(Uri.parse(syncConfig.gatewayUrl));

    final config = ReplicatorConfiguration(target: endpoint)
      ..addCollection(
        col,
        CollectionConfiguration(channels: syncConfig.channels),
      )
      ..authenticator = BasicAuthenticator(
        username: syncConfig.username,
        password: syncConfig.password,
      )
      ..replicatorType = ReplicatorType.pushAndPull
      ..continuous = syncConfig.continuous
      ..heartbeat = const Duration(seconds: 30);

    final repl = await Replicator.create(config);
    _replicator = repl;

    _replicatorToken = await repl.addChangeListener((change) {
      final status = change.status;
      if (status.error != null) {
        farmLog.e('LAN Sync error (${status.activity})', error: status.error);
      } else {
        farmLog.d(
          'LAN Sync status: ${status.activity} (completed=${status.progress.completed})',
        );
      }
      if (status.activity == ReplicatorActivityLevel.idle ||
          (status.activity == ReplicatorActivityLevel.stopped &&
              status.error == null)) {
        _lastSyncedAt = DateTime.now().toUtc();
      }
      _emitSyncStatus(
        SyncStatusSnapshot(
          activity: status.activity,
          completed: status.progress.completed,
          errorMessage: status.error?.toString(),
          lastSyncedAt: _lastSyncedAt,
          isContinuous: syncConfig.continuous,
        ),
      );
    });

    farmLog.i(
      'Starting LAN Sync → ${syncConfig.gatewayUrl} channels=${syncConfig.channels} continuous=${syncConfig.continuous}',
    );
    await repl.start();
  }

  Future<void> stopSync() async {
    final repl = _replicator;
    final token = _replicatorToken;
    _replicator = null;
    _replicatorToken = null;
    if (repl != null) {
      if (token != null) {
        await repl.removeChangeListener(token);
      }
      await repl.stop();
    }
    _emitSyncStatus(
      SyncStatusSnapshot(
        activity: ReplicatorActivityLevel.stopped,
        lastSyncedAt: _lastSyncedAt,
        isContinuous: false,
      ),
    );
  }

  void _emitSyncStatus(SyncStatusSnapshot snapshot) {
    _latestSyncStatus = snapshot;
    if (!_syncStatusController.isClosed) {
      _syncStatusController.add(snapshot);
    }
  }

  Future<void> close() async {
    await stopSync();
    final col = await db.defaultCollection;
    if (_collectionChangeToken != null) {
      await col.removeChangeListener(_collectionChangeToken!);
      _collectionChangeToken = null;
    }
    await _syncStatusController.close();
    await _dataChangedController.close();
    await db.close();
  }
}
