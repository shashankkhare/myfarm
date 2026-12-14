import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:myfarm_shared/myfarm_shared.dart';

import '../../services/farm_store.dart';
import '../../services/gis_geometry.dart';
import '../theme/farm_theme.dart';

/// Callbacks supplied by the host screen (e.g. Home Map) so any document viewer
/// can trigger map navigation or editing actions cleanly.
class DocViewerActions {
  final VoidCallback? onClose;
  final void Function(LocationNode node)? onZoomToLocation;
  final void Function(LocationNode node)? onEditLocation;
  final Future<void> Function(LocationNode node)? onDeleteLocation;
  final void Function(FarmStructure structure)? onZoomToStructure;
  final Future<void> Function(FarmStructure structure)? onDeleteStructure;
  final void Function(FarmAsset asset)? onAttachImmovableAsset;
  final void Function(GeoPoint point)? onFocusGeoPoint;
  final VoidCallback? onEditFarmBoundary;

  const DocViewerActions({
    this.onClose,
    this.onZoomToLocation,
    this.onEditLocation,
    this.onDeleteLocation,
    this.onZoomToStructure,
    this.onDeleteStructure,
    this.onAttachImmovableAsset,
    this.onFocusGeoPoint,
    this.onEditFarmBoundary,
  });
}

/// Abstract base class for document-type-specific viewers in MyFarm.
/// Use [FarmDocViewer.forDocument] to resolve the right viewer widget for any
/// farm document (`Farm`, `LocationNode`, `FarmAsset`, `TelemetryPing`, `Actor`, `FarmTask`).
abstract class FarmDocViewer extends StatelessWidget {
  final FarmStore store;
  final DocViewerActions actions;

  const FarmDocViewer({
    super.key,
    required this.store,
    this.actions = const DocViewerActions(),
  });

  static Widget forDocument({
    required Object document,
    required FarmStore store,
    DocViewerActions actions = const DocViewerActions(),
  }) {
    return switch (document) {
      Farm f => FarmDocDetailViewer(farm: f, store: store, actions: actions),
      LocationNode loc =>
        LocationNodeViewer(location: loc, store: store, actions: actions),
      FarmStructure s =>
        StructureDocViewer(structure: s, store: store, actions: actions),
      FarmAsset asset =>
        AssetDocViewer(asset: asset, store: store, actions: actions),
      TelemetryPing ping =>
        TelemetryDocViewer(ping: ping, store: store, actions: actions),
      Actor actor => ActorDocViewer(actor: actor, store: store, actions: actions),
      FarmTask task => TaskDocViewer(task: task, store: store, actions: actions),
      _ => Padding(
          padding: const EdgeInsets.all(16),
          child: Text('No viewer registered for ${document.runtimeType}'),
        ),
    };
  }

  Widget buildHeader(
    BuildContext context, {
    required IconData icon,
    required Color color,
    required String title,
    required String badge,
  }) {
    return Row(
      children: [
        CircleAvatar(
          backgroundColor: color.withValues(alpha: 0.15),
          child: Icon(icon, color: color),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: Theme.of(context)
                    .textTheme
                    .titleMedium
                    ?.copyWith(fontWeight: FontWeight.bold),
              ),
              Text(
                badge,
                style: TextStyle(fontSize: 12, color: color),
              ),
            ],
          ),
        ),
        if (actions.onClose != null)
          IconButton(
            tooltip: 'Close Inspector',
            icon: const Icon(Icons.close_rounded),
            onPressed: actions.onClose,
          ),
      ],
    );
  }

  Widget infoRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 110,
            child: Text(
              label,
              style: TextStyle(
                fontSize: 12,
                color: Colors.grey.shade700,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }
}

/// Viewer for [Farm] documents.
class FarmDocDetailViewer extends FarmDocViewer {
  final Farm farm;

