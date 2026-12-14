import 'common.dart';

/// Spatial hierarchy node types inside a farm:
/// Farm -> Zone -> Sub-Zone -> Bed / Tree / Structure / Line.
enum LocationKind {
  zone,
  subZone,
  bed,
  tree,
  structure,
  line;

  static LocationKind fromString(String? value) {
    // Backward compatibility for early dev docs that stored 'plot'
    if (value == 'plot') return LocationKind.zone;
    return LocationKind.values.firstWhere(
      (e) => e.name == value,
      orElse: () => LocationKind.zone,
    );
  }

  String get displayName => switch (this) {
        LocationKind.zone => 'Zone',
        LocationKind.subZone => 'Sub-Zone',
        LocationKind.bed => 'Bed',
        LocationKind.tree => 'Tree',
        LocationKind.structure => 'Structure',
        LocationKind.line => 'Path / Line',
      };

  /// Default GIS geometry primitive for this farm location kind.
  GisGeometryType get defaultGeometryType => switch (this) {
        LocationKind.zone => GisGeometryType.polygon,
        LocationKind.subZone => GisGeometryType.polygon,
        LocationKind.bed => GisGeometryType.polygon,
        LocationKind.structure => GisGeometryType.polygon,
        LocationKind.tree => GisGeometryType.point,
        LocationKind.line => GisGeometryType.polyline,
      };

  /// Allowed child kinds under this spatial level.
  List<LocationKind> get allowedChildKinds => switch (this) {
        LocationKind.zone => [
            LocationKind.subZone,
            LocationKind.structure,
            LocationKind.line,
          ],
        LocationKind.subZone => [
            LocationKind.bed,
            LocationKind.tree,
            LocationKind.structure,
            LocationKind.line,
          ],
        LocationKind.bed => [LocationKind.tree],
        LocationKind.tree => const [],
        LocationKind.structure => const [],
        LocationKind.line => const [],
      };
}

/// A spatial node in the organic farm layout hierarchy.
/// Zones sit at root (`parentId == null`), Sub-Zones sit under a Zone,
/// and Beds / Trees / Structures / Lines sit under a Sub-Zone or Zone.
class LocationNode {
  final String id;
  final String farmId;
  final LocationKind kind;
  final String name;
  final String? code;
  final String? parentId;
  final String? zoneId;
  final String? subZoneId;
  final double? areaSqMeters;
  final String? soilType;
  final String? speciesOrCrop;
  final String? templateId;
  final String? templateName;
  final Map<String, dynamic> attributes;
  final GisGeometryType geometryType;
  final GeoPoint? geoPoint;
  /// Ordered GIS vertices: closed ring (>=3) for `polygon`, path (>=2) for `polyline`.
  final List<GeoPoint> boundary;
  final String? notes;
  final List<String> tags;
  final AuditMetadata audit;

  const LocationNode({
    required this.id,
    required this.farmId,
    required this.kind,
    required this.name,
    this.code,
    this.parentId,
    this.zoneId,
    this.subZoneId,
    this.areaSqMeters,
    this.soilType,
    this.speciesOrCrop,
    this.templateId,
    this.templateName,
    this.attributes = const {},
    GisGeometryType? geometryType,
    this.geoPoint,
    this.boundary = const [],
    this.notes,
    this.tags = const [],
    required this.audit,
  }) : geometryType = geometryType ??
            (kind == LocationKind.line
                ? GisGeometryType.polyline
                : (kind == LocationKind.tree
                    ? GisGeometryType.point
                    : GisGeometryType.polygon));

  /// Returns [geoPoint] if present, otherwise computes the centroid of [boundary].
  GeoPoint? get effectiveCenter {
    if (geoPoint != null) return geoPoint;
    if (boundary.isEmpty) return null;
    double lat = 0;
    double lng = 0;
    for (final pt in boundary) {
      lat += pt.latitude;
      lng += pt.longitude;
    }
    return GeoPoint(
      latitude: lat / boundary.length,
      longitude: lng / boundary.length,
    );
  }

  /// Exports this node as a standard GeoJSON Feature (`Polygon`, `LineString`, or `Point`).
  Map<String, dynamic>? toGeoJsonFeature() {
    if (geometryType == GisGeometryType.polygon && boundary.length >= 3) {
      final ring = [
        ...boundary.map((p) => [p.longitude, p.latitude]),
        [boundary.first.longitude, boundary.first.latitude],
      ];
      return {
        'type': 'Feature',
        'id': id,
        'properties': {
          'name': name,
          'kind': kind.name,
          'geometryType': geometryType.name,
          if (code != null) 'code': code,
          if (speciesOrCrop != null) 'speciesOrCrop': speciesOrCrop,
        },
        'geometry': {
          'type': 'Polygon',
          'coordinates': [ring],
        },
      };
    }
    if (geometryType == GisGeometryType.polyline && boundary.length >= 2) {
      return {
        'type': 'Feature',
        'id': id,
        'properties': {
          'name': name,
          'kind': kind.name,
          'geometryType': geometryType.name,
          if (code != null) 'code': code,
          if (speciesOrCrop != null) 'speciesOrCrop': speciesOrCrop,
        },
        'geometry': {
          'type': 'LineString',
          'coordinates': boundary.map((p) => [p.longitude, p.latitude]).toList(),
        },
      };
    }
    final pt = effectiveCenter;
    if (pt == null) return null;
    return {
      'type': 'Feature',
      'id': id,
      'properties': {
        'name': name,
        'kind': kind.name,
        'geometryType': geometryType.name,
        if (code != null) 'code': code,
        if (speciesOrCrop != null) 'speciesOrCrop': speciesOrCrop,
      },
      'geometry': {
        'type': 'Point',
        'coordinates': [pt.longitude, pt.latitude],
      },
    };
  }

