function sync(doc, oldDoc, meta) {
  // =========================================================================
  // MyFarm Role-Scoped Channel-Routing Sync Function (Local LAN Sync Gateway)
  //
  // Channels:
  //   - farm:<farmId>:layout -> Shared map, Zones, Sub-Zones, Structures, Assets, Actors
  //   - actor:<actorId>:tasks -> Private per-actor assigned Tasks & TaskEvents
  //   - farm:<farmId>:admin  -> Full farm visibility for Admin Workstation
  // =========================================================================

  var layoutTypes = [
    'Farm',
    'Actor',
    'LocationNode',
    'Structure',
    'StructureCatalog',
    'Asset'
  ];

  var taskTypes = ['Task', 'TaskEvent'];
  var adminOnlyTypes = ['ActivityLog', 'TelemetryPing', 'BotEvent'];

  // 1. Handle deletions (Tombstones)
  if (doc._deleted) {
    if (oldDoc && oldDoc.farmId) {
      if (layoutTypes.indexOf(oldDoc.type) !== -1) {
        channel('farm:' + oldDoc.farmId + ':layout');
      }
      if (oldDoc.type === 'Observation' || oldDoc.type === 'BotDefinition') {
        channel('farm:' + oldDoc.farmId + ':observations');
      }
      channel('farm:' + oldDoc.farmId + ':admin');
      if (oldDoc.assignedActorId) {
        channel('actor:' + oldDoc.assignedActorId + ':tasks');
      }
      if (oldDoc.actorId) {
        channel('actor:' + oldDoc.actorId + ':tasks');
      }
    }
    return;
  }

  var farmId = doc.type === 'Farm' ? (doc.id || doc._id) : doc.farmId;
  if (!farmId) {
    throw({ forbidden: 'Document must specify farmId' });
  }

  // 2. Shared Farm Layout & Assets (pulled by all humans, bots, and robots)
  if (layoutTypes.indexOf(doc.type) !== -1) {
    channel('farm:' + farmId + ':layout');
    channel('farm:' + farmId + ':admin');
    return;
  }

  // 3. Field Observations & BotDefinitions (consumed by AI Bots & Admin)
  if (doc.type === 'Observation' || doc.type === 'BotDefinition') {
    channel('farm:' + farmId + ':observations');
    channel('farm:' + farmId + ':admin');
    if (doc.actorId) {
      channel('actor:' + doc.actorId + ':tasks');
    }
    return;
  }

  // 3. Per-Actor Tasks & Append-Only TaskEvents
  if (taskTypes.indexOf(doc.type) !== -1) {
    channel('farm:' + farmId + ':admin');
    if (doc.assignedActorId) {
      channel('actor:' + doc.assignedActorId + ':tasks');
    }
    if (doc.actorId) {
      channel('actor:' + doc.actorId + ':tasks');
    }
    return;
  }

  // 4. Admin Audit Logs & Telemetry
  if (adminOnlyTypes.indexOf(doc.type) !== -1) {
    channel('farm:' + farmId + ':admin');
  }
}