  const FarmDocDetailViewer({
    super.key,
    required this.farm,
    required super.store,
    super.actions,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        buildHeader(
          context,
          icon: Icons.eco_rounded,
          color: FarmTheme.forestGreen,
          title: farm.name,
          badge: farm.organicCertified ? 'Organic Farm' : 'Farm',
        ),
        const Divider(height: 18),
        if (farm.totalAreaAcres != null)
          infoRow('Total Area', '${farm.totalAreaAcres!.toStringAsFixed(2)} acres'),
        if (farm.center != null) infoRow('Center GPS', '${farm.center}'),
        infoRow('Boundary', '${farm.boundary.length} vertices'),
        infoRow('Zones', '${store.zones.length}'),
        infoRow('Immovable Assets', '${store.immovableAssets.length}'),
        infoRow('Movable Assets', '${store.movableAssets.length}'),
      ],
    );
  }
}

/// Viewer for [LocationNode] documents (Plot, Zone, Bed, Tree, Structure).
class LocationNodeViewer extends FarmDocViewer {
  final LocationNode location;

  const LocationNodeViewer({
    super.key,
    required this.location,
    required super.store,
    super.actions,
  });

  @override
  Widget build(BuildContext context) {
    final color = FarmTheme.colorForLocation(location.kind);
    final parent = store.locationById(location.parentId);
    final children = store.childrenOf(location.id);
    final placedAssets = store.assetsAtLocation(location.id);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        buildHeader(
          context,
          icon: FarmTheme.iconForLocation(location.kind),
          color: color,
          title: location.name,
          badge:
              '${location.kind.displayName}${location.code != null ? ' • ${location.code}' : ''}',
        ),
        const Divider(height: 18),
        infoRow('Geometry', location.geometryType.displayName),
        if (location.templateName != null)
          infoRow('Structure Type', location.templateName!),
        if (parent != null)
          infoRow('Inside', '${parent.kind.displayName}: ${parent.name}'),
        if (location.speciesOrCrop != null)
          infoRow('Crop / Species', location.speciesOrCrop!),
        if (location.soilType != null) infoRow('Soil Type', location.soilType!),
        if (location.attributes.isNotEmpty)
          for (final entry in location.attributes.entries)
            infoRow(entry.key, entry.value.toString()),
        if (location.areaSqMeters != null)
          infoRow(
            'Area',
            '${location.areaSqMeters!.toStringAsFixed(0)} m² (${GisGeometry.sqMetersToAcres(location.areaSqMeters!).toStringAsFixed(2)} ac)',
          ),
        if (location.effectiveCenter != null)
          infoRow('Map GPS', '${location.effectiveCenter}'),
        if (children.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(
            'Sub-locations (${children.length})',
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: children
                .map(
                  (c) => ActionChip(
                    visualDensity: VisualDensity.compact,
                    avatar: Icon(FarmTheme.iconForLocation(c.kind), size: 14),
                    label: Text(c.name, style: const TextStyle(fontSize: 11)),
                    onPressed: () => actions.onZoomToLocation?.call(c),
                  ),
                )
                .toList(),
          ),
        ],
        if (placedAssets.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(
            'Assets Here (${placedAssets.length})',
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
          ),
          for (final a in placedAssets)
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(FarmTheme.iconForAsset(a.category), size: 18),
              title: Text(a.name, style: const TextStyle(fontSize: 12)),
              subtitle: Text(
                '${a.mobility.displayName} • ${a.status.displayName}',
                style: const TextStyle(fontSize: 11),
              ),
            ),
        ],
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            if (actions.onZoomToLocation != null)
              OutlinedButton.icon(
                onPressed: () => actions.onZoomToLocation!(location),
                icon: const Icon(Icons.zoom_in_map_rounded, size: 16),
                label: const Text('Zoom'),
              ),
            if (actions.onEditLocation != null)
              FilledButton.icon(
                onPressed: () => actions.onEditLocation!(location),
                icon: const Icon(Icons.edit_location_alt_rounded, size: 16),
                label: const Text('Edit Shape'),
              ),
            if (actions.onDeleteLocation != null)
              TextButton.icon(
                onPressed: () => actions.onDeleteLocation!(location),
                icon: const Icon(Icons.delete_outline,
                    size: 16, color: Colors.red),
                label: const Text('Delete', style: TextStyle(color: Colors.red)),
              ),
          ],
        ),
      ],
    );
  }
}

/// Viewer for [FarmStructure] documents (merges global [StructureCatalog]
/// default field values with per-instance overrides).
class StructureDocViewer extends FarmDocViewer {
  final FarmStructure structure;