  LocationNode copyWith({
    String? name,
    String? code,
    String? parentId,
    String? zoneId,
    String? subZoneId,
    double? areaSqMeters,
    String? soilType,
    String? speciesOrCrop,
    String? templateId,
    String? templateName,
    Map<String, dynamic>? attributes,
    GisGeometryType? geometryType,
    GeoPoint? geoPoint,
    List<GeoPoint>? boundary,
    String? notes,
    List<String>? tags,
    AuditMetadata? audit,
  }) {
    return LocationNode(
      id: id,
      farmId: farmId,
      kind: kind,
      name: name ?? this.name,
      code: code ?? this.code,
      parentId: parentId ?? this.parentId,
      zoneId: zoneId ?? this.zoneId,
      subZoneId: subZoneId ?? this.subZoneId,
      areaSqMeters: areaSqMeters ?? this.areaSqMeters,
      soilType: soilType ?? this.soilType,
      speciesOrCrop: speciesOrCrop ?? this.speciesOrCrop,
      templateId: templateId ?? this.templateId,
      templateName: templateName ?? this.templateName,
      attributes: attributes ?? this.attributes,
      geometryType: geometryType ?? this.geometryType,
      geoPoint: geoPoint ?? this.geoPoint,
      boundary: boundary ?? this.boundary,
      notes: notes ?? this.notes,
      tags: tags ?? this.tags,
      audit: audit ?? this.audit,
    );
  }

  factory LocationNode.fromMap(Map<String, dynamic> map) {
    final rawKind = map['kind'] as String?;
    final kind = LocationKind.fromString(rawKind);
    final boundary = (map['boundary'] as List<dynamic>?)
            ?.whereType<Map>()
            .map((m) => GeoPoint.fromMap(Map<String, dynamic>.from(m)))
            .toList() ??
        const <GeoPoint>[];
    final parsedGeom = map['geometryType'] != null
        ? GisGeometryType.fromString(map['geometryType'] as String?)
        : (boundary.length >= 3
            ? GisGeometryType.polygon
            : (boundary.length == 2
                ? GisGeometryType.polyline
                : kind.defaultGeometryType));
    // Backward compatibility: map legacy plotId/zoneId to zoneId/subZoneId
    final hasLegacyPlotId = map.containsKey('plotId');
    final resolvedZoneId =
        hasLegacyPlotId ? map['plotId'] as String? : map['zoneId'] as String?;
    final resolvedSubZoneId = hasLegacyPlotId
        ? map['zoneId'] as String?
        : map['subZoneId'] as String?;

    return LocationNode(
      id: map['id'] as String,
      farmId: map['farmId'] as String,
      kind: kind,
      name: map['name'] as String? ?? 'Unnamed Location',
      code: map['code'] as String?,
      parentId: map['parentId'] as String?,
      zoneId: resolvedZoneId,
      subZoneId: resolvedSubZoneId,
      areaSqMeters: (map['areaSqMeters'] as num?)?.toDouble(),
      soilType: map['soilType'] as String?,
      speciesOrCrop: map['speciesOrCrop'] as String?,
      templateId: map['templateId'] as String?,
      templateName: map['templateName'] as String?,
      attributes: map['attributes'] is Map
          ? Map<String, dynamic>.from(map['attributes'] as Map)
          : const {},
      geometryType: parsedGeom,
      geoPoint: map['geoPoint'] is Map
          ? GeoPoint.fromMap(Map<String, dynamic>.from(map['geoPoint'] as Map))
          : null,
      boundary: boundary,
      notes: map['notes'] as String?,
      tags: (map['tags'] as List<dynamic>?)
              ?.map((e) => e.toString())
              .toList() ??
          const [],
      audit: AuditMetadata.fromMap(
        Map<String, dynamic>.from(map['audit'] as Map? ?? const {}),
      ),
    );
  }

  Map<String, dynamic> toMap() => {
        'type': DocType.locationNode,
        'schemaVersion': 2,
        'id': id,
        'farmId': farmId,
        'kind': kind.name,
        'geometryType': geometryType.name,
        'name': name,
        if (code != null) 'code': code,
        if (parentId != null) 'parentId': parentId,
        if (zoneId != null) 'zoneId': zoneId,
        if (subZoneId != null) 'subZoneId': subZoneId,
        if (areaSqMeters != null) 'areaSqMeters': areaSqMeters,
        if (soilType != null) 'soilType': soilType,
        if (speciesOrCrop != null) 'speciesOrCrop': speciesOrCrop,
        if (templateId != null) 'templateId': templateId,
        if (templateName != null) 'templateName': templateName,
        if (attributes.isNotEmpty) 'attributes': attributes,
        if (geoPoint != null) 'geoPoint': geoPoint!.toMap(),
        if (boundary.isNotEmpty)
          'boundary': boundary.map((p) => p.toMap()).toList(),
        if (notes != null) 'notes': notes,
        'tags': tags,
        'audit': audit.toMap(),
      };
}
