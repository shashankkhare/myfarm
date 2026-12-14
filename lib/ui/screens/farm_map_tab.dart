import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:myfarm_shared/myfarm_shared.dart';

import '../../services/farm_store.dart';
import '../../services/gis_geometry.dart';
import '../../services/offline_tile_manager.dart';
import '../theme/farm_theme.dart';
import '../viewers/farm_doc_viewer.dart';

enum _MapInteractionMode {
  browse,
  drawFarmBoundary,
  drawLocationPolygon,
  drawLocationPolyline,
  dropLocationPoint,
  placeNewAsset,
  attachExistingAsset,
  logObservation,
}

/// Sub-tools inside the Advanced Polygon Vertex Editor.
enum _VertexEditTool {
  add,
  move,
  deletePoint,
}

/// Farm Workstation GIS Command Map:
/// - Opens directly to the map on app launch.
/// - On first launch (when no farm is configured), guides the Admin to input
///   the offline map + farm name, draw the Farm boundary on the map, and then
///   draw Plots on the map.
/// - Supports drawing Plots, Zones, Beds, Trees, and Structures directly on the
///   map with live geodesic area calculation (m² & acres).
/// - Supports attaching existing assets to the map and viewing live moving
///   actors/assets tracked via GPS, field cameras, or beacons.
class FarmMapTab extends StatefulWidget {
  final FarmStore store;
  const FarmMapTab({super.key, required this.store});

  @override
  State<FarmMapTab> createState() => _FarmMapTabState();
}

class _FarmMapTabState extends State<FarmMapTab> {
  final MapController _mapController = MapController();

  Directory? _tilesDir;
  OfflineTileStats _tileStats =
      const OfflineTileStats(tileCount: 0, totalBytes: 0);

  bool _showZones = true;
  bool _showSubZones = true;
  bool _showBeds = true;
  bool _showTrees = true;
  bool _showLines = true;
  bool _showStructures = true;
  bool _showImmovableAssets = true;
  bool _showMovableAssets = false;
  bool _showLiveTracking = true;
  bool _showOfflineTiles = true;
  bool _showGrid = true;
  bool _layersExpanded = false;
  int _tileLayerVersion = 0;

  // Fast Map Search & Selected Document Inspector (rendered via FarmDocViewer)
  final TextEditingController _searchCtrl = TextEditingController();
  String _searchQuery = '';
  Object? _selectedDoc;

  _MapInteractionMode _mode = _MapInteractionMode.browse;
  final List<LatLng> _draftPoints = [];
  final List<List<LatLng>> _undoStack = [];
  _VertexEditTool _vertexTool = _VertexEditTool.add;
  int? _selectedVertexIndex;
  LocationKind _drawLocationKind = LocationKind.zone;
  LocationNode? _drawParentLocation;
  StructureTypeDef? _activeStructureType;
  FarmStructure? _editingStructure;
  LocationNode? _editingLocation;
  bool _editingExistingFarmBoundary = false;
  FarmAsset? _assetToAttach;

  // Live camera HUD state for Zoom / Pan feedback
  double _currentZoom = 17.2;
  LatLng _currentCenter = const LatLng(12.9716, 77.5946);

  // First-time farm setup wizard state
  bool _setupPromptShown = false;
  bool _inOnboardingFlow = false;
  String _pendingFarmName = '';
  double _pendingFarmAcres = 5.0;
  LatLng _setupCenter = const LatLng(12.9716, 77.5946);