  const StructureDocViewer({
    super.key,
    required this.structure,
    required super.store,
    super.actions,
  });

  @override
  Widget build(BuildContext context) {
    final catalog = store.structureCatalog;
    final typeDef = catalog.typeById(structure.typeId);
    final color = Color(typeDef?.colorValue ?? 0xFF7B4B2A);
    final fields = structure.resolvedFieldValues(catalog);
    final zone = store.locationById(structure.zoneId);
    final subZone = store.locationById(structure.subZoneId);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        buildHeader(
          context,
          icon: switch (structure.geometry.type) {
            GisGeometryType.point => Icons.place_rounded,
            GisGeometryType.polyline => Icons.timeline_rounded,
            GisGeometryType.polygon => Icons.house_siding_rounded,
          },
          color: color,
          title: structure.name,
          badge: '${typeDef?.name ?? structure.typeId} (${structure.typeId})',
        ),
        const Divider(height: 18),
        infoRow('Geometry', structure.geometry.type.displayName),
        if (zone != null) infoRow('Zone', zone.name),
        if (subZone != null) infoRow('Sub-Zone', subZone.name),
        if (structure.areaSqMeters != null)
          infoRow(
            'Area',
            '${structure.areaSqMeters!.toStringAsFixed(0)} m² (${GisGeometry.sqMetersToAcres(structure.areaSqMeters!).toStringAsFixed(2)} ac)',
          ),
        if (structure.lengthMeters != null)
          infoRow('Length', '${structure.lengthMeters!.toStringAsFixed(1)} m'),
        if (structure.geometry.effectiveCenter != null)
          infoRow('Map GPS', '${structure.geometry.effectiveCenter}'),
        if (fields.isNotEmpty) ...[
          const SizedBox(height: 8),
          const Text(
            'Structure Fields (Catalog + Overrides)',
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
          ),
          for (final entry in fields.entries)
            infoRow(entry.key, entry.value.toString()),
        ],
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            if (actions.onZoomToStructure != null)
              OutlinedButton.icon(
                onPressed: () => actions.onZoomToStructure!(structure),
                icon: const Icon(Icons.zoom_in_map_rounded, size: 16),
                label: const Text('Zoom'),
              ),
            if (actions.onDeleteStructure != null)
              TextButton.icon(
                onPressed: () => actions.onDeleteStructure!(structure),
                icon: const Icon(Icons.delete_outline,
                    size: 16, color: Colors.red),
                label:
                    const Text('Delete', style: TextStyle(color: Colors.red)),
              ),
          ],
        ),
      ],
    );
  }
}

/// Viewer for [FarmAsset] documents (Immovable & Movable).
class AssetDocViewer extends FarmDocViewer {
  final FarmAsset asset;

  const AssetDocViewer({
    super.key,
    required this.asset,
    required super.store,
    super.actions,
  });

  @override
  Widget build(BuildContext context) {
    final accent =
        asset.isImmovable ? FarmTheme.warmSoil : Colors.blueGrey.shade700;
    final assignee = store.actorById(asset.assignedActorId);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        buildHeader(
          context,
          icon: FarmTheme.iconForAsset(asset.category),
          color: accent,
          title: asset.name,
          badge: '${asset.mobility.displayName} • ${asset.category.displayName}',
        ),
        const Divider(height: 18),
        infoRow('Status', asset.status.displayName),
        if (asset.code != null) infoRow('Asset Code', asset.code!),
        infoRow('Location', store.describePlacement(asset.placement)),
        if (asset.placement.geoPoint != null)
          infoRow('Map GPS', '${asset.placement.geoPoint}'),
        if (asset.quantity != null)
          infoRow('Quantity', '${asset.quantity} ${asset.unit ?? ''}'),
        if (assignee != null)
          infoRow(
            'Assigned To',
            '${assignee.name} (${assignee.actorType.displayName})',
          ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            if (asset.placement.geoPoint != null &&
                actions.onFocusGeoPoint != null)
              OutlinedButton.icon(
                onPressed: () =>
                    actions.onFocusGeoPoint!(asset.placement.geoPoint!),
                icon: const Icon(Icons.my_location_rounded, size: 16),
                label: const Text('Locate'),
              ),
            if (asset.isImmovable && actions.onAttachImmovableAsset != null)
              FilledButton.icon(
                onPressed: () => actions.onAttachImmovableAsset!(asset),
                icon: const Icon(Icons.push_pin_rounded, size: 16),
                label: Text(
                  asset.placement.geoPoint == null
                      ? 'Attach to Map'
                      : 'Reposition on Map',
                ),
              ),
          ],
        ),
        if (asset.isMovable)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              'Movable asset — tracked dynamically via GPS, camera vision, or assignments rather than permanently pinned.',
              style: TextStyle(fontSize: 11, color: Colors.grey.shade700),
            ),
          ),
      ],
    );
  }
}

