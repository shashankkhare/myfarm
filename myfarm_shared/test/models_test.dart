import 'package:flutter_test/flutter_test.dart';
import 'package:myfarm_shared/myfarm_shared.dart';

void main() {
  group('MyFarm domain models', () {
    final audit = AuditMetadata.create(
      actorId: 'actor_admin',
      actorType: ActorType.human,
      deviceId: 'test_device',
    );

    test('Actor supports human, bot, and robot types round-trip', () {
      for (final type in [ActorType.human, ActorType.bot, ActorType.robot]) {
        final actor = Actor(
          id: 'actor_${type.name}',
          farmId: 'farm_1',
          name: 'Test ${type.displayName}',
          actorType: type,
          role: type == ActorType.human
              ? ActorRole.admin
              : (type == ActorType.bot ? ActorRole.bot : ActorRole.robot),
          capabilities: const ['scouting'],
          audit: audit,
        );

        final restored = Actor.fromMap(actor.toMap());
        expect(restored.id, actor.id);
        expect(restored.actorType, type);
        expect(restored.capabilities, ['scouting']);
      }
    });

    test('LocationNode serializes GIS boundary and exports GeoJSON Polygon', () {
      final zone = LocationNode(
        id: 'loc_zone_1',
        farmId: 'farm_1',
        kind: LocationKind.zone,
        name: 'North Zone',
        code: 'Z-01',
        boundary: const [
          GeoPoint(latitude: 12.9725, longitude: 77.5935),
          GeoPoint(latitude: 12.9725, longitude: 77.5957),
          GeoPoint(latitude: 12.9716, longitude: 77.5957),
          GeoPoint(latitude: 12.9716, longitude: 77.5935),
        ],
        audit: audit,
      );

      final restored = LocationNode.fromMap(zone.toMap());
      expect(restored.kind, LocationKind.zone);
      expect(restored.boundary.length, 4);
      expect(restored.effectiveCenter, isNotNull);

      final geoJson = restored.toGeoJsonFeature();
      expect(geoJson, isNotNull);
      expect(geoJson!['geometry']['type'], 'Polygon');
    });

    test('FarmAsset supports placement in spatial hierarchy and free GPS', () {
      final asset = FarmAsset(
        id: 'asset_1',
        farmId: 'farm_1',
        name: 'Vermicompost',
        category: AssetCategory.inputInventory,
        quantity: 250,
        unit: 'kg',
        placement: const AssetPlacement(
          zoneId: 'loc_zone_1',
          subZoneId: 'loc_subzone_1',
          geoPoint: GeoPoint(latitude: 12.9721, longitude: 77.5941),
          fieldLabel: 'East Compost Shed',
        ),
        audit: audit,
      );

      final restored = FarmAsset.fromMap(asset.toMap());
      expect(restored.category, AssetCategory.inputInventory);
      expect(restored.mobility, AssetMobility.movable);
      expect(restored.quantity, 250);
      expect(restored.placement.zoneId, 'loc_zone_1');
      expect(restored.placement.subZoneId, 'loc_subzone_1');
      expect(restored.placement.geoPoint?.latitude, 12.9721);

      final pumpHouse = FarmAsset(
        id: 'asset_pump_1',
        farmId: 'farm_1',
        name: 'Solar Borewell & Pump House',
        category: AssetCategory.infrastructure,
        mobility: AssetMobility.immovable,
        audit: audit,
      );
      final restoredPump = FarmAsset.fromMap(pumpHouse.toMap());
      expect(restoredPump.isImmovable, isTrue);
    });

    test('TelemetryPing supports GPS and Camera tracking sources', () {
      final ping = TelemetryPing(
        id: TelemetryPing.docIdFor('asset_livestock_1'),
        farmId: 'farm_1',
        targetType: DocType.asset,
        targetId: 'asset_livestock_1',
        label: 'Desi Gir Cows',
        geoPoint: const GeoPoint(latitude: 12.9710, longitude: 77.5951),
        source: TrackingSource.camera,
        sourceDeviceId: 'CAM-PASTURE-01',
        timestamp: DateTime.now().toUtc(),
      );

      final restored = TelemetryPing.fromMap(ping.toMap());
      expect(restored.source, TrackingSource.camera);
      expect(restored.sourceDeviceId, 'CAM-PASTURE-01');
      expect(restored.geoPoint.latitude, 12.9710);
    });

    test('StructureCatalog global JSON and FarmStructure round-trip', () {
      final catalog = StructureCatalog.defaults('farm_1');
      expect(catalog.types.containsKey('raised_bed'), isTrue);
      expect(catalog.types.containsKey('vertical_wall'), isTrue);
      expect(catalog.types.containsKey('bamboo_structure'), isTrue);

      final customDef = const StructureTypeDef(
        typeId: 'user_bamboo_mandap',
        name: 'Bamboo Mandap',
        geometryType: GisGeometryType.polygon,
        defaultFieldValues: {'heightM': 2.5, 'material': 'Bamboo'},
      );
      final updatedCatalog =
          StructureCatalog.fromMap(catalog.withType(customDef, audit).toMap());
      expect(updatedCatalog.typeById('user_bamboo_mandap')?.name, 'Bamboo Mandap');

      final structure = FarmStructure(
        id: 'struct_01',
        farmId: 'farm_1',
        typeId: 'user_bamboo_mandap',
        name: 'North Mandap #1',
        geometry: const StructureGeometry(
          type: GisGeometryType.polygon,
          coordinates: [
            GeoPoint(latitude: 12.9720, longitude: 77.5940),
            GeoPoint(latitude: 12.9720, longitude: 77.5942),
            GeoPoint(latitude: 12.9718, longitude: 77.5942),
          ],
        ),
        fieldValues: const {'heightM': 3.0},
        audit: audit,
      );

      final restored = FarmStructure.fromMap(structure.toMap());
      final resolved = restored.resolvedFieldValues(updatedCatalog);
      expect(resolved['heightM'], 3.0); // instance override
      expect(resolved['material'], 'Bamboo'); // inherited from global JSON
      expect(restored.toGeoJsonFeature(updatedCatalog)!['geometry']['type'], 'Polygon');
    });

    test('TaskEvent, FieldObservation, and BotEvent round-trip cleanly', () {
      final now = DateTime.now().toUtc();
      final taskEvent = TaskEvent(
        id: 'tevt_1',
        farmId: 'farm_1',
        taskId: 'task_1',
        actorId: 'actor_worker_1',
        actorName: 'Ravi',
        actorType: ActorType.human,
        eventType: TaskEventType.completed,
        notes: 'Finished mulching Bed A1',
        geoPoint: const GeoPoint(latitude: 12.9721, longitude: 77.5941),
        timestamp: now,
      );
      final restoredEvt = TaskEvent.fromMap(taskEvent.toMap());
      expect(restoredEvt.taskId, 'task_1');
      expect(restoredEvt.eventType, TaskEventType.completed);
      expect(restoredEvt.notes, 'Finished mulching Bed A1');

      final obs = FieldObservation(
        id: 'obs_1',
        farmId: 'farm_1',
        actorId: 'actor_worker_1',
        actorName: 'Ravi',
        actorType: ActorType.human,
        category: ObservationCategory.pestDisease,
        notes: 'Aphids spotted on tomato leaves',
        geoPoint: const GeoPoint(latitude: 12.9722, longitude: 77.5945),
        timestamp: now,
      );
      final restoredObs = FieldObservation.fromMap(obs.toMap());
      expect(restoredObs.category, ObservationCategory.pestDisease);
      expect(restoredObs.notes, 'Aphids spotted on tomato leaves');

      final botEvent = BotEvent(
        id: 'botevt_1',
        farmId: 'farm_1',
        botActorId: 'actor_bot_1',
        botName: 'PestScout AI',
        observationId: 'obs_1',
        severity: AlertSeverity.warning,
        title: 'Early aphid outbreak in North Zone',
        summary: '6 tomato plants affected near Bed A1',
        recommendedAction: 'Spray organic neem oil in evening',
        geoPoint: const GeoPoint(latitude: 12.9722, longitude: 77.5945),
        timestamp: now,
      );
      final restoredBot = BotEvent.fromMap(botEvent.toMap());
      expect(restoredBot.severity, AlertSeverity.warning);
      expect(restoredBot.observationId, 'obs_1');
      expect(restoredBot.recommendedAction, 'Spray organic neem oil in evening');
    });

    test('FarmSyncConfig computes role-scoped Couchbase Sync Gateway channels', () {
      const adminCfg = FarmSyncConfig(
        gatewayUrl: 'ws://192.168.1.50:4984/myfarm',
        username: 'admin',
        password: 'secret',
        farmId: 'farm_1',
        actorId: 'actor_admin',
        isAdmin: true,
      );
      expect(
        adminCfg.channels,
        containsAll([
          'farm:farm_1:layout',
          'farm:farm_1:admin',
          'farm:farm_1:observations',
          'actor:actor_admin:tasks',
        ]),
      );

      const workerCfg = FarmSyncConfig(
        gatewayUrl: 'ws://192.168.1.50:4984/myfarm',
        username: 'ravi',
        password: 'secret',
        farmId: 'farm_1',
        actorId: 'actor_ravi',
        isAdmin: false,
      );
      expect(
        workerCfg.channels,
        unorderedEquals(['farm:farm_1:layout', 'actor:actor_ravi:tasks']),
      );

      const botCfg = FarmSyncConfig(
        gatewayUrl: 'ws://192.168.1.50:4984/myfarm',
        username: 'bot',
        password: 'secret',
        farmId: 'farm_1',
        actorId: 'actor_bot_1',
        isAdmin: false,
        isBot: true,
      );
      expect(
        botCfg.channels,
        unorderedEquals([
          'farm:farm_1:layout',
          'farm:farm_1:observations',
          'actor:actor_bot_1:tasks',
        ]),
      );
    });

    test('BotDefinition round-trips and builds human-readable ruleSummary', () {
      final def = BotDefinition(
        id: 'botdef_bed1',
        farmId: 'farm_1',
        actorId: 'actor_bot_bed1',
        name: 'Bed 1 Humidity Bot',
        naturalLanguagePrompt:
            'Check humidity level on Bed 1 every 30 minutes and alert if below 40%',
        triggerKind: BotTriggerKind.schedule,
        intervalMinutes: 30,
        locationNodeId: 'loc_bed_1',
        locationLabel: 'Bed 1',
        metric: 'humidity',
        operator: BotRuleOperator.lessThan,
        threshold: 40,
        unit: '%',
        alertSeverity: AlertSeverity.warning,
        audit: audit,
      );

      final restored = BotDefinition.fromMap(def.toMap());
      expect(restored.name, 'Bed 1 Humidity Bot');
      expect(restored.locationNodeId, 'loc_bed_1');
      expect(restored.threshold, 40);
      expect(restored.ruleSummary, 'Every 30m • Bed 1 • humidity < 40%');
    });
  });
}