  @override
  void initState() {
    super.initState();
    _loadTileCacheInfo();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _maybePromptFirstTimeSetup();
    });
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  void _maybePromptFirstTimeSetup() {
    if (!mounted || _setupPromptShown) return;
    if (widget.store.needsFarmSetup) {
      _setupPromptShown = true;
      _showFirstTimeFarmSetupDialog();
    }
  }

  Future<void> _loadTileCacheInfo({bool refreshTileLayer = false}) async {
    final dir = await OfflineTilePackManager.getTilesDirectory();
    final stats = await OfflineTilePackManager.getStats();
    if (!mounted) return;
    if (refreshTileLayer) {
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
    }
    setState(() {
      _tilesDir = dir;
      _tileStats = stats;
      if (refreshTileLayer) {
        _tileLayerVersion++;
      }
    });
  }

  LatLng _initialCenter() {
    final c = widget.store.farm?.center;
    if (c != null) return LatLng(c.latitude, c.longitude);
    return _setupCenter;
  }

  // =========================================================================
  // First-Time Admin Farm Setup Wizard
  // =========================================================================

  Future<void> _showFirstTimeFarmSetupDialog() async {
    final nameCtrl = TextEditingController(text: _pendingFarmName);
    final sizeCtrl =
        TextEditingController(text: _pendingFarmAcres.toStringAsFixed(1));
    final latCtrl =
        TextEditingController(text: _setupCenter.latitude.toStringAsFixed(5));
    final lngCtrl =
        TextEditingController(text: _setupCenter.longitude.toStringAsFixed(5));
    String areaUnit = 'acres';
    String? errorText;

    double parsedAcres() {
      final raw = double.tryParse(sizeCtrl.text.trim()) ?? _pendingFarmAcres;
      if (raw <= 0) return 5.0;
      return areaUnit == 'hectares' ? GisGeometry.hectaresToAcres(raw) : raw;
    }

    final action = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final lat =
              double.tryParse(latCtrl.text.trim()) ?? _setupCenter.latitude;
          final lng =
              double.tryParse(lngCtrl.text.trim()) ?? _setupCenter.longitude;
          final acres = parsedAcres();
          final bbox = GisGeometry.boundingBoxForAcres(
            center: LatLng(lat, lng),
            acres: acres,
          );
          final estTiles = OfflineTilePackManager.estimateTileCount(
            southWest: bbox.southWest,
            northEast: bbox.northEast,
            minZoom: 15,
            maxZoom: 18,
          );

          return AlertDialog(
            title: const Row(
              children: [
                Icon(Icons.eco_rounded, color: FarmTheme.forestGreen),
                SizedBox(width: 8),
                Expanded(child: Text('Welcome to MyFarm Setup')),
              ],
            ),
            content: SizedBox(
              width: 460,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'No farm layout is configured yet. Enter your farm name '
                      'and approximate size so MyFarm can calculate the exact '
                      'offline map area to download, then draw your farm '
                      'boundary and zones directly on the map.',
                    ),
                    const SizedBox(height: 16),
                    TextField(
                      controller: nameCtrl,
                      autofocus: true,
                      decoration: InputDecoration(
                        labelText: 'Farm Name *',
                        hintText: 'e.g. Green Valley Organic Farm',
                        border: const OutlineInputBorder(),
                        errorText: errorText,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          flex: 2,
                          child: TextField(
                            controller: sizeCtrl,
                            keyboardType: const TextInputType.numberWithOptions(
                              decimal: true,
                            ),
                            decoration: const InputDecoration(
                              labelText: 'Approximate Farm Size *',
                              hintText: 'e.g. 5',
                              border: OutlineInputBorder(),
                              isDense: true,
                            ),
                            onChanged: (_) => setDialogState(() {}),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: DropdownButtonFormField<String>(
                            initialValue: areaUnit,
                            decoration: const InputDecoration(
                              labelText: 'Unit',
                              border: OutlineInputBorder(),
                              isDense: true,
                            ),
                            items: const [
                              DropdownMenuItem(
                                value: 'acres',
                                child: Text('Acres'),
                              ),
                              DropdownMenuItem(
                                value: 'hectares',
                                child: Text('Hectares'),
                              ),
                            ],
                            onChanged: (v) {
                              if (v != null) {
                                setDialogState(() => areaUnit = v);
                              }
                            },
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Map download coverage: ~${bbox.halfSpanMeters.round()} m radius '
                      '• ~$estTiles OSM tiles (Zoom 15–18, ~${(estTiles * 0.025).toStringAsFixed(1)} MB)',
                      style: TextStyle(
                        fontSize: 12,
                        color: Colors.grey.shade700,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: latCtrl,
                            keyboardType: const TextInputType.numberWithOptions(
                              decimal: true,
                              signed: true,
                            ),
                            decoration: const InputDecoration(
                              labelText: 'Map Center Latitude',
                              border: OutlineInputBorder(),
                              isDense: true,
                            ),
                            onChanged: (_) => setDialogState(() {}),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextField(
                            controller: lngCtrl,
                            keyboardType: const TextInputType.numberWithOptions(
                              decimal: true,
                              signed: true,
                            ),
                            decoration: const InputDecoration(
                              labelText: 'Map Center Longitude',
                              border: OutlineInputBorder(),
                              isDense: true,
                            ),
                            onChanged: (_) => setDialogState(() {}),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    OutlinedButton.icon(
                      onPressed: () async {
                        _setupCenter = LatLng(lat, lng);
                        _pendingFarmAcres = acres;
                        await _showOfflinePackDialog(
                          overrideCenter: _setupCenter,
                          overrideAcres: _pendingFarmAcres,
                        );
                        if (ctx.mounted) setDialogState(() {});
                      },
                      icon: const Icon(Icons.download_for_offline_rounded),
                      label: Text(
                        'Input / Download Offline Map (${_tileStats.tileCount} tiles cached)',
                      ),
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, 'sample'),
                child: const Text('Load Sample Farm'),
              ),
              FilledButton.icon(
                onPressed: () {
                  if (nameCtrl.text.trim().isEmpty) {
                    setDialogState(
                      () => errorText = 'Please enter a farm name',
                    );
                    return;
                  }
                  _setupCenter = LatLng(lat, lng);
                  _pendingFarmAcres = acres;
                  _pendingFarmName = nameCtrl.text.trim();
                  Navigator.pop(ctx, 'draw');
                },
                icon: const Icon(Icons.draw_rounded),
                label: const Text('Draw Farm on Map'),
              ),
            ],
          );
        },
      ),
    );

    if (!mounted) return;
    if (action == 'sample') {
      await widget.store.loadSampleOrganicFarm();
      if (mounted) {
        _mapController.move(_initialCenter(), 17.2);
      }
      return;
    }

    if (action == 'draw') {
      _mapController.move(_setupCenter, 17.2);
      setState(() {
        _inOnboardingFlow = true;
        _mode = _MapInteractionMode.drawFarmBoundary;
        _draftPoints.clear();
      });
    }
  }

  // =========================================================================
  // Interactive GIS Drawing (Farm Boundary, Plots, Zones, Beds, Trees, Structures)
  // =========================================================================

  void _pushUndoSnapshot() {
    _undoStack.add(List<LatLng>.from(_draftPoints));
    if (_undoStack.length > 30) {
      _undoStack.removeAt(0);
    }
  }

  void _undoDraftEdit() {
    if (_undoStack.isEmpty) return;
    setState(() {
      _draftPoints
        ..clear()
        ..addAll(_undoStack.removeLast());
      _selectedVertexIndex = null;
    });
  }

  void _startDrawingLocation(
    LocationKind kind, {
    StructureTypeDef? structureType,
  }) {
    if (widget.store.farm == null) {
      _showFirstTimeFarmSetupDialog();
      return;
    }
    final geom = structureType?.geometryType ?? kind.defaultGeometryType;
    setState(() {
      _draftPoints.clear();
      _undoStack.clear();
      _vertexTool = _VertexEditTool.add;
      _selectedVertexIndex = null;
      _editingLocation = null;
      _editingStructure = null;
      _editingExistingFarmBoundary = false;
      _drawLocationKind = kind;
      _activeStructureType = structureType;
      _drawParentLocation = null;
      _assetToAttach = null;
      _mode = switch (geom) {
        GisGeometryType.point => _MapInteractionMode.dropLocationPoint,
        GisGeometryType.polyline => _MapInteractionMode.drawLocationPolyline,
        GisGeometryType.polygon => _MapInteractionMode.drawLocationPolygon,
      };
    });
  }

  Future<void> _showCreateStructureTemplateDialog() async {
    final nameCtrl = TextEditingController();
    final descCtrl = TextEditingController();
    final fieldsCtrl = TextEditingController();
    var geom = GisGeometryType.polygon;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Add Structure Type to Global Catalog'),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: nameCtrl,
                    autofocus: true,
                    decoration: const InputDecoration(
                      labelText: 'Structure Type Name *',
                      hintText: 'e.g. Bamboo Mandap, Keyhole Bed, Azolla Tank',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 12),
                  SegmentedButton<GisGeometryType>(
                    segments: const [
                      ButtonSegment(
                        value: GisGeometryType.polygon,
                        icon: Icon(Icons.pentagon_outlined, size: 16),
                        label: Text('Polygon'),
                      ),
                      ButtonSegment(
                        value: GisGeometryType.polyline,
                        icon: Icon(Icons.timeline_rounded, size: 16),
                        label: Text('Polyline'),
                      ),
                      ButtonSegment(
                        value: GisGeometryType.point,
                        icon: Icon(Icons.place_outlined, size: 16),
                        label: Text('Point'),
                      ),
                    ],
                    selected: {geom},
                    onSelectionChanged: (sel) =>
                        setDialogState(() => geom = sel.first),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: descCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Description (optional)',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: fieldsCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Default Fields (key=value, comma-separated)',
                      hintText: 'e.g. heightM=2.5, material=Bamboo',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Save & Draw'),
            ),
          ],
        ),
      ),
    );

    if (saved == true && nameCtrl.text.trim().isNotEmpty) {
      final defaultFields = <String, dynamic>{};
      for (final raw in fieldsCtrl.text.split(',')) {
        final trimmed = raw.trim();
        if (trimmed.isEmpty) continue;
        final parts = trimmed.split('=');
        final k = parts.first.trim();
        if (k.isEmpty) continue;
        final v = parts.length > 1 ? parts.sublist(1).join('=').trim() : '';
        defaultFields[k] = num.tryParse(v) ?? v;
      }
      final created = await widget.store.saveStructureTypeDef(
        name: nameCtrl.text.trim(),
        description: descCtrl.text.trim(),
        geometryType: geom,
        defaultFieldValues: defaultFields,
      );
      if (mounted) {
        _startDrawingLocation(LocationKind.structure, structureType: created);
      }
    }
  }

  Future<void> _pickStructureTemplateAndDraw() async {
    if (widget.store.farm == null) {
      _showFirstTimeFarmSetupDialog();
      return;
    }
    final types = widget.store.structureTypes;
    final choice = await showDialog<Object?>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Choose Structure Type (Global Catalog)'),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                FilledButton.icon(
                  onPressed: () => Navigator.pop(ctx, 'create_new'),
                  icon: const Icon(Icons.add_rounded),
                  label: const Text('Define Custom Structure Type'),
                ),
                const SizedBox(height: 12),
                for (final def in types)
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: CircleAvatar(
                      radius: 16,
                      backgroundColor:
                          Color(def.colorValue).withValues(alpha: 0.16),
                      child: Icon(
                        switch (def.geometryType) {
                          GisGeometryType.point => Icons.place_rounded,
                          GisGeometryType.polyline => Icons.timeline_rounded,
                          GisGeometryType.polygon => Icons.house_siding_rounded,
                        },
                        size: 16,
                        color: Color(def.colorValue),
                      ),
                    ),
                    title: Text(
                      def.name,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    subtitle: Text(
                      '${def.typeId} • ${def.geometryType.displayName} • ${def.isPredefined ? 'Predefined' : 'Custom'}'
                      '${def.defaultFieldValues.isNotEmpty ? ' • ${def.defaultFieldValues.keys.join(', ')}' : ''}',
                      style: const TextStyle(fontSize: 11),
                    ),
                    trailing: def.isPredefined
                        ? null
                        : IconButton(
                            tooltip: 'Remove Custom Type',
                            icon: const Icon(
                              Icons.delete_outline,
                              size: 18,
                              color: Colors.red,
                            ),
                            onPressed: () async {
                              await widget.store
                                  .deleteStructureTypeDef(def.typeId);
                              if (ctx.mounted) Navigator.pop(ctx, null);
                            },
                          ),
                    onTap: () => Navigator.pop(ctx, def),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, null),
            child: const Text('Cancel'),
          ),
        ],
      ),
    );

    if (!mounted || choice == null) return;
    if (choice == 'create_new') {
      await _showCreateStructureTemplateDialog();
    } else if (choice is StructureTypeDef) {
      _startDrawingLocation(LocationKind.structure, structureType: choice);
    }
  }

  void _startEditingLocation(LocationNode loc) {
    setState(() {
      _editingLocation = loc;
      _editingExistingFarmBoundary = false;
      _drawLocationKind = loc.kind;
      _undoStack.clear();
      _vertexTool = _VertexEditTool.move;
      _selectedVertexIndex = null;
      _draftPoints
        ..clear()
        ..addAll(loc.boundary.map((g) => LatLng(g.latitude, g.longitude)));
      _mode = switch (loc.geometryType) {
        GisGeometryType.point => _MapInteractionMode.dropLocationPoint,
        GisGeometryType.polyline => _MapInteractionMode.drawLocationPolyline,
        GisGeometryType.polygon => _MapInteractionMode.drawLocationPolygon,
      };
    });
  }

  void _zoomBy(double delta) {
    final nextZoom = (_currentZoom + delta).clamp(12.0, 20.0);
    _mapController.move(_currentCenter, nextZoom);
  }

  void _fitPoints(List<LatLng> points) {
    if (points.length < 2) {
      if (points.isNotEmpty) _mapController.move(points.first, 18.0);
      return;
    }
    _mapController.fitCamera(
      CameraFit.coordinates(
        coordinates: points,
        padding: const EdgeInsets.all(56),
        maxZoom: 19.0,
      ),
    );
  }

  void _fitFarmToView() {
    final boundary = widget.store.farm?.boundary ?? const [];
    if (boundary.length >= 3) {
      _fitPoints(boundary.map((g) => LatLng(g.latitude, g.longitude)).toList());
    } else {
      _mapController.move(_initialCenter(), 17.2);
    }
  }

  LocationNode? _detectParentForPoint(LocationKind kind, LatLng point) {
    final parentKinds = switch (kind) {
      LocationKind.zone => const <LocationKind>[],
      LocationKind.subZone => const [LocationKind.zone],
      LocationKind.bed => const [LocationKind.subZone, LocationKind.zone],
      LocationKind.tree => const [
          LocationKind.bed,
          LocationKind.subZone,
          LocationKind.zone,
        ],
      LocationKind.structure => const [LocationKind.subZone, LocationKind.zone],
      LocationKind.line => const [LocationKind.subZone, LocationKind.zone],
    };

    for (final pKind in parentKinds) {
      for (final loc in widget.store.locations) {
        if (loc.kind != pKind || loc.boundary.length < 3) continue;
        final poly =
            loc.boundary.map((g) => LatLng(g.latitude, g.longitude)).toList();
        if (GisGeometry.containsPoint(poly, point)) {
          return loc;
        }
      }
    }
    return null;
  }

  Future<void> _finishDrawing() async {
    if (_mode == _MapInteractionMode.drawFarmBoundary) {
      if (_draftPoints.length < 3) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Tap at least 3 corners to outline your farm.'),
          ),
        );
        return;
      }
      final areaSqM = GisGeometry.polygonAreaSqMeters(_draftPoints);
      final acres = GisGeometry.sqMetersToAcres(areaSqM);
      final center = GisGeometry.centroid(_draftPoints);
      final boundary = _draftPoints
          .map((p) => GeoPoint(latitude: p.latitude, longitude: p.longitude))
          .toList();

      if (_editingExistingFarmBoundary && widget.store.farm != null) {
        await widget.store.updateFarmBoundary(
          center: GeoPoint(latitude: center.latitude, longitude: center.longitude),
          boundary: boundary,
          totalAreaAcres: double.parse(acres.toStringAsFixed(2)),
        );
        setState(() {
          _draftPoints.clear();
          _editingExistingFarmBoundary = false;
          _mode = _MapInteractionMode.browse;
        });
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'Updated farm boundary (${areaSqM.toStringAsFixed(0)} m² / ${acres.toStringAsFixed(2)} ac).',
              ),
            ),
          );
        }
        return;
      }

      await widget.store.setupNewFarm(
        name: _pendingFarmName.isEmpty ? 'My Organic Farm' : _pendingFarmName,
        center: GeoPoint(latitude: center.latitude, longitude: center.longitude),
        boundary: boundary,
        totalAreaAcres: double.parse(acres.toStringAsFixed(2)),
      );

      setState(() {
        _draftPoints.clear();
        _mode = _MapInteractionMode.browse;
      });

      if (!mounted) return;
      final addPlotsNow = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Farm "${widget.store.farm?.name}" Saved!'),
          content: Text(
            'Boundary saved (${areaSqM.toStringAsFixed(0)} m² / ${acres.toStringAsFixed(2)} acres).\n\n'
            'Next step: Draw your Zones inside the farm on the map.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Later'),
            ),
            FilledButton.icon(
              onPressed: () => Navigator.pop(ctx, true),
              icon: const Icon(Icons.grid_view_rounded),
              label: const Text('Add First Zone'),
            ),
          ],
        ),
      );

      if (addPlotsNow == true && mounted) {
        _startDrawingLocation(LocationKind.zone);
      } else {
        setState(() => _inOnboardingFlow = false);
      }
      return;
    }

    if (_mode == _MapInteractionMode.drawLocationPolygon) {
      if (_draftPoints.length < 3) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Tap at least 3 points to outline this ${_drawLocationKind.displayName}.',
            ),
          ),
        );
        return;
      }
      if (_editingStructure != null) {
        final editing = _editingStructure!;
        final areaSqM = GisGeometry.polygonAreaSqMeters(_draftPoints);
        final centroid = GisGeometry.centroid(_draftPoints);
        await widget.store.updateStructure(
          editing.copyWith(
            areaSqMeters: areaSqM,
            geometry: StructureGeometry(
              type: GisGeometryType.polygon,
              point: GeoPoint(
                latitude: centroid.latitude,
                longitude: centroid.longitude,
              ),
              coordinates: _draftPoints
                  .map(
                    (p) => GeoPoint(latitude: p.latitude, longitude: p.longitude),
                  )
                  .toList(),
            ),
          ),
        );
        setState(() {
          _draftPoints.clear();
          _undoStack.clear();
          _editingStructure = null;
          _mode = _MapInteractionMode.browse;
        });
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Updated structure "${editing.name}".')),
          );
        }
        return;
      }
      if (_editingLocation != null) {
        final editing = _editingLocation!;
        final areaSqM = GisGeometry.polygonAreaSqMeters(_draftPoints);
        final centroid = GisGeometry.centroid(_draftPoints);
        await widget.store.updateLocation(
          editing.copyWith(
            areaSqMeters: areaSqM,
            geoPoint: GeoPoint(
              latitude: centroid.latitude,
              longitude: centroid.longitude,
            ),
            boundary: _draftPoints
                .map((p) => GeoPoint(latitude: p.latitude, longitude: p.longitude))
                .toList(),
          ),
        );
        setState(() {
          _draftPoints.clear();
          _editingLocation = null;
          _mode = _MapInteractionMode.browse;
        });
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Updated "${editing.name}" boundary.')),
          );
        }
        return;
      }
      await _promptAndSaveDrawnLocation(
        geometryType: GisGeometryType.polygon,
      );
      return;
    }

    if (_mode == _MapInteractionMode.drawLocationPolyline) {
      if (_draftPoints.length < 2) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Tap at least 2 points to draw a Polyline.'),
          ),
        );
        return;
      }
      if (_editingStructure != null) {
        final editing = _editingStructure!;
        final center = GisGeometry.centroid(_draftPoints);
        final lenM = GisGeometry.polylineLengthMeters(_draftPoints);
        await widget.store.updateStructure(
          editing.copyWith(
            lengthMeters: lenM,
            geometry: StructureGeometry(
              type: GisGeometryType.polyline,
              point: GeoPoint(
                latitude: center.latitude,
                longitude: center.longitude,
              ),
              coordinates: _draftPoints
                  .map(
                    (p) => GeoPoint(latitude: p.latitude, longitude: p.longitude),
                  )
                  .toList(),
            ),
          ),
        );
        setState(() {
          _draftPoints.clear();
          _undoStack.clear();
          _editingStructure = null;
          _mode = _MapInteractionMode.browse;
        });
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Updated structure "${editing.name}".')),
          );
        }
        return;
      }
      if (_editingLocation != null) {
        final editing = _editingLocation!;
        final center = GisGeometry.centroid(_draftPoints);
        await widget.store.updateLocation(
          editing.copyWith(
            geometryType: GisGeometryType.polyline,
            geoPoint: GeoPoint(
              latitude: center.latitude,
              longitude: center.longitude,
            ),
            boundary: _draftPoints
                .map((p) => GeoPoint(latitude: p.latitude, longitude: p.longitude))
                .toList(),
          ),
        );
        setState(() {
          _draftPoints.clear();
          _undoStack.clear();
          _editingLocation = null;
          _mode = _MapInteractionMode.browse;
        });
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Updated polyline "${editing.name}".')),
          );
        }
        return;
      }
      await _promptAndSaveDrawnLocation(
        geometryType: GisGeometryType.polyline,
      );
    }
  }

  Future<void> _promptAndSaveDrawnLocation({
    required GisGeometryType geometryType,
    LatLng? singlePoint,
  }) async {
    final isPolygon = geometryType == GisGeometryType.polygon;
    final isPolyline = geometryType == GisGeometryType.polyline;
    final centroid = (isPolygon || isPolyline)
        ? GisGeometry.centroid(_draftPoints)
        : (singlePoint ?? _initialCenter());
    final areaSqM =
        isPolygon ? GisGeometry.polygonAreaSqMeters(_draftPoints) : null;
    final lengthM =
        isPolyline ? GisGeometry.polylineLengthMeters(_draftPoints) : null;

    final autoParent =
        _drawParentLocation ?? _detectParentForPoint(_drawLocationKind, centroid);
    final candidateParents = widget.store.locations
        .where((l) => l.kind.allowedChildKinds.contains(_drawLocationKind))
        .toList();

    LocationNode? selectedParent =
        candidateParents.any((c) => c.id == autoParent?.id) ? autoParent : null;

    final nameCtrl = TextEditingController();
    final codeCtrl = TextEditingController();
    final cropCtrl = TextEditingController();
    final structureType = _activeStructureType;
    final customFieldCtrls = <String, TextEditingController>{
      if (structureType != null)
        for (final entry in structureType.defaultFieldValues.entries)
          entry.key: TextEditingController(text: entry.value.toString()),
    };

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(
            structureType != null
                ? 'Save ${structureType.name}'
                : 'Save ${_drawLocationKind.displayName}',
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (areaSqM != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Text(
                      'Measured Area: ${areaSqM.toStringAsFixed(0)} m² (${GisGeometry.sqMetersToAcres(areaSqM).toStringAsFixed(2)} acres)',
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                        color: FarmTheme.forestGreen,
                      ),
                    ),
                  ),
                if (lengthM != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Text(
                      'Measured Length: ${lengthM.toStringAsFixed(1)} m',
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        color: Colors.blue.shade700,
                      ),
                    ),
                  ),
                TextField(
                  controller: nameCtrl,
                  autofocus: true,
                  decoration: InputDecoration(
                    labelText: '${_drawLocationKind.displayName} Name *',
                    hintText: switch (_drawLocationKind) {
                      LocationKind.zone => 'e.g. North Orchard Zone',
                      LocationKind.subZone => 'e.g. Mango Sub-Zone A',
                      LocationKind.bed => 'e.g. Tomato Bed 1',
                      LocationKind.tree => 'e.g. Alphonso Mango #1',
                      LocationKind.structure => 'e.g. Compost Shed',
                      LocationKind.line => 'e.g. Main Drip Pipeline / North Path',
                    },
                    border: const OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: codeCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Code / Tag (optional)',
                    border: OutlineInputBorder(),
                  ),
                ),
                if (candidateParents.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  DropdownButtonFormField<LocationNode?>(
                    initialValue: selectedParent,
                    decoration: const InputDecoration(
                      labelText: 'Parent Location',
                      border: OutlineInputBorder(),
                    ),
                    items: [
                      const DropdownMenuItem<LocationNode?>(
                        value: null,
                        child: Text('Top-level (Farm)'),
                      ),
                      ...candidateParents.map(
                        (p) => DropdownMenuItem<LocationNode?>(
                          value: p,
                          child: Text('${p.kind.displayName}: ${p.name}'),
                        ),
                      ),
                    ],
                    onChanged: (v) => setDialogState(() => selectedParent = v),
                  ),
                ],
                const SizedBox(height: 10),
                TextField(
                  controller: cropCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Crop / Tree Species (optional)',
                    border: OutlineInputBorder(),
                  ),
                ),
                for (final entry in customFieldCtrls.entries) ...[
                  const SizedBox(height: 10),
                  TextField(
                    controller: entry.value,
                    decoration: InputDecoration(
                      labelText: '${entry.key} (template field)',
                      border: const OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text('Save ${_drawLocationKind.displayName}'),
            ),
          ],
        ),
      ),
    );

    if (saved == true && nameCtrl.text.trim().isNotEmpty) {
      if (structureType != null) {
        final fieldValues = <String, dynamic>{};
        for (final entry in customFieldCtrls.entries) {
          final raw = entry.value.text.trim();
          final defaultVal = structureType.defaultFieldValues[entry.key];
          if (raw.isNotEmpty && raw != defaultVal?.toString()) {
            fieldValues[entry.key] = num.tryParse(raw) ?? raw;
          }
        }
        await widget.store.createStructure(
          typeId: structureType.typeId,
          name: nameCtrl.text.trim(),
          code: codeCtrl.text.trim(),
          zoneId: selectedParent?.kind == LocationKind.zone
              ? selectedParent?.id
              : selectedParent?.zoneId,
          subZoneId: selectedParent?.kind == LocationKind.subZone
              ? selectedParent?.id
              : selectedParent?.subZoneId,
          geometry: StructureGeometry(
            type: geometryType,
            point: GeoPoint(
              latitude: centroid.latitude,
              longitude: centroid.longitude,
            ),
            coordinates: (isPolygon || isPolyline)
                ? _draftPoints
                    .map(
                      (p) =>
                          GeoPoint(latitude: p.latitude, longitude: p.longitude),
                    )
                    .toList()
                : const [],
          ),
          areaSqMeters: areaSqM,
          lengthMeters: lengthM,
          fieldValues: fieldValues,
        );
        setState(() {
          _draftPoints.clear();
          _activeStructureType = null;
          _mode = _MapInteractionMode.browse;
        });
        return;
      }

      final created = await widget.store.createLocation(
        kind: _drawLocationKind,
        name: nameCtrl.text.trim(),
        code: codeCtrl.text.trim(),
        parent: selectedParent,
        speciesOrCrop: cropCtrl.text.trim(),
        areaSqMeters: areaSqM,
        geometryType: geometryType,
        geoPoint:
            GeoPoint(latitude: centroid.latitude, longitude: centroid.longitude),
        boundary: (isPolygon || isPolyline)
            ? _draftPoints
                .map((p) => GeoPoint(latitude: p.latitude, longitude: p.longitude))
                .toList()
            : const [],
      );

      setState(() {
        _draftPoints.clear();
        _activeStructureType = null;
        _mode = _MapInteractionMode.browse;
      });

      if (_inOnboardingFlow &&
          _drawLocationKind == LocationKind.zone &&
          mounted) {
        final addAnother = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text('Zone "${created.name}" Added'),
            content: const Text(
              'Would you like to draw another Zone on the map?',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Done for Now'),
              ),
              FilledButton.icon(
                onPressed: () => Navigator.pop(ctx, true),
                icon: const Icon(Icons.add_rounded),
                label: const Text('Draw Another Zone'),
              ),
            ],
          ),
        );
        if (addAnother == true && mounted) {
          _startDrawingLocation(LocationKind.zone);
        } else if (mounted) {
          setState(() => _inOnboardingFlow = false);
        }
      }
    }
  }

  // =========================================================================
  // Map Layers (Polygons, Draft Polygon, Markers, Live Trackers)
  // =========================================================================

  List<Polygon> _buildPolygons() {
    final polygons = <Polygon>[];
    final farm = widget.store.farm;

    if (farm != null && farm.boundary.length >= 3) {
      final isSelected = _selectedDoc is Farm && (_selectedDoc as Farm).id == farm.id;
      polygons.add(
        Polygon(
          points: farm.boundary
              .map((p) => LatLng(p.latitude, p.longitude))
              .toList(),
          color: (isSelected ? FarmTheme.harvestGold : FarmTheme.forestGreen)
              .withValues(alpha: isSelected ? 0.14 : 0.06),
          borderColor:
              isSelected ? FarmTheme.harvestGold : FarmTheme.forestGreen,
          borderStrokeWidth: isSelected ? 4.0 : 2.5,
          label: farm.name,
          labelStyle: const TextStyle(
            color: FarmTheme.forestGreen,
            fontWeight: FontWeight.bold,
            fontSize: 12,
          ),
        ),
      );
    }

    for (final loc in widget.store.locations) {
      if (loc.geometryType != GisGeometryType.polygon ||
          loc.boundary.length < 3) {
        continue;
      }
      if (loc.kind == LocationKind.zone && !_showZones) continue;
      if (loc.kind == LocationKind.subZone && !_showSubZones) continue;
      if (loc.kind == LocationKind.bed && !_showBeds) continue;
      if (loc.kind == LocationKind.structure && !_showImmovableAssets) continue;

      final isSelected = _selectedDoc is LocationNode &&
          (_selectedDoc as LocationNode).id == loc.id;
      final baseColor = FarmTheme.colorForLocation(loc.kind);
      final borderColor = isSelected ? FarmTheme.harvestGold : baseColor;
      polygons.add(
        Polygon(
          points: loc.boundary
              .map((p) => LatLng(p.latitude, p.longitude))
              .toList(),
          color: (isSelected ? FarmTheme.harvestGold : baseColor).withValues(
            alpha: isSelected
                ? 0.34
                : (loc.kind == LocationKind.zone ? 0.14 : 0.22),
          ),
          borderColor: borderColor,
          borderStrokeWidth:
              isSelected ? 4.0 : (loc.kind == LocationKind.zone ? 2.0 : 1.5),
          label: '${loc.code != null ? '[${loc.code}] ' : ''}${loc.name}',
          labelStyle: TextStyle(
            color: isSelected ? Colors.black : baseColor,
            fontWeight: FontWeight.w700,
            fontSize: 11,
          ),
        ),
      );
    }

    // Saved FarmStructure polygons
    if (_showStructures) {
      final catalog = widget.store.structureCatalog;
      for (final s in widget.store.structures) {
        if (s.geometry.type != GisGeometryType.polygon ||
            s.geometry.coordinates.length < 3) {
          continue;
        }
        final isSelected = _selectedDoc is FarmStructure &&
            (_selectedDoc as FarmStructure).id == s.id;
        final typeDef = catalog.typeById(s.typeId);
        final baseColor = Color(typeDef?.colorValue ?? 0xFF7B4B2A);
        polygons.add(
          Polygon(
            points: s.geometry.coordinates
                .map((p) => LatLng(p.latitude, p.longitude))
                .toList(),
            color: (isSelected ? FarmTheme.harvestGold : baseColor)
                .withValues(alpha: isSelected ? 0.36 : 0.26),
            borderColor: isSelected ? FarmTheme.harvestGold : baseColor,
            borderStrokeWidth: isSelected ? 4.0 : 2.0,
            label: s.name,
            labelStyle: TextStyle(
              color: isSelected ? Colors.black : baseColor,
              fontWeight: FontWeight.w700,
              fontSize: 11,
            ),
          ),
        );
      }
    }

    // Live Draft Polygon being drawn by Admin
    if ((_mode == _MapInteractionMode.drawFarmBoundary ||
            _mode == _MapInteractionMode.drawLocationPolygon) &&
        _draftPoints.length >= 3) {
      final color = _mode == _MapInteractionMode.drawFarmBoundary
          ? FarmTheme.forestGreen
          : FarmTheme.colorForLocation(_drawLocationKind);
      polygons.add(
        Polygon(
          points: _draftPoints,
          color: color.withValues(alpha: 0.25),
          borderColor: color,
          borderStrokeWidth: 2.5,
        ),
      );
    }

    return polygons;
  }

  List<Polyline> _buildCoordinateGrid() {
    if (!_showGrid) return const [];
    // Adaptive grid spacing (~50m at high zoom, ~200m when zoomed out) so
    // panning and zooming always have clear visual feedback offline.
    final step = _currentZoom >= 16.5 ? 0.0005 : 0.002;
    final centerLat = _currentCenter.latitude;
    final centerLng = _currentCenter.longitude;
    final baseLat = (centerLat / step).floor() * step;
    final baseLng = (centerLng / step).floor() * step;
    const halfLines = 12;
    final minLat = baseLat - halfLines * step;
    final maxLat = baseLat + halfLines * step;
    final minLng = baseLng - halfLines * step;
    final maxLng = baseLng + halfLines * step;

    final gridColor = FarmTheme.forestGreen.withValues(alpha: 0.14);
    final lines = <Polyline>[];
    for (var i = -halfLines; i <= halfLines; i++) {
      final lat = baseLat + i * step;
      lines.add(
        Polyline(
          points: [LatLng(lat, minLng), LatLng(lat, maxLng)],
          color: gridColor,
          strokeWidth: 1.0,
        ),
      );
      final lng = baseLng + i * step;
      lines.add(
        Polyline(
          points: [LatLng(minLat, lng), LatLng(maxLat, lng)],
          color: gridColor,
          strokeWidth: 1.0,
        ),
      );
    }
    return lines;
  }

  List<Polyline> _buildSavedPolylines() {
    if (!_showLines) return const [];
    final polylines = <Polyline>[];
    for (final loc in widget.store.locations) {
      if (loc.geometryType != GisGeometryType.polyline ||
          loc.boundary.length < 2) {
        continue;
      }
      final isSelected = _selectedDoc is LocationNode &&
          (_selectedDoc as LocationNode).id == loc.id;
      final baseColor = FarmTheme.colorForLocation(loc.kind);
      polylines.add(
        Polyline(
          points:
              loc.boundary.map((g) => LatLng(g.latitude, g.longitude)).toList(),
          color: isSelected ? FarmTheme.harvestGold : baseColor,
          strokeWidth: isSelected ? 5.0 : 3.5,
        ),
      );
    }
    if (_showStructures) {
      final catalog = widget.store.structureCatalog;
      for (final s in widget.store.structures) {
        if (s.geometry.type != GisGeometryType.polyline ||
            s.geometry.coordinates.length < 2) {
          continue;
        }
        final isSelected = _selectedDoc is FarmStructure &&
            (_selectedDoc as FarmStructure).id == s.id;
        final typeDef = catalog.typeById(s.typeId);
        final baseColor = Color(typeDef?.colorValue ?? 0xFF2E7D32);
        polylines.add(
          Polyline(
            points: s.geometry.coordinates
                .map((g) => LatLng(g.latitude, g.longitude))
                .toList(),
            color: isSelected ? FarmTheme.harvestGold : baseColor,
            strokeWidth: isSelected ? 5.0 : 3.5,
          ),
        );
      }
    }
    return polylines;
  }

  List<Polyline> _buildDraftPolylines() {
    if ((_mode == _MapInteractionMode.drawFarmBoundary ||
            _mode == _MapInteractionMode.drawLocationPolygon ||
            _mode == _MapInteractionMode.drawLocationPolyline) &&
        _draftPoints.length >= 2) {
      return [
        Polyline(
          points: _draftPoints,
          color: _mode == _MapInteractionMode.drawLocationPolyline
              ? Colors.blue.shade700
              : FarmTheme.harvestGold,
          strokeWidth: 3.0,
        ),
      ];
    }
    return const [];
  }

  IconData _trackingSourceIcon(TrackingSource source) => switch (source) {
        TrackingSource.gps => Icons.gps_fixed_rounded,
        TrackingSource.camera => Icons.videocam_rounded,
        TrackingSource.beacon => Icons.wifi_tethering_rounded,
        TrackingSource.manual => Icons.push_pin_rounded,
      };

  List<Marker> _buildMarkers() {
    final markers = <Marker>[];

    // Advanced Polygon & Polyline Vertex Editor handles:
    // 1. Midpoint "+" insertion handles along every edge when in Add mode
    // 2. Numbered vertex handles enforcing strict geometry invariants:
    //    - Polygon: >= 3 vertices AND non-intersecting (`turf.kinks` empty)
    //    - Polyline: >= 2 vertices
    if (_mode == _MapInteractionMode.drawFarmBoundary ||
        _mode == _MapInteractionMode.drawLocationPolygon ||
        _mode == _MapInteractionMode.drawLocationPolyline) {
      final isPolylineMode = _mode == _MapInteractionMode.drawLocationPolyline;
      if (_vertexTool == _VertexEditTool.add && _draftPoints.length >= 2) {
        final edgeCount = (!isPolylineMode && _draftPoints.length >= 3)
            ? _draftPoints.length
            : _draftPoints.length - 1;
        for (var i = 0; i < edgeCount; i++) {
          final a = _draftPoints[i];
          final b = _draftPoints[(i + 1) % _draftPoints.length];
          final mid = LatLng(
            (a.latitude + b.latitude) / 2.0,
            (a.longitude + b.longitude) / 2.0,
          );
          final insertIdx = i + 1;
          markers.add(
            Marker(
              point: mid,
              width: 22,
              height: 22,
              child: Tooltip(
                message: 'Insert vertex on segment ${i + 1}',
                child: GestureDetector(
                  onTap: () {
                    _pushUndoSnapshot();
                    setState(() {
                      _draftPoints.insert(insertIdx, mid);
                      _selectedVertexIndex = insertIdx;
                      _vertexTool = _VertexEditTool.move;
                    });
                  },
                  child: Container(
                    decoration: BoxDecoration(
                      color: Colors.white,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: FarmTheme.forestGreen,
                        width: 1.8,
                      ),
                    ),
                    child: const Icon(
                      Icons.add_rounded,
                      size: 14,
                      color: FarmTheme.forestGreen,
                    ),
                  ),
                ),
              ),
            ),
          );
        }
      }

      for (var i = 0; i < _draftPoints.length; i++) {
        final idx = i;
        final isSelectedVertex = _selectedVertexIndex == idx;
        final bgColor = _vertexTool == _VertexEditTool.deletePoint
            ? Colors.red.shade700
            : (isSelectedVertex ? Colors.lightBlue.shade700 : FarmTheme.harvestGold);
        markers.add(
          Marker(
            point: _draftPoints[i],
            width: isSelectedVertex ? 34 : 28,
            height: isSelectedVertex ? 34 : 28,
            child: Tooltip(
              message: switch (_vertexTool) {
                _VertexEditTool.add =>
                  'Vertex ${i + 1} (switch to Move or Delete Pt to edit)',
                _VertexEditTool.move => isSelectedVertex
                    ? 'Vertex ${i + 1} selected — tap new position on map'
                    : 'Click to select Vertex ${i + 1} to move',
                _VertexEditTool.deletePoint => 'Click to delete Vertex ${i + 1}',
              },
              child: GestureDetector(
                onTap: () {
                  if (_vertexTool == _VertexEditTool.deletePoint) {
                    final minPts = isPolylineMode ? 2 : 3;
                    if (_draftPoints.length <= minPts) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            isPolylineMode
                                ? 'A polyline must keep at least 2 points.'
                                : 'A polygon must keep at least 3 points.',
                          ),
                        ),
                      );
                      return;
                    }
                    final candidate = List<LatLng>.from(_draftPoints)
                      ..removeAt(idx);
                    if (!isPolylineMode &&
                        !GisGeometry.isSimplePolygon(candidate)) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text(
                            'Cannot delete this point — remaining polygon lines would intersect.',
                          ),
                        ),
                      );
                      return;
                    }
                    _pushUndoSnapshot();
                    setState(() {
                      _draftPoints.removeAt(idx);
                      _selectedVertexIndex = null;
                    });
                  } else {
                    setState(() {
                      _vertexTool = _VertexEditTool.move;
                      _selectedVertexIndex = idx;
                    });
                  }
                },
                child: Container(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: bgColor,
                    border: Border.all(
                      color: Colors.white,
                      width: isSelectedVertex ? 3 : 2,
                    ),
                    boxShadow: const [
                      BoxShadow(blurRadius: 4, color: Colors.black38),
                    ],
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    '${i + 1}',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      }
    }

    for (final loc in widget.store.locations) {
      if (loc.kind == LocationKind.bed && !_showBeds) continue;
      if (loc.kind == LocationKind.tree && !_showTrees) continue;
      if (loc.kind == LocationKind.structure && !_showImmovableAssets) continue;
      if (loc.kind != LocationKind.bed &&
          loc.kind != LocationKind.tree &&
          loc.kind != LocationKind.structure) {
        continue;
      }
      final pt = loc.effectiveCenter;
      if (pt == null) continue;
      final color = FarmTheme.colorForLocation(loc.kind);
      final isSelected = _selectedDoc is LocationNode &&
          (_selectedDoc as LocationNode).id == loc.id;
      markers.add(
        Marker(
          point: LatLng(pt.latitude, pt.longitude),
          width: isSelected ? 44 : 34,
          height: isSelected ? 44 : 34,
          child: Tooltip(
            message: '${loc.kind.displayName}: ${loc.name}',
            child: GestureDetector(
              onTap: () => _selectDocument(loc, focusMap: false),
              onSecondaryTapUp: (d) =>
                  _showContextMenuForDoc(d.globalPosition, loc),
              child: Container(
                decoration: isSelected
                    ? BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: FarmTheme.harvestGold,
                          width: 3.5,
                        ),
                      )
                    : null,
                child: CircleAvatar(
                  backgroundColor: color,
                  child: Icon(
                    FarmTheme.iconForLocation(loc.kind),
                    color: Colors.white,
                    size: 17,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    // Saved Point FarmStructure markers
    if (_showStructures) {
      final catalog = widget.store.structureCatalog;
      for (final s in widget.store.structures) {
        if (s.geometry.type != GisGeometryType.point) continue;
        final pt = s.geometry.effectiveCenter;
        if (pt == null) continue;
        final isSelected = _selectedDoc is FarmStructure &&
            (_selectedDoc as FarmStructure).id == s.id;
        final typeDef = catalog.typeById(s.typeId);
        final color = Color(typeDef?.colorValue ?? 0xFF7B4B2A);
        markers.add(
          Marker(
            point: LatLng(pt.latitude, pt.longitude),
            width: isSelected ? 44 : 34,
            height: isSelected ? 44 : 34,
            child: Tooltip(
              message: '${typeDef?.name ?? s.typeId}: ${s.name}',
              child: GestureDetector(
                onTap: () => _selectDocument(s, focusMap: false),
                onSecondaryTapUp: (d) =>
                    _showContextMenuForDoc(d.globalPosition, s),
                child: Container(
                  decoration: isSelected
                      ? BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: FarmTheme.harvestGold,
                            width: 3.5,
                          ),
                        )
                      : null,
                  child: CircleAvatar(
                    backgroundColor: color,
                    child: const Icon(
                      Icons.house_siding_rounded,
                      color: Colors.white,
                      size: 17,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      }
    }

    for (final asset in widget.store.assets) {
      if (asset.isImmovable && !_showImmovableAssets) continue;
      if (asset.isMovable && !_showMovableAssets) continue;
      final pt = asset.placement.geoPoint ??
          widget.store
              .locationById(asset.placement.locationNodeId)
              ?.effectiveCenter;
      if (pt == null) continue;
      final isSelected = _selectedDoc is FarmAsset &&
          (_selectedDoc as FarmAsset).id == asset.id;
      final isAssignedToMe = !widget.store.isAdmin &&
          widget.store.assignedAssetsForActiveActor.any((a) => a.id == asset.id);
      final borderColor = isSelected
          ? FarmTheme.harvestGold
          : (isAssignedToMe
              ? Colors.lightBlue.shade700
              : (asset.isImmovable
                  ? FarmTheme.warmSoil
                  : Colors.blueGrey.shade700));
      markers.add(
        Marker(
          point: LatLng(pt.latitude, pt.longitude),
          width: isSelected ? 46 : 38,
          height: isSelected ? 46 : 38,
          child: Tooltip(
            message:
                '${asset.name} (${asset.mobility.displayName} • ${asset.category.displayName})',
            child: GestureDetector(
              onTap: () => _selectDocument(asset, focusMap: false),
              onSecondaryTapUp: (d) =>
                  _showContextMenuForDoc(d.globalPosition, asset),
              child: Container(
                decoration: BoxDecoration(
                  color: Colors.white,
                  shape: asset.isImmovable
                      ? BoxShape.rectangle
                      : BoxShape.circle,
                  borderRadius:
                      asset.isImmovable ? BorderRadius.circular(10) : null,
                  border: Border.all(
                    color: borderColor,
                    width: isSelected ? 3.5 : 2.2,
                  ),
                  boxShadow: [
                    BoxShadow(
                      blurRadius: isSelected ? 8 : 4,
                      color: isSelected
                          ? FarmTheme.harvestGold.withValues(alpha: 0.6)
                          : Colors.black26,
                    ),
                  ],
                ),
                child: Icon(
                  FarmTheme.iconForAsset(asset.category),
                  color: asset.isImmovable
                      ? FarmTheme.warmSoil
                      : Colors.blueGrey.shade700,
                  size: isSelected ? 22 : 19,
                ),
              ),
            ),
          ),
        ),
      );
    }

    if (_showLiveTracking) {
      for (final ping in widget.store.telemetryPings) {
        final badgeColor = ping.actorType != null
            ? FarmTheme.colorForActor(ping.actorType!)
            : Colors.purple.shade700;
        final mainIcon = ping.actorType != null
            ? FarmTheme.iconForActor(ping.actorType!)
            : Icons.track_changes_rounded;

        markers.add(
          Marker(
            point: LatLng(ping.geoPoint.latitude, ping.geoPoint.longitude),
            width: 52,
            height: 52,
            child: Tooltip(
              message:
                  'LIVE: ${ping.label} via ${ping.source.displayName}${ping.sourceDeviceId != null ? ' (${ping.sourceDeviceId})' : ''}',
              child: GestureDetector(
                onTap: () => _selectDocument(ping, focusMap: false),
                onSecondaryTapUp: (d) =>
                    _showContextMenuForDoc(d.globalPosition, ping),
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    Container(
                      width: 42,
                      height: 42,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: badgeColor.withValues(alpha: 0.22),
                        border: Border.all(color: badgeColor, width: 2),
                      ),
                      child: Icon(mainIcon, color: badgeColor, size: 20),
                    ),
                    Positioned(
                      right: 2,
                      bottom: 2,
                      child: CircleAvatar(
                        radius: 9,
                        backgroundColor: Colors.white,
                        child: Icon(
                          _trackingSourceIcon(ping.source),
                          size: 12,
                          color: badgeColor,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      }
    }

    return markers;
  }

  // =========================================================================
  // Tap Handling & Inspector Sheets
  // =========================================================================

  Object? _hitTestPolygonAt(LatLng point) {
    // 0. Check saved FarmStructures (Polylines within 12m, then Polygons)
    if (_showStructures) {
      FarmStructure? bestLineStruct;
      double bestDist = 12.0;
      for (final s in widget.store.structures) {
        if (s.geometry.type == GisGeometryType.polyline &&
            s.geometry.coordinates.length >= 2) {
          final pts = s.geometry.coordinates
              .map((g) => LatLng(g.latitude, g.longitude))
              .toList();
          final d = GisGeometry.distanceToPolylineMeters(point, pts);
          if (d < bestDist) {
            bestDist = d;
            bestLineStruct = s;
          }
        }
      }
      if (bestLineStruct != null) return bestLineStruct;

      for (final s in widget.store.structures) {
        if (s.geometry.type == GisGeometryType.polygon &&
            s.geometry.coordinates.length >= 3) {
          final poly = s.geometry.coordinates
              .map((g) => LatLng(g.latitude, g.longitude))
              .toList();
          if (GisGeometry.containsPoint(poly, point)) return s;
        }
      }
    }

    // 1. Check saved Polylines first (closest within 12 meters)
    if (_showLines) {
      LocationNode? bestLine;
      double bestDist = 12.0;
      for (final loc in widget.store.locations) {
        if (loc.geometryType != GisGeometryType.polyline ||
            loc.boundary.length < 2) {
          continue;
        }
        final pts =
            loc.boundary.map((g) => LatLng(g.latitude, g.longitude)).toList();
        final d = GisGeometry.distanceToPolylineMeters(point, pts);
        if (d < bestDist) {
          bestDist = d;
          bestLine = loc;
        }
      }
      if (bestLine != null) return bestLine;
    }

    // 2. Check Polygons from innermost to outermost
    final priorityOrder = [
      if (_showBeds) LocationKind.bed,
      if (_showImmovableAssets) LocationKind.structure,
      if (_showSubZones) LocationKind.subZone,
      if (_showZones) LocationKind.zone,
    ];
    for (final kind in priorityOrder) {
      for (final loc in widget.store.locations) {
        if (loc.kind != kind ||
            loc.geometryType != GisGeometryType.polygon ||
            loc.boundary.length < 3) {
          continue;
        }
        final poly =
            loc.boundary.map((g) => LatLng(g.latitude, g.longitude)).toList();
        if (GisGeometry.containsPoint(poly, point)) {
          return loc;
        }
      }
    }
    final farm = widget.store.farm;
    if (farm != null && farm.boundary.length >= 3) {
      final farmPoly =
          farm.boundary.map((g) => LatLng(g.latitude, g.longitude)).toList();
      if (GisGeometry.containsPoint(farmPoly, point)) {
        return farm;
      }
    }
    return null;
  }

  Future<void> _handleMapSecondaryTap(
    TapPosition tapPosition,
    LatLng point,
  ) async {
    if (_mode != _MapInteractionMode.browse) return;
    final hit = _hitTestPolygonAt(point);
    if (hit != null) {
      await _showContextMenuForDoc(tapPosition.global, hit);
    }
  }

  Future<bool> _confirmDelete(String label) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Confirm Delete'),
        content: Text('Delete "$label"? This will sync across farm devices.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red.shade700),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    return ok == true;
  }

  Future<void> _showContextMenuForDoc(Offset globalPos, Object doc) async {
    final overlay =
        Overlay.of(context).context.findRenderObject() as RenderBox?;
    final size = overlay?.size ?? MediaQuery.sizeOf(context);
    final position = RelativeRect.fromLTRB(
      globalPos.dx,
      globalPos.dy,
      size.width - globalPos.dx,
      size.height - globalPos.dy,
    );

    final items = <PopupMenuEntry<String>>[
      const PopupMenuItem(
        value: 'details',
        child: ListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          leading: Icon(Icons.info_outline_rounded, size: 18),
          title: Text('Details'),
        ),
      ),
    ];

    if (doc is LocationNode) {
      items.add(
        const PopupMenuItem(
          value: 'zoom',
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.zoom_in_map_rounded, size: 18),
            title: Text('Zoom to Shape'),
          ),
        ),
      );
      if (widget.store.isAdmin) {
        items.addAll([
          const PopupMenuItem(
            value: 'edit',
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.edit_location_alt_rounded, size: 18),
              title: Text('Edit Shape'),
            ),
          ),
          const PopupMenuDivider(),
          const PopupMenuItem(
            value: 'delete',
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.delete_outline, size: 18, color: Colors.red),
              title: Text('Delete', style: TextStyle(color: Colors.red)),
            ),
          ),
        ]);
      }
    } else if (doc is FarmAsset) {
      if (widget.store.isAdmin && doc.isImmovable) {
        items.add(
          const PopupMenuItem(
            value: 'reposition',
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.push_pin_rounded, size: 18),
              title: Text('Reposition on Map'),
            ),
          ),
        );
      }
      if (widget.store.isAdmin) {
        items.addAll([
          const PopupMenuDivider(),
          const PopupMenuItem(
            value: 'delete',
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.delete_outline, size: 18, color: Colors.red),
              title: Text('Delete', style: TextStyle(color: Colors.red)),
            ),
          ),
        ]);
      }
    } else if (doc is Farm) {
      items.add(
        const PopupMenuItem(
          value: 'fit_farm',
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.fit_screen_rounded, size: 18),
            title: Text('Fit Farm to View'),
          ),
        ),
      );
    } else if (doc is TelemetryPing) {
      items.add(
        const PopupMenuItem(
          value: 'zoom_ping',
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.my_location_rounded, size: 18),
            title: Text('Center on Tracker'),
          ),
        ),
      );
    }

    final choice = await showMenu<String>(
      context: context,
      position: position,
      items: items,
    );
    if (!mounted || choice == null) return;

    switch (choice) {
      case 'details':
        _selectDocument(doc, focusMap: false);
      case 'zoom':
        if (doc is LocationNode) {
          _viewerActions().onZoomToLocation?.call(doc);
        }
      case 'edit':
        if (doc is LocationNode) {
          _startEditingLocation(doc);
        }
      case 'reposition':
        if (doc is FarmAsset && doc.isImmovable) {
          setState(() {
            _assetToAttach = doc;
            _mode = _MapInteractionMode.attachExistingAsset;
          });
        }
      case 'fit_farm':
        _fitFarmToView();
      case 'zoom_ping':
        if (doc is TelemetryPing) {
          _mapController.move(
            LatLng(doc.geoPoint.latitude, doc.geoPoint.longitude),
            18.5,
          );
        }
      case 'delete':
        if (doc is LocationNode) {
          if (await _confirmDelete(doc.name)) {
            await widget.store.deleteLocation(doc);
            if (mounted &&
                _selectedDoc is LocationNode &&
                (_selectedDoc as LocationNode).id == doc.id) {
              setState(() => _selectedDoc = null);
            }
          }
        } else if (doc is FarmAsset) {
          if (await _confirmDelete(doc.name)) {
            await widget.store.deleteAsset(doc);
            if (mounted &&
                _selectedDoc is FarmAsset &&
                (_selectedDoc as FarmAsset).id == doc.id) {
              setState(() => _selectedDoc = null);
            }
          }
        }
    }
  }

  Future<void> _handleMapTap(LatLng tappedPoint) async {
    switch (_mode) {
      case _MapInteractionMode.browse:
        final hit = _hitTestPolygonAt(tappedPoint);
        if (hit != null) {
          _selectDocument(hit, focusMap: false);
          return;
        }
        if (_selectedDoc != null) {
          setState(() => _selectedDoc = null);
        }
        return;
      case _MapInteractionMode.drawLocationPolyline:
        if (_vertexTool == _VertexEditTool.move) {
          if (_selectedVertexIndex != null &&
              _selectedVertexIndex! < _draftPoints.length) {
            _pushUndoSnapshot();
            setState(() {
              _draftPoints[_selectedVertexIndex!] = tappedPoint;
            });
          } else {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                duration: Duration(seconds: 2),
                content: Text(
                  'Click a numbered vertex first, then click its new position on the map.',
                ),
              ),
            );
          }
        } else if (_vertexTool == _VertexEditTool.add) {
          _pushUndoSnapshot();
          setState(() => _draftPoints.add(tappedPoint));
        }
        return;
      case _MapInteractionMode.drawFarmBoundary:
      case _MapInteractionMode.drawLocationPolygon:
        if (_vertexTool == _VertexEditTool.move) {
          if (_selectedVertexIndex != null &&
              _selectedVertexIndex! < _draftPoints.length) {
            final candidate = List<LatLng>.from(_draftPoints)
              ..[_selectedVertexIndex!] = tappedPoint;
            if (!GisGeometry.isSimplePolygon(candidate)) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  duration: Duration(seconds: 2),
                  content: Text(
                    'Cannot move point there — polygon lines cannot intersect.',
                  ),
                ),
              );
              return;
            }
            _pushUndoSnapshot();
            setState(() {
              _draftPoints[_selectedVertexIndex!] = tappedPoint;
            });
          } else {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                duration: Duration(seconds: 2),
                content: Text(
                  'Click a numbered vertex first, then click its new position on the map.',
                ),
              ),
            );
          }
        } else if (_vertexTool == _VertexEditTool.add) {
          _pushUndoSnapshot();
          final ordered = GisGeometry.insertPointNonIntersecting(
            _draftPoints,
            tappedPoint,
          );
          setState(() {
            _draftPoints
              ..clear()
              ..addAll(ordered);
          });
        }
        return;
      case _MapInteractionMode.dropLocationPoint:
        if (_editingStructure != null) {
          final editing = _editingStructure!;
          await widget.store.updateStructure(
            editing.copyWith(
              geometry: StructureGeometry(
                type: GisGeometryType.point,
                point: GeoPoint(
                  latitude: tappedPoint.latitude,
                  longitude: tappedPoint.longitude,
                ),
              ),
            ),
          );
          setState(() {
            _editingStructure = null;
            _mode = _MapInteractionMode.browse;
          });
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('Moved structure "${editing.name}" on map.')),
            );
          }
          return;
        }
        if (_editingLocation != null) {
          final editing = _editingLocation!;
          await widget.store.updateLocation(
            editing.copyWith(
              geoPoint: GeoPoint(
                latitude: tappedPoint.latitude,
                longitude: tappedPoint.longitude,
              ),
            ),
          );
          setState(() {
            _editingLocation = null;
            _mode = _MapInteractionMode.browse;
          });
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('Moved "${editing.name}" on map.')),
            );
          }
          return;
        }
        await _promptAndSaveDrawnLocation(
          geometryType: GisGeometryType.point,
          singlePoint: tappedPoint,
        );
        return;
      case _MapInteractionMode.attachExistingAsset:
        final asset = _assetToAttach;
        if (asset == null) return;
        setState(() {
          _assetToAttach = null;
          _mode = _MapInteractionMode.browse;
        });
        await widget.store.attachAssetToMap(
          asset,
          GeoPoint(
            latitude: tappedPoint.latitude,
            longitude: tappedPoint.longitude,
          ),
        );
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'Attached "${asset.name}" to ${tappedPoint.latitude.toStringAsFixed(5)}, ${tappedPoint.longitude.toStringAsFixed(5)}',
              ),
            ),
          );
        }
        return;
      case _MapInteractionMode.placeNewAsset:
        setState(() => _mode = _MapInteractionMode.browse);
        await _showPlaceNewAssetDialog(tappedPoint);
        return;
      case _MapInteractionMode.logObservation:
        setState(() => _mode = _MapInteractionMode.browse);
        await _showLogObservationAtPointDialog(tappedPoint);
        return;
    }
  }

  Future<void> _showLogObservationAtPointDialog(LatLng point) async {
    final notesCtrl = TextEditingController();
    var category = ObservationCategory.cropHealth;
    final enclosing = _hitTestPolygonAt(point);
    final locId = enclosing is LocationNode ? enclosing.id : null;
    final structId = enclosing is FarmStructure ? enclosing.id : null;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Log Field Observation on Map'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'GPS: ${point.latitude.toStringAsFixed(5)}, ${point.longitude.toStringAsFixed(5)}'
                  '${enclosing is LocationNode ? ' • ${enclosing.name}' : (enclosing is FarmStructure ? ' • ${enclosing.name}' : '')}',
                  style: Theme.of(ctx).textTheme.bodySmall,
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<ObservationCategory>(
                  initialValue: category,
                  decoration: const InputDecoration(
                    labelText: 'Category',
                    border: OutlineInputBorder(),
                  ),
                  items: ObservationCategory.values
                      .map(
                        (c) => DropdownMenuItem(
                          value: c,
                          child: Text(c.displayName),
                        ),
                      )
                      .toList(),
                  onChanged: (v) {
                    if (v != null) setDialogState(() => category = v);
                  },
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: notesCtrl,
                  maxLines: 3,
                  autofocus: true,
                  decoration: const InputDecoration(
                    labelText: 'Observation *',
                    hintText:
                        'Describe what you see so AI Bots can generate Admin alerts...',
                    border: OutlineInputBorder(),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Save Observation'),
            ),
          ],
        ),
      ),
    );

    if (saved == true && notesCtrl.text.trim().isNotEmpty) {
      await widget.store.logObservation(
        category: category,
        notes: notesCtrl.text.trim(),
        geoPoint: GeoPoint(latitude: point.latitude, longitude: point.longitude),
        locationNodeId: locId,
        structureId: structId,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Observation saved offline — queued for AI Bots & Admin review.',
            ),
          ),
        );
      }
    }
  }

  Future<void> _showCreateAssetDialog({LatLng? presetPoint}) async {
    if (widget.store.farm == null) {
      _showFirstTimeFarmSetupDialog();
      return;
    }
    final nameCtrl = TextEditingController();
    final labelCtrl = TextEditingController();
    final qtyCtrl = TextEditingController();
    final unitCtrl = TextEditingController();
    var category = AssetCategory.infrastructure;
    var mobility = AssetMobility.immovable;
    LocationNode? selectedLocation;

    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Create Farm Asset'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (presetPoint != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Text(
                      'Map GPS: ${presetPoint.latitude.toStringAsFixed(5)}, ${presetPoint.longitude.toStringAsFixed(5)}',
                      style: Theme.of(ctx).textTheme.bodySmall,
                    ),
                  ),
                SegmentedButton<AssetMobility>(
                  segments: const [
                    ButtonSegment(
                      value: AssetMobility.immovable,
                      icon: Icon(Icons.push_pin_rounded),
                      label: Text('Immovable'),
                    ),
                    ButtonSegment(
                      value: AssetMobility.movable,
                      icon: Icon(Icons.directions_run_rounded),
                      label: Text('Movable'),
                    ),
                  ],
                  selected: {mobility},
                  onSelectionChanged: (sel) =>
                      setDialogState(() => mobility = sel.first),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: nameCtrl,
                  autofocus: true,
                  decoration: const InputDecoration(
                    labelText: 'Asset Name *',
                    hintText: 'e.g. Borewell Pump House / Mini-Tiller',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<AssetCategory>(
                  initialValue: category,
                  decoration: const InputDecoration(
                    labelText: 'Category',
                    border: OutlineInputBorder(),
                  ),
                  items: AssetCategory.values
                      .map(
                        (c) => DropdownMenuItem(
                          value: c,
                          child: Text(c.displayName),
                        ),
                      )
                      .toList(),
                  onChanged: (v) {
                    if (v != null) {
                      setDialogState(() {
                        category = v;
                        mobility = AssetMobility.defaultForCategory(v);
                      });
                    }
                  },
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<LocationNode?>(
                  initialValue: selectedLocation,
                  decoration: const InputDecoration(
                    labelText: 'Zone / Sub-Zone / Bed (optional)',
                    border: OutlineInputBorder(),
                  ),
                  items: [
                    const DropdownMenuItem<LocationNode?>(
                      value: null,
                      child: Text('None / Free Field'),
                    ),
                    ...widget.store.locations.map(
                      (l) => DropdownMenuItem<LocationNode?>(
                        value: l,
                        child: Text('${l.kind.displayName}: ${l.name}'),
                      ),
                    ),
                  ],
                  onChanged: (v) => setDialogState(() => selectedLocation = v),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: qtyCtrl,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                          labelText: 'Qty (opt)',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: unitCtrl,
                        decoration: const InputDecoration(
                          labelText: 'Unit (kg, L)',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: labelCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Field Label (optional)',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'cancel'),
              child: const Text('Cancel'),
            ),
            if (mobility == AssetMobility.immovable && presetPoint == null)
              OutlinedButton.icon(
                onPressed: () => Navigator.pop(ctx, 'save_and_pin'),
                icon: const Icon(Icons.push_pin_rounded, size: 16),
                label: const Text('Save & Pin on Map'),
              ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, 'save'),
              child: const Text('Save Asset'),
            ),
          ],
        ),
      ),
    );

    if ((action == 'save' || action == 'save_and_pin') &&
        nameCtrl.text.trim().isNotEmpty) {
      final created = await widget.store.createAsset(
        name: nameCtrl.text.trim(),
        category: category,
        mobility: mobility,
        quantity: double.tryParse(qtyCtrl.text.trim()),
        unit: unitCtrl.text.trim(),
        placement: AssetPlacement(
          locationNodeId: selectedLocation?.id,
          zoneId: selectedLocation?.kind == LocationKind.zone
              ? selectedLocation?.id
              : selectedLocation?.zoneId,
          subZoneId: selectedLocation?.kind == LocationKind.subZone
              ? selectedLocation?.id
              : selectedLocation?.subZoneId,
          geoPoint: presetPoint != null
              ? GeoPoint(
                  latitude: presetPoint.latitude,
                  longitude: presetPoint.longitude,
                )
              : selectedLocation?.effectiveCenter,
          fieldLabel:
              labelCtrl.text.trim().isEmpty ? null : labelCtrl.text.trim(),
        ),
      );
      if (action == 'save_and_pin' && created.isImmovable && mounted) {
        setState(() {
          _assetToAttach = created;
          _mode = _MapInteractionMode.attachExistingAsset;
        });
      }
    }
  }

  Future<void> _showPlaceNewAssetDialog(LatLng tappedPoint) =>
      _showCreateAssetDialog(presetPoint: tappedPoint);

  Future<void> _pickExistingAssetToAttach() async {
    final immovables = widget.store.immovableAssets;
    if (immovables.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'No immovable assets yet. Create an Immovable asset first to attach it to the map.',
          ),
        ),
      );
      return;
    }
    final picked = await showDialog<FarmAsset>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Attach Immovable Asset to Map'),
        children: [
          for (final asset in immovables)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, asset),
              child: ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(FarmTheme.iconForAsset(asset.category)),
                title: Text(asset.name),
                subtitle: Text(
                  widget.store.describePlacement(asset.placement),
                ),
              ),
            ),
        ],
      ),
    );
    if (picked != null && mounted) {
      setState(() {
        _assetToAttach = picked;
        _mode = _MapInteractionMode.attachExistingAsset;
      });
    }
  }

  DocViewerActions _viewerActions({bool closeModalOnAction = false}) {
    void maybePop() {
      if (closeModalOnAction && mounted) Navigator.of(context).pop();
    }

    return DocViewerActions(
      onClose: () {
        if (closeModalOnAction) {
          Navigator.of(context).pop();
        } else {
          setState(() => _selectedDoc = null);
        }
      },
      onZoomToLocation: (loc) {
        maybePop();
        if (loc.boundary.length >= 3) {
          _fitPoints(
            loc.boundary.map((g) => LatLng(g.latitude, g.longitude)).toList(),
          );
        } else if (loc.effectiveCenter != null) {
          _mapController.move(
            LatLng(
              loc.effectiveCenter!.latitude,
              loc.effectiveCenter!.longitude,
            ),
            18.5,
          );
        }
      },
      onEditLocation: (loc) {
        maybePop();
        _startEditingLocation(loc);
      },
      onDeleteLocation: (loc) async {
        maybePop();
        await widget.store.deleteLocation(loc);
        if (mounted && _selectedDoc == loc) {
          setState(() => _selectedDoc = null);
        }
      },
      onZoomToStructure: (s) {
        maybePop();
        if (s.geometry.coordinates.length >= 2) {
          _fitPoints(
            s.geometry.coordinates
                .map((g) => LatLng(g.latitude, g.longitude))
                .toList(),
          );
        } else if (s.geometry.effectiveCenter != null) {
          _mapController.move(
            LatLng(
              s.geometry.effectiveCenter!.latitude,
              s.geometry.effectiveCenter!.longitude,
            ),
            18.5,
          );
        }
      },
      onDeleteStructure: (s) async {
        maybePop();
        if (await _confirmDelete(s.name)) {
          await widget.store.deleteStructure(s);
          if (mounted && _selectedDoc == s) {
            setState(() {
              _selectedDoc = null;
              _editingStructure = null;
              _mode = _MapInteractionMode.browse;
            });
          }
        }
      },
      onAttachImmovableAsset: (asset) {
        if (!asset.isImmovable) return;
        maybePop();
        setState(() {
          _assetToAttach = asset;
          _mode = _MapInteractionMode.attachExistingAsset;
        });
      },
      onFocusGeoPoint: (pt) {
        maybePop();
        _mapController.move(LatLng(pt.latitude, pt.longitude), 18.5);
      },
    );
  }

  void _selectDocument(Object doc, {bool focusMap = true}) {
    if (focusMap) {
      switch (doc) {
        case LocationNode loc:
          if (loc.boundary.length >= 3) {
            _fitPoints(
              loc.boundary.map((g) => LatLng(g.latitude, g.longitude)).toList(),
            );
          } else if (loc.effectiveCenter != null) {
            _mapController.move(
              LatLng(
                loc.effectiveCenter!.latitude,
                loc.effectiveCenter!.longitude,
              ),
              18.5,
            );
          }
        case FarmStructure s:
          if (s.geometry.coordinates.length >= 2) {
            _fitPoints(
              s.geometry.coordinates
                  .map((g) => LatLng(g.latitude, g.longitude))
                  .toList(),
            );
          } else if (s.geometry.effectiveCenter != null) {
            _mapController.move(
              LatLng(
                s.geometry.effectiveCenter!.latitude,
                s.geometry.effectiveCenter!.longitude,
              ),
              18.5,
            );
          }
        case FarmAsset asset:
          final pt = asset.placement.geoPoint ??
              widget.store
                  .locationById(asset.placement.locationNodeId)
                  ?.effectiveCenter;
          if (pt != null) {
            _mapController.move(LatLng(pt.latitude, pt.longitude), 18.5);
          }
          if (asset.isMovable && !_showMovableAssets) {
            _showMovableAssets = true;
          }
        case TelemetryPing ping:
          _mapController.move(
            LatLng(ping.geoPoint.latitude, ping.geoPoint.longitude),
            18.5,
          );
          if (!_showLiveTracking) _showLiveTracking = true;
        case Farm _:
          _fitFarmToView();
      }
    }

    final isWide = MediaQuery.sizeOf(context).width >= 960;
    if (isWide) {
      setState(() {
        _selectedDoc = doc;
        // Only Admin enters direct geometry editing on click; non-Admin actors
        // get a read-only inspector + assigned asset/task navigation.
        if (!widget.store.isAdmin) {
          _editingLocation = null;
          _editingStructure = null;
          _assetToAttach = null;
          _mode = _MapInteractionMode.browse;
          return;
        }
        if (doc is LocationNode) {
          _editingLocation = doc;
          _editingStructure = null;
          _editingExistingFarmBoundary = false;
          _drawLocationKind = doc.kind;
          _undoStack.clear();
          _vertexTool = _VertexEditTool.move;
          _selectedVertexIndex = null;
          _draftPoints
            ..clear()
            ..addAll(doc.boundary.map((g) => LatLng(g.latitude, g.longitude)));
          _mode = switch (doc.geometryType) {
            GisGeometryType.point => _MapInteractionMode.dropLocationPoint,
            GisGeometryType.polyline => _MapInteractionMode.drawLocationPolyline,
            GisGeometryType.polygon => _MapInteractionMode.drawLocationPolygon,
          };
        } else if (doc is FarmStructure) {
          _editingLocation = null;
          _editingStructure = doc;
          _editingExistingFarmBoundary = false;
          _undoStack.clear();
          _vertexTool = _VertexEditTool.move;
          _selectedVertexIndex = null;
          _draftPoints
            ..clear()
            ..addAll(
              doc.geometry.coordinates
                  .map((g) => LatLng(g.latitude, g.longitude)),
            );
          _mode = switch (doc.geometry.type) {
            GisGeometryType.point => _MapInteractionMode.dropLocationPoint,
            GisGeometryType.polyline => _MapInteractionMode.drawLocationPolyline,
            GisGeometryType.polygon => _MapInteractionMode.drawLocationPolygon,
          };
        } else if (doc is FarmAsset && doc.isImmovable) {
          _editingLocation = null;
          _assetToAttach = doc;
          _mode = _MapInteractionMode.attachExistingAsset;
        } else {
          _editingLocation = null;
          _assetToAttach = null;
          _mode = _MapInteractionMode.browse;
        }
      });
    } else {
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        builder: (ctx) => Padding(
          padding: const EdgeInsets.all(20),
          child: FarmDocViewer.forDocument(
            document: doc,
            store: widget.store,
            actions: _viewerActions(closeModalOnAction: true),
          ),
        ),
      );
    }
  }

  List<({Object doc, String title, String subtitle, IconData icon, Color color})>
      _runMapSearch(String rawQuery) {
    final q = rawQuery.trim().toLowerCase();
    if (q.isEmpty) return const [];
    final results = <({
      Object doc,
      String title,
      String subtitle,
      IconData icon,
      Color color,
    })>[];

    for (final loc in widget.store.locations) {
      final hay =
          '${loc.name} ${loc.code ?? ''} ${loc.kind.displayName} ${loc.speciesOrCrop ?? ''}'
              .toLowerCase();
      if (hay.contains(q)) {
        results.add((
          doc: loc,
          title: loc.name,
          subtitle:
              '${loc.kind.displayName}${loc.code != null ? ' • ${loc.code}' : ''}',
          icon: FarmTheme.iconForLocation(loc.kind),
          color: FarmTheme.colorForLocation(loc.kind),
        ));
      }
    }

    // Saved FarmStructures in Map Search
    final catalog = widget.store.structureCatalog;
    for (final s in widget.store.structures) {
      final typeDef = catalog.typeById(s.typeId);
      final hay = '${s.name} ${s.code ?? ''} ${s.typeId} ${typeDef?.name ?? ''}'
          .toLowerCase();
      if (hay.contains(q)) {
        results.add((
          doc: s,
          title: s.name,
          subtitle:
              'Structure • ${typeDef?.name ?? s.typeId} (${s.geometry.type.displayName})',
          icon: Icons.house_siding_rounded,
          color: Color(typeDef?.colorValue ?? 0xFF7B4B2A),
        ));
      }
    }

    for (final asset in widget.store.assets) {
      final hay =
          '${asset.name} ${asset.code ?? ''} ${asset.category.displayName} ${asset.mobility.displayName}'
              .toLowerCase();
      if (hay.contains(q)) {
        results.add((
          doc: asset,
          title: asset.name,
          subtitle:
              '${asset.mobility.displayName} • ${asset.category.displayName}',
          icon: FarmTheme.iconForAsset(asset.category),
          color: asset.isImmovable
              ? FarmTheme.warmSoil
              : Colors.blueGrey.shade700,
        ));
      }
    }

    for (final ping in widget.store.telemetryPings) {
      final hay =
          '${ping.label} ${ping.source.displayName} ${ping.sourceDeviceId ?? ''}'
              .toLowerCase();
      if (hay.contains(q)) {
        results.add((
          doc: ping,
          title: ping.label,
          subtitle: 'Live Tracker • ${ping.source.displayName}',
          icon: _trackingSourceIcon(ping.source),
          color: ping.actorType != null
              ? FarmTheme.colorForActor(ping.actorType!)
              : Colors.purple.shade700,
        ));
      }
    }

    return results.take(8).toList();
  }

  Future<void> _showOfflinePackDialog({
    LatLng? overrideCenter,
    double? overrideAcres,
  }) async {
    final urlCtrl = TextEditingController(text: widget.store.tileServerUrl);
    final initialAcres =
        overrideAcres ?? widget.store.farm?.totalAreaAcres ?? _pendingFarmAcres;
    final acresCtrl = TextEditingController(
      text: initialAcres.toStringAsFixed(1),
    );
    int maxZoom = 18;
    bool downloading = false;
    int progressDone = 0;
    int progressTotal = 0;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final center = overrideCenter ?? _initialCenter();
          final acres =
              double.tryParse(acresCtrl.text.trim()) ?? initialAcres;
          final farmBoundary = widget.store.farm?.boundary ?? const [];

          final ({LatLng southWest, LatLng northEast}) region;
          final String coverageSummary;
          if (overrideAcres == null && farmBoundary.length >= 3) {
            region = GisGeometry.boundingBoxForPolygon(
              farmBoundary
                  .map((g) => LatLng(g.latitude, g.longitude))
                  .toList(),
            );
            coverageSummary =
                'Using drawn farm boundary (+25% surrounding margin)';
          } else {
            final bbox = GisGeometry.boundingBoxForAcres(
              center: center,
              acres: acres,
            );
            region = (southWest: bbox.southWest, northEast: bbox.northEast);
            coverageSummary =
                '${acres.toStringAsFixed(1)} acres → ~${bbox.halfSpanMeters.round()} m radius around center';
          }

          final estimatedTiles = OfflineTilePackManager.estimateTileCount(
            southWest: region.southWest,
            northEast: region.northEast,
            minZoom: 15,
            maxZoom: maxZoom,
          );

          return AlertDialog(
            title: const Text('Offline GIS Map Tiles'),
            content: SizedBox(
              width: 440,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Cached tiles on device: ${_tileStats.tileCount} (${_tileStats.formattedSize})',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'MyFarm renders maps strictly from local storage with zero internet. '
                    'Pre-download OpenStreetMap tiles sized to your farm or point to a local farm LAN tile server.',
                    style: TextStyle(fontSize: 12),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: acresCtrl,
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                          decoration: const InputDecoration(
                            labelText: 'Farm Size (Acres)',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                          onChanged: (_) => setDialogState(() {}),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: DropdownButtonFormField<int>(
                          initialValue: maxZoom,
                          decoration: const InputDecoration(
                            labelText: 'Max Detail Zoom',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                          items: const [
                            DropdownMenuItem(value: 16, child: Text('Z16 (Light)')),
                            DropdownMenuItem(
                              value: 17,
                              child: Text('Z17 (Medium)'),
                            ),
                            DropdownMenuItem(
                              value: 18,
                              child: Text('Z18 (Detailed)'),
                            ),
                          ],
                          onChanged: (v) {
                            if (v != null) setDialogState(() => maxZoom = v);
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '$coverageSummary\nEstimated download: $estimatedTiles tiles (~${(estimatedTiles * 0.025).toStringAsFixed(1)} MB)',
                    style: TextStyle(
                      fontSize: 12,
                      color: Colors.grey.shade800,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    initialValue: OfflineTilePackManager.basemapPresets.values
                            .contains(urlCtrl.text.trim())
                        ? urlCtrl.text.trim()
                        : null,
                    decoration: const InputDecoration(
                      labelText: 'Basemap Source Preset',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    items: OfflineTilePackManager.basemapPresets.entries
                        .map(
                          (e) => DropdownMenuItem(
                            value: e.value,
                            child: Text(e.key),
                          ),
                        )
                        .toList(),
                    onChanged: downloading
                        ? null
                        : (v) {
                            if (v != null) {
                              setDialogState(() => urlCtrl.text = v);
                            }
                          },
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: urlCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Tile Server URL Template (Satellite / Carto / Farm LAN)',
                      hintText: 'http://192.168.1.50:8080/tiles/{z}/{x}/{y}.png',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                  if (downloading) ...[
                    const SizedBox(height: 12),
                    LinearProgressIndicator(
                      value: progressTotal > 0
                          ? progressDone / progressTotal
                          : null,
                    ),
                    const SizedBox(height: 4),
                    Text('Downloading tile $progressDone / $progressTotal...'),
                  ],
                ],
              ),
            ),
            actions: [
              if (_tileStats.tileCount > 0 && !downloading)
                TextButton(
                  onPressed: () async {
                    await OfflineTilePackManager.clearCachedTiles();
                    await _loadTileCacheInfo(refreshTileLayer: true);
                    if (ctx.mounted) setDialogState(() {});
                  },
                  child: const Text('Clear Cache'),
                ),
              TextButton(
                onPressed: downloading ? null : () => Navigator.pop(ctx),
                child: const Text('Close'),
              ),
              FilledButton.icon(
                onPressed: downloading
                    ? null
                    : () async {
                        await widget.store.saveTileServerUrl(urlCtrl.text);
                        _pendingFarmAcres = acres;
                        setDialogState(() {
                          downloading = true;
                          progressDone = 0;
                          progressTotal = estimatedTiles;
                        });
                        await OfflineTilePackManager.downloadRegion(
                          southWest: region.southWest,
                          northEast: region.northEast,
                          minZoom: 15,
                          maxZoom: maxZoom,
                          tileUrlTemplate: urlCtrl.text.trim(),
                          onProgress: (done, total) {
                            if (ctx.mounted) {
                              setDialogState(() {
                                progressDone = done;
                                progressTotal = total;
                              });
                            }
                          },
                        );
                        await _loadTileCacheInfo(refreshTileLayer: true);
                        _mapController.move(center, 17.0);
                        if (ctx.mounted) {
                          setDialogState(() => downloading = false);
                        }
                      },
                icon: const Icon(Icons.download_for_offline_rounded),
                label: Text('Download $estimatedTiles Tiles'),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _exportGeoJson() async {
    final geoJson = widget.store.exportFarmGeoJson();
    await Clipboard.setData(ClipboardData(text: geoJson));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content:
            Text('Farm GIS GeoJSON copied to clipboard (QGIS / ROS2 ready).'),
      ),
    );
  }

  // =========================================================================
  // Drawing Toolbar & Workstation Sidebar
  // =========================================================================

  Widget? _buildActiveModeBanner() {
    // Persistent Map Editing Bar (Admin only) when nothing (or locked Farm /
    // Movable Asset / Live Tracker) is actively in vertex-edit mode: shows all
    // editing controls disabled until an editable object is selected.
    if (_mode == _MapInteractionMode.browse) {
      if (!widget.store.isAdmin) return null;
      final selected = _selectedDoc;
      final isFarm = selected is Farm;
      final isMovableAsset = selected is FarmAsset && selected.isMovable;

      final statusLabel = switch (selected) {
        Farm farm => '${farm.name} (Boundary locked)',
        FarmAsset asset => '${asset.name} (Movable — tracked dynamically)',
        TelemetryPing ping => 'Live Tracker: ${ping.label}',
        _ => 'Click any zone, sub-zone, bed, tree, line, or asset to edit directly',
      };

      return Material(
        elevation: 4,
        borderRadius: BorderRadius.circular(14),
        color: Colors.white.withValues(alpha: 0.95),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            alignment: WrapAlignment.spaceBetween,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    isFarm
                        ? Icons.lock_outline_rounded
                        : Icons.touch_app_rounded,
                    color: Colors.grey.shade700,
                    size: 18,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    statusLabel,
                    style: TextStyle(
                      color: Colors.grey.shade800,
                      fontWeight: FontWeight.w600,
                      fontSize: 13,
                    ),
                  ),
                ],
              ),
              Wrap(
                spacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  OutlinedButton.icon(
                    onPressed: null,
                    icon: const Icon(Icons.add_location_alt, size: 15),
                    label: const Text('Add Pt'),
                  ),
                  OutlinedButton.icon(
                    onPressed: null,
                    icon: const Icon(Icons.open_with_rounded, size: 15),
                    label: const Text('Move Pt'),
                  ),
                  OutlinedButton.icon(
                    onPressed: null,
                    icon: const Icon(Icons.remove_circle_outline, size: 15),
                    label: const Text('Delete Pt'),
                  ),
                  OutlinedButton.icon(
                    onPressed: isMovableAsset
                        ? () async {
                            if (await _confirmDelete(selected.name)) {
                              await widget.store.deleteAsset(selected);
                              if (mounted) setState(() => _selectedDoc = null);
                            }
                          }
                        : null,
                    icon: const Icon(Icons.delete_outline, size: 15),
                    label: const Text('Delete'),
                  ),
                  if (selected != null)
                    IconButton(
                      tooltip: 'Clear Selection',
                      icon: Icon(
                        Icons.close_rounded,
                        color: Colors.grey.shade700,
                      ),
                      onPressed: () => setState(() => _selectedDoc = null),
                    ),
                ],
              ),
            ],
          ),
        ),
      );
    }

    if (_mode == _MapInteractionMode.drawFarmBoundary ||
        _mode == _MapInteractionMode.drawLocationPolygon ||
        _mode == _MapInteractionMode.drawLocationPolyline) {
      final isFarm = _mode == _MapInteractionMode.drawFarmBoundary;
      final isPolyline = _mode == _MapInteractionMode.drawLocationPolyline;
      final minPts = isPolyline ? 2 : 3;
      final areaSqM =
          isPolyline ? 0.0 : GisGeometry.polygonAreaSqMeters(_draftPoints);
      final lengthM =
          isPolyline ? GisGeometry.polylineLengthMeters(_draftPoints) : 0.0;
      final title = isFarm
          ? 'Draw Farm Boundary: $_pendingFarmName'
          : (_editingLocation != null
              ? 'Edit ${_editingLocation!.name} (${isPolyline ? 'Polyline' : 'Polygon'})'
              : 'Draw ${_drawLocationKind.displayName} (${isPolyline ? 'Polyline' : 'Polygon'})');

      final helperText = switch (_vertexTool) {
        _VertexEditTool.add => _draftPoints.length < minPts
            ? 'Tap map to add points (${_draftPoints.length}/$minPts min)'
            : isPolyline
                ? '${_draftPoints.length} pts • ${lengthM.toStringAsFixed(1)} m • Tap map or segment "+" to add'
                : '${_draftPoints.length} pts • ${areaSqM.toStringAsFixed(0)} m² (${GisGeometry.sqMetersToAcres(areaSqM).toStringAsFixed(2)} ac) • Tap map or edge "+" to add',
        _VertexEditTool.move => _selectedVertexIndex == null
            ? 'Click a numbered point to select it for moving'
            : 'Moving point #${_selectedVertexIndex! + 1} — click new location on map',
        _VertexEditTool.deletePoint =>
          'Click any numbered point to delete it (min $minPts pts)',
      };

      return Material(
        elevation: 6,
        borderRadius: BorderRadius.circular(14),
        color: FarmTheme.forestGreen,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        Text(
                          helperText,
                          style: const TextStyle(
                            color: Colors.white70,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  ChoiceChip(
                    avatar: const Icon(Icons.add_location_alt, size: 15),
                    label: const Text('Add Pt'),
                    selected: _vertexTool == _VertexEditTool.add,
                    onSelected: (_) => setState(() {
                      _vertexTool = _VertexEditTool.add;
                      _selectedVertexIndex = null;
                    }),
                  ),
                  ChoiceChip(
                    avatar: const Icon(Icons.open_with_rounded, size: 15),
                    label: const Text('Move Pt'),
                    selected: _vertexTool == _VertexEditTool.move,
                    onSelected: (_) =>
                        setState(() => _vertexTool = _VertexEditTool.move),
                  ),
                  ChoiceChip(
                    avatar: const Icon(Icons.remove_circle_outline, size: 15),
                    label: const Text('Delete Pt'),
                    selected: _vertexTool == _VertexEditTool.deletePoint,
                    onSelected: (_) => setState(() {
                      _vertexTool = _VertexEditTool.deletePoint;
                      _selectedVertexIndex = null;
                    }),
                  ),
                  if (_undoStack.isNotEmpty)
                    OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white,
                        side: const BorderSide(color: Colors.white54),
                      ),
                      onPressed: _undoDraftEdit,
                      child: const Text('Undo'),
                    ),
                  if (!isFarm && _editingLocation != null)
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.red.shade100,
                        side: BorderSide(color: Colors.red.shade200),
                      ),
                      onPressed: () async {
                        final target = _editingLocation!;
                        if (await _confirmDelete(target.name)) {
                          await widget.store.deleteLocation(target);
                          if (mounted) {
                            setState(() {
                              _draftPoints.clear();
                              _undoStack.clear();
                              _editingLocation = null;
                              _selectedDoc = null;
                              _mode = _MapInteractionMode.browse;
                            });
                          }
                        }
                      },
                      icon: const Icon(Icons.delete_outline, size: 16),
                      label: const Text('Delete Object'),
                    ),
                  TextButton(
                    style: TextButton.styleFrom(foregroundColor: Colors.white),
                    onPressed: () => setState(() {
                      _draftPoints.clear();
                      _undoStack.clear();
                      _selectedVertexIndex = null;
                      _editingLocation = null;
                      _editingExistingFarmBoundary = false;
                      _mode = _MapInteractionMode.browse;
                    }),
                    child: const Text('Cancel'),
                  ),
                  FilledButton(
                    style: FilledButton.styleFrom(
                      backgroundColor: FarmTheme.harvestGold,
                      foregroundColor: Colors.black,
                    ),
                    onPressed:
                        _draftPoints.length >= minPts ? _finishDrawing : null,
                    child: Text(isFarm ? 'Save Farm' : 'Save'),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }

    final prompt = switch (_mode) {
      _MapInteractionMode.dropLocationPoint => _editingLocation != null
          ? 'Point selected: ${_editingLocation!.name} — click map to move point'
          : 'Tap anywhere on the map to place this ${_drawLocationKind.displayName}.',
      _MapInteractionMode.attachExistingAsset =>
        'Immovable Asset: ${_assetToAttach?.name} — click map to move position',
      _MapInteractionMode.placeNewAsset =>
        'Tap anywhere on the map to place a new asset.',
      _MapInteractionMode.logObservation =>
        'Tap anywhere on the map to log a Field Observation for AI Bots.',
      _ => '',
    };

    return Material(
      elevation: 4,
      borderRadius: BorderRadius.circular(12),
      color: FarmTheme.warmSoil,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          alignment: WrapAlignment.spaceBetween,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.open_with_rounded, color: Colors.white),
                const SizedBox(width: 10),
                Text(
                  prompt,
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
            Wrap(
              spacing: 6,
              children: [
                if (_editingLocation != null)
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.red.shade100,
                      side: BorderSide(color: Colors.red.shade200),
                    ),
                    onPressed: () async {
                      final target = _editingLocation!;
                      if (await _confirmDelete(target.name)) {
                        await widget.store.deleteLocation(target);
                        if (mounted) {
                          setState(() {
                            _editingLocation = null;
                            _selectedDoc = null;
                            _mode = _MapInteractionMode.browse;
                          });
                        }
                      }
                    },
                    icon: const Icon(Icons.delete_outline, size: 16),
                    label: const Text('Delete'),
                  ),
                if (_assetToAttach != null)
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.red.shade100,
                      side: BorderSide(color: Colors.red.shade200),
                    ),
                    onPressed: () async {
                      final target = _assetToAttach!;
                      if (await _confirmDelete(target.name)) {
                        await widget.store.deleteAsset(target);
                        if (mounted) {
                          setState(() {
                            _assetToAttach = null;
                            _selectedDoc = null;
                            _mode = _MapInteractionMode.browse;
                          });
                        }
                      }
                    },
                    icon: const Icon(Icons.delete_outline, size: 16),
                    label: const Text('Delete'),
                  ),
                TextButton(
                  onPressed: () => setState(() {
                    _mode = _MapInteractionMode.browse;
                    _editingLocation = null;
                    _assetToAttach = null;
                    _selectedDoc = null;
                  }),
                  child: const Text(
                    'Done',
                    style: TextStyle(color: Colors.white),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildWorkstationSidebar() {
    final store = widget.store;
    final openTasks =
        store.tasks.where((t) => t.status != TaskStatus.done).length;

    return Container(
      width: 320,
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border(left: BorderSide(color: Colors.grey.shade300)),
      ),
      child: ListView(
        padding: const EdgeInsets.all(14),
        children: [
          if (_selectedDoc != null) ...[
            Card(
              color: FarmTheme.creamSurface,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: FarmDocViewer.forDocument(
                  document: _selectedDoc!,
                  store: store,
                  actions: _viewerActions(),
                ),
              ),
            ),
            const SizedBox(height: 12),
          ],
          Text(
            'Farm Workstation Dashboard',
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.bold,
                  color: FarmTheme.forestGreen,
                ),
          ),
          const SizedBox(height: 10),
          if (store.needsFarmSetup)
            Card(
              color: FarmTheme.creamSurface,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Farm Not Configured Yet',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 6),
                    const Text(
                      'Name your farm, load offline map tiles, and draw your farm boundary & plots.',
                      style: TextStyle(fontSize: 12),
                    ),
                    const SizedBox(height: 10),
                    FilledButton.icon(
                      onPressed: _showFirstTimeFarmSetupDialog,
                      icon: const Icon(Icons.draw_rounded),
                      label: const Text('Start Farm Setup'),
                    ),
                  ],
                ),
              ),
            )
          else ...[
            GridView.count(
              crossAxisCount: 2,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              mainAxisSpacing: 8,
              crossAxisSpacing: 8,
              childAspectRatio: 1.8,
              children: [
                _kpiTile('Zones / Sub-Zones', '${store.locations.length}'),
                _kpiTile('Assets', '${store.assets.length}'),
                _kpiTile('Open Tasks', '$openTasks'),
                _kpiTile('Actors', '${store.actors.length}'),
              ],
            ),
            const SizedBox(height: 12),

            // Log Field Observation button (available to ALL actors: Admin, Workers, Robots)
            SizedBox(
              width: double.infinity,
              child: FilledButton.tonalIcon(
                onPressed: () => setState(() {
                  _mode = _MapInteractionMode.logObservation;
                  _selectedDoc = null;
                }),
                icon: const Icon(Icons.add_comment_rounded, size: 18),
                label: const Text('Log Observation on Map'),
              ),
            ),
            const SizedBox(height: 10),

            // Non-Admin Actor View: My Assigned Assets & Tasks (tap to locate on map)
            if (!store.isAdmin) ...[
              Card(
                margin: const EdgeInsets.only(bottom: 8),
                child: ExpansionTile(
                  initiallyExpanded: true,
                  leading: const Icon(Icons.assignment_ind_rounded, size: 20),
                  title: Text(
                    'My Assigned Assets (${store.assignedAssetsForActiveActor.length})',
                    style: const TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 14,
                    ),
                  ),
                  childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                  children: [
                    if (store.assignedAssetsForActiveActor.isEmpty)
                      const Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          'No assets assigned to you yet.',
                          style: TextStyle(fontSize: 12),
                        ),
                      )
                    else
                      for (final asset in store.assignedAssetsForActiveActor)
                        ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(
                            FarmTheme.iconForAsset(asset.category),
                            color: Colors.lightBlue.shade700,
                            size: 18,
                          ),
                          title: Text(
                            asset.name,
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          subtitle: Text(
                            store.describePlacement(asset.placement),
                            style: const TextStyle(fontSize: 11),
                          ),
                          trailing:
                              const Icon(Icons.my_location_rounded, size: 16),
                          onTap: () => _selectDocument(asset, focusMap: true),
                        ),
                  ],
                ),
              ),
            ],

            // 1. Folded Search Section
            Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: ExpansionTile(
                initiallyExpanded: false,
                leading: const Icon(Icons.search_rounded, size: 20),
                title: const Text(
                  'Search Farm',
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
                ),
                childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                children: [
                  TextField(
                    controller: _searchCtrl,
                    decoration: InputDecoration(
                      prefixIcon: const Icon(Icons.search_rounded, size: 18),
                      hintText: 'Zones, sub-zones, beds, assets...',
                      isDense: true,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                      suffixIcon: _searchQuery.isNotEmpty
                          ? IconButton(
                              icon: const Icon(Icons.clear_rounded, size: 18),
                              onPressed: () {
                                _searchCtrl.clear();
                                setState(() => _searchQuery = '');
                              },
                            )
                          : null,
                    ),
                    onChanged: (v) => setState(() => _searchQuery = v),
                  ),
                  if (_searchQuery.trim().isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Builder(
                      builder: (ctx) {
                        final hits = _runMapSearch(_searchQuery);
                        if (hits.isEmpty) {
                          return const Padding(
                            padding: EdgeInsets.symmetric(vertical: 6),
                            child: Text(
                              'No matching plots, zones, or assets.',
                              style: TextStyle(fontSize: 12),
                            ),
                          );
                        }
                        return Column(
                          children: [
                            for (final item in hits)
                              ListTile(
                                dense: true,
                                contentPadding: EdgeInsets.zero,
                                leading: CircleAvatar(
                                  radius: 15,
                                  backgroundColor:
                                      item.color.withValues(alpha: 0.14),
                                  child: Icon(
                                    item.icon,
                                    color: item.color,
                                    size: 15,
                                  ),
                                ),
                                title: Text(
                                  item.title,
                                  style: const TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                subtitle: Text(
                                  item.subtitle,
                                  style: const TextStyle(fontSize: 11),
                                ),
                                trailing: const Icon(
                                  Icons.my_location_rounded,
                                  size: 15,
                                ),
                                onTap: () {
                                  _selectDocument(item.doc, focusMap: true);
                                },
                              ),
                          ],
                        );
                      },
                    ),
                  ],
                ],
              ),
            ),

            // 2. Folded Draw Layout on Map Section (Admin Only)
            if (store.isAdmin)
              Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: ExpansionTile(
                initiallyExpanded: false,
                leading: const Icon(Icons.draw_rounded, size: 20),
                title: const Text(
                  'Draw on Map',
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
                ),
                childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                children: [
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        ActionChip(
                          avatar: const Icon(Icons.grid_view_rounded, size: 16),
                          label: const Text('+ Zone'),
                          onPressed: () =>
                              _startDrawingLocation(LocationKind.zone),
                        ),
                        ActionChip(
                          avatar: const Icon(Icons.layers_rounded, size: 16),
                          label: const Text('+ Sub-Zone'),
                          onPressed: () =>
                              _startDrawingLocation(LocationKind.subZone),
                        ),
                        ActionChip(
                          avatar:
                              const Icon(Icons.view_stream_rounded, size: 16),
                          label: const Text('+ Bed'),
                          onPressed: () =>
                              _startDrawingLocation(LocationKind.bed),
                        ),
                        ActionChip(
                          avatar: const Icon(Icons.park_rounded, size: 16),
                          label: const Text('+ Tree'),
                          onPressed: () =>
                              _startDrawingLocation(LocationKind.tree),
                        ),
                        ActionChip(
                          avatar:
                              const Icon(Icons.house_siding_rounded, size: 16),
                          label: const Text('+ Structure'),
                          onPressed: _pickStructureTemplateAndDraw,
                        ),
                        ActionChip(
                          avatar: const Icon(Icons.timeline_rounded, size: 16),
                          label: const Text('+ Path / Line'),
                          onPressed: () =>
                              _startDrawingLocation(LocationKind.line),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),

            // 3. Folded Live Moving Trackers Section
            Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: ExpansionTile(
                initiallyExpanded: false,
                leading: const Icon(Icons.track_changes_rounded, size: 20),
                title: Text(
                  'Live Trackers (${store.telemetryPings.length})',
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 14,
                  ),
                ),
                childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                children: [
                  if (store.telemetryPings.isEmpty)
                    const Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        'No active GPS/camera trackers yet.',
                        style: TextStyle(fontSize: 12),
                      ),
                    )
                  else ...[
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton.icon(
                        onPressed: store.simulateLiveMovementStep,
                        icon: const Icon(Icons.play_arrow_rounded, size: 16),
                        label: const Text('Step Trackers'),
                      ),
                    ),
                    for (final ping in store.telemetryPings)
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(
                          _trackingSourceIcon(ping.source),
                          color: ping.actorType != null
                              ? FarmTheme.colorForActor(ping.actorType!)
                              : Colors.purple.shade700,
                        ),
                        title: Text(
                          ping.label,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        subtitle: Text(
                          '${ping.source.displayName}${ping.sourceDeviceId != null ? ' • ${ping.sourceDeviceId}' : ''}',
                          style: const TextStyle(fontSize: 11),
                        ),
                        onTap: () => _selectDocument(ping, focusMap: true),
                      ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _kpiTile(String label, String value) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: FarmTheme.creamSurface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.grey.shade200),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            value,
            style: const TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.bold,
              color: FarmTheme.forestGreen,
            ),
          ),
          Text(label, style: const TextStyle(fontSize: 11)),
        ],
      ),
    );
  }

  Future<void> _showMobileDrawMenu() async {
    final kind = await showModalBottomSheet<LocationKind>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const ListTile(
              title: Text(
                'Draw on Farm Map',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
            for (final k in LocationKind.values)
              ListTile(
                leading: Icon(FarmTheme.iconForLocation(k)),
                title: Text('Draw ${k.displayName}'),
                onTap: () => Navigator.pop(ctx, k),
              ),
          ],
        ),
      ),
    );
    if (kind != null && mounted) {
      _startDrawingLocation(kind);
    }
  }

  @override
  Widget build(BuildContext context) {
    final center = _initialCenter();
    final isWorkstationWide = MediaQuery.sizeOf(context).width >= 960;
    final banner = _buildActiveModeBanner();

    final mapStack = Stack(
      children: [
        FlutterMap(
          mapController: _mapController,
          options: MapOptions(
            initialCenter: center,
            initialZoom: _currentZoom,
            minZoom: 12,
            maxZoom: 20,
            backgroundColor: const Color(0xFFE9EFE2),
            interactionOptions: const InteractionOptions(
              flags: InteractiveFlag.all,
            ),
            onPositionChanged: (camera, _) {
              if ((camera.zoom - _currentZoom).abs() > 0.05 ||
                  (camera.center.latitude - _currentCenter.latitude).abs() >
                      0.00001 ||
                  (camera.center.longitude - _currentCenter.longitude).abs() >
                      0.00001) {
                setState(() {
                  _currentZoom = camera.zoom;
                  _currentCenter = camera.center;
                });
              }
            },
            onTap: (_, point) => _handleMapTap(point),
            onSecondaryTap: _handleMapSecondaryTap,
          ),
          children: [
            if (_showOfflineTiles && _tilesDir != null)
              TileLayer(
                key: ValueKey('offline_tiles_v$_tileLayerVersion'),
                urlTemplate: 'offline://{z}/{x}/{y}.png',
                tileProvider: OfflineFileTileProvider(_tilesDir!),
                minNativeZoom: 15,
                maxNativeZoom: 18,
              ),
            if (_showGrid) PolylineLayer(polylines: _buildCoordinateGrid()),
            PolygonLayer(polygons: _buildPolygons()),
            PolylineLayer(polylines: _buildSavedPolylines()),
            PolylineLayer(polylines: _buildDraftPolylines()),
            MarkerLayer(markers: _buildMarkers()),
          ],
        ),
        // Collapsible Layers Dropdown at top-left (keeps satellite map unobstructed)
        Positioned(
          top: 12,
          left: 12,
          child: Builder(
            builder: (ctx) {
              final activeCount = [
                _showZones,
                _showSubZones,
                _showBeds,
                _showTrees,
                _showLines,
                _showStructures,
                _showImmovableAssets,
                _showMovableAssets,
                _showLiveTracking,
                _showOfflineTiles,
                _showGrid,
              ].where((v) => v).length;

              return ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 260),
                child: Card(
                  elevation: 3,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      InkWell(
                        borderRadius: BorderRadius.circular(14),
                        onTap: () =>
                            setState(() => _layersExpanded = !_layersExpanded),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.layers_rounded,
                                size: 18,
                                color: FarmTheme.forestGreen,
                              ),
                              const SizedBox(width: 8),
                              Text(
                                'Layers ($activeCount/11)',
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                  fontSize: 13,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Icon(
                                _layersExpanded
                                    ? Icons.keyboard_arrow_up_rounded
                                    : Icons.keyboard_arrow_down_rounded,
                                size: 20,
                              ),
                            ],
                          ),
                        ),
                      ),
                      if (_layersExpanded) ...[
                        const Divider(height: 1),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxHeight: 340),
                          child: SingleChildScrollView(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                CheckboxListTile(
                                  dense: true,
                                  visualDensity: VisualDensity.compact,
                                  title: const Text('Zones'),
                                  value: _showZones,
                                  onChanged: (v) =>
                                      setState(() => _showZones = v ?? true),
                                ),
                                CheckboxListTile(
                                  dense: true,
                                  visualDensity: VisualDensity.compact,
                                  title: const Text('Sub-Zones'),
                                  value: _showSubZones,
                                  onChanged: (v) => setState(
                                    () => _showSubZones = v ?? true,
                                  ),
                                ),
                                CheckboxListTile(
                                  dense: true,
                                  visualDensity: VisualDensity.compact,
                                  title: const Text('Beds'),
                                  value: _showBeds,
                                  onChanged: (v) =>
                                      setState(() => _showBeds = v ?? true),
                                ),
                                CheckboxListTile(
                                  dense: true,
                                  visualDensity: VisualDensity.compact,
                                  title: const Text('Trees'),
                                  value: _showTrees,
                                  onChanged: (v) =>
                                      setState(() => _showTrees = v ?? true),
                                ),
                                CheckboxListTile(
                                  dense: true,
                                  visualDensity: VisualDensity.compact,
                                  title: const Text('Lines / Paths'),
                                  value: _showLines,
                                  onChanged: (v) =>
                                      setState(() => _showLines = v ?? true),
                                ),
                                CheckboxListTile(
                                  dense: true,
                                  visualDensity: VisualDensity.compact,
                                  title: Text(
                                    'Structures (${widget.store.structures.length})',
                                  ),
                                  value: _showStructures,
                                  onChanged: (v) => setState(
                                    () => _showStructures = v ?? true,
                                  ),
                                ),
                                CheckboxListTile(
                                  dense: true,
                                  visualDensity: VisualDensity.compact,
                                  title: Text(
                                    'Immovable Assets (${widget.store.immovableAssets.length})',
                                  ),
                                  value: _showImmovableAssets,
                                  onChanged: (v) => setState(
                                    () => _showImmovableAssets = v ?? true,
                                  ),
                                ),
                                CheckboxListTile(
                                  dense: true,
                                  visualDensity: VisualDensity.compact,
                                  title: Text(
                                    'Movable Assets (${widget.store.movableAssets.length})',
                                  ),
                                  value: _showMovableAssets,
                                  onChanged: (v) => setState(
                                    () => _showMovableAssets = v ?? false,
                                  ),
                                ),
                                CheckboxListTile(
                                  dense: true,
                                  visualDensity: VisualDensity.compact,
                                  title: Text(
                                    'Live Trackers (${widget.store.telemetryPings.length})',
                                  ),
                                  value: _showLiveTracking,
                                  onChanged: (v) => setState(
                                    () => _showLiveTracking = v ?? true,
                                  ),
                                ),
                                CheckboxListTile(
                                  dense: true,
                                  visualDensity: VisualDensity.compact,
                                  title: Text(
                                    'Offline Tiles (${_tileStats.tileCount})',
                                  ),
                                  value: _showOfflineTiles,
                                  onChanged: (v) => setState(
                                    () => _showOfflineTiles = v ?? true,
                                  ),
                                ),
                                CheckboxListTile(
                                  dense: true,
                                  visualDensity: VisualDensity.compact,
                                  title: const Text('GIS Grid'),
                                  value: _showGrid,
                                  onChanged: (v) =>
                                      setState(() => _showGrid = v ?? true),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              );
            },
          ),
        ),
        // Bottom-left GIS Coordinate & Zoom HUD (always visible when browsing)
        if (banner == null)
          Positioned(
            bottom: 16,
            left: 16,
            child: Card(
              color: Colors.white.withValues(alpha: 0.92),
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                child: Text(
                  'Z${_currentZoom.toStringAsFixed(1)}  •  '
                  '${_currentCenter.latitude.toStringAsFixed(5)}, '
                  '${_currentCenter.longitude.toStringAsFixed(5)}  •  '
                  'Drag to Pan • Scroll or +/- to Zoom',
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ),
          ),
        if (banner != null)
          Positioned(
            bottom: 16,
            left: 16,
            right: isWorkstationWide ? 84 : 16,
            child: banner,
          ),
        // Persistent Map Editor Zoom / Pan / Fit Controls (always accessible even while drawing!)
        Positioned(
          bottom: banner != null ? 96 : 16,
          right: 16,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Card(
                elevation: 3,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: 'Zoom In (+)',
                      icon: const Icon(Icons.add_rounded),
                      onPressed: () => _zoomBy(1.0),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Text(
                        'Z${_currentZoom.toStringAsFixed(1)}',
                        style: const TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Zoom Out (-)',
                      icon: const Icon(Icons.remove_rounded),
                      onPressed: () => _zoomBy(-1.0),
                    ),
                    const Divider(height: 1),
                    IconButton(
                      tooltip: 'Fit Farm to View',
                      icon: const Icon(Icons.fit_screen_rounded),
                      onPressed: _fitFarmToView,
                    ),
                    IconButton(
                      tooltip: 'Recenter Map',
                      icon: const Icon(Icons.my_location_rounded),
                      onPressed: () => _mapController.move(center, 17.2),
                    ),
                    const Divider(height: 1),
                    IconButton(
                      tooltip: 'Offline Map Tiles (${_tileStats.tileCount})',
                      icon: const Icon(Icons.download_for_offline_rounded),
                      onPressed: _showOfflinePackDialog,
                    ),
                    IconButton(
                      tooltip: 'Export GIS GeoJSON',
                      icon: const Icon(Icons.code_rounded),
                      onPressed: _exportGeoJson,
                    ),
                  ],
                ),
              ),
              if (!isWorkstationWide && banner == null) ...[
                const SizedBox(height: 8),
                FloatingActionButton.small(
                  heroTag: 'gis_attach_asset',
                  tooltip: 'Attach Existing Asset to Map',
                  onPressed: _pickExistingAssetToAttach,
                  child: const Icon(Icons.push_pin_rounded),
                ),
                const SizedBox(height: 8),
                FloatingActionButton.small(
                  heroTag: 'gis_offline_pack',
                  tooltip: 'Offline Map Tiles',
                  onPressed: _showOfflinePackDialog,
                  child: const Icon(Icons.download_for_offline_rounded),
                ),
                const SizedBox(height: 8),
                FloatingActionButton.extended(
                  heroTag: 'gis_draw_menu',
                  onPressed: widget.store.needsFarmSetup
                      ? _showFirstTimeFarmSetupDialog
                      : _showMobileDrawMenu,
                  icon: const Icon(Icons.draw_rounded),
                  label: Text(
                    widget.store.needsFarmSetup ? 'Setup Farm' : 'Draw',
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );

    if (isWorkstationWide) {
      return Row(
        children: [
          Expanded(child: mapStack),
          _buildWorkstationSidebar(),
        ],
      );
    }
    return mapStack;
  }
}