/// Viewer for [TelemetryPing] live tracker documents (GPS / Camera / Beacon).
class TelemetryDocViewer extends FarmDocViewer {
  final TelemetryPing ping;

  const TelemetryDocViewer({
    super.key,
    required this.ping,
    required super.store,
    super.actions,
  });

  @override
  Widget build(BuildContext context) {
    final df = DateFormat('HH:mm:ss');
    final color = ping.actorType != null
        ? FarmTheme.colorForActor(ping.actorType!)
        : Colors.purple.shade700;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        buildHeader(
          context,
          icon: switch (ping.source) {
            TrackingSource.gps => Icons.gps_fixed_rounded,
            TrackingSource.camera => Icons.videocam_rounded,
            TrackingSource.beacon => Icons.wifi_tethering_rounded,
            TrackingSource.manual => Icons.push_pin_rounded,
          },
          color: color,
          title: ping.label,
          badge: 'Live Tracker • ${ping.source.displayName}',
        ),
        const Divider(height: 18),
        infoRow('Target Type', ping.targetType),
        infoRow('GPS', '${ping.geoPoint}'),
        if (ping.sourceDeviceId != null)
          infoRow('Device / Cam', ping.sourceDeviceId!),
        if (ping.speedMps != null)
          infoRow('Speed', '${ping.speedMps!.toStringAsFixed(2)} m/s'),
        if (ping.accuracyMeters != null)
          infoRow('Accuracy', '±${ping.accuracyMeters!.toStringAsFixed(2)} m'),
        if (ping.batteryPercent != null)
          infoRow('Battery', '${ping.batteryPercent!.toStringAsFixed(0)}%'),
        infoRow('Last Ping', df.format(ping.timestamp.toLocal())),
      ],
    );
  }
}

/// Viewer for [Actor] documents (Human, Bot, Robot).
class ActorDocViewer extends FarmDocViewer {
  final Actor actor;

  const ActorDocViewer({
    super.key,
    required this.actor,
    required super.store,
    super.actions,
  });

  @override
  Widget build(BuildContext context) {
    final color = FarmTheme.colorForActor(actor.actorType);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        buildHeader(
          context,
          icon: FarmTheme.iconForActor(actor.actorType),
          color: color,
          title: actor.name,
          badge: '${actor.actorType.displayName} • ${actor.role.displayName}',
        ),
        const Divider(height: 18),
        infoRow('Active', actor.active ? 'Yes' : 'Disabled'),
        if (actor.hardwareId != null) infoRow('Hardware ID', actor.hardwareId!),
        if (actor.capabilities.isNotEmpty)
          infoRow('Capabilities', actor.capabilities.join(', ')),
      ],
    );
  }
}

/// Viewer for [FarmTask] documents.
class TaskDocViewer extends FarmDocViewer {
  final FarmTask task;

  const TaskDocViewer({
    super.key,
    required this.task,
    required super.store,
    super.actions,
  });

  @override
  Widget build(BuildContext context) {
    final assignee = store.actorById(task.assignedActorId);
    final loc = store.locationById(task.locationNodeId);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        buildHeader(
          context,
          icon: Icons.task_alt_rounded,
          color: FarmTheme.forestGreen,
          title: task.title,
          badge: '${task.status.displayName} • ${task.priority.displayName}',
        ),
        const Divider(height: 18),
        if (task.description != null) infoRow('Details', task.description!),
        if (assignee != null)
          infoRow(
            'Assigned To',
            '${assignee.name} (${assignee.actorType.displayName})',
          ),
        if (loc != null)
          infoRow('Location', '${loc.kind.displayName}: ${loc.name}'),
      ],
    );
  }
}
