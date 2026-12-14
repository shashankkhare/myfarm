import 'common.dart';

/// Definition of a structure type stored inside the farm's global
/// [StructureCatalog] JSON document (`structure_catalog_<farmId>`).
class StructureTypeDef {
  final String typeId;
  final String name;
  final String? description;
  final GisGeometryType geometryType;
  final int colorValue;
  /// Global default field names & values for this structure type.
  final Map<String, dynamic> defaultFieldValues;
  final bool isPredefined;

  const StructureTypeDef({
    required this.typeId,
    required this.name,
    this.description,
    required this.geometryType,
    this.colorValue = 0xFF7B4B2A,
    this.defaultFieldValues = const {},
    this.isPredefined = false,
  });

  factory StructureTypeDef.fromMap(String typeId, Map<String, dynamic> map) {
    return StructureTypeDef(
      typeId: map['typeId'] as String? ?? typeId,
      name: map['name'] as String? ?? typeId,
      description: map['description'] as String?,
      geometryType: GisGeometryType.fromString(map['geometryType'] as String?),
      colorValue: (map['colorValue'] as num?)?.toInt() ?? 0xFF7B4B2A,
      defaultFieldValues: map['defaultFieldValues'] is Map
          ? Map<String, dynamic>.from(map['defaultFieldValues'] as Map)
          : const {},
      isPredefined: map['isPredefined'] as bool? ?? false,
    );
  }

  Map<String, dynamic> toMap() => {
        'typeId': typeId,
        'name': name,
        if (description != null) 'description': description,
        'geometryType': geometryType.name,
        'colorValue': colorValue,
        'defaultFieldValues': defaultFieldValues,
        'isPredefined': isPredefined,
      };
}

/// Global JSON catalog document (`structure_catalog_<farmId>`) holding all
/// predefined and user-defined structure types and their default field values.
class StructureCatalog {
  final String id;
  final String farmId;
  final Map<String, StructureTypeDef> types;
  final AuditMetadata audit;

  const StructureCatalog({
    required this.id,
    required this.farmId,
    required this.types,
    required this.audit,
  });

  static String docIdFor(String farmId) => 'structure_catalog_$farmId';

  StructureTypeDef? typeById(String typeId) => types[typeId];

  StructureCatalog withType(StructureTypeDef def, AuditMetadata newAudit) {
    return StructureCatalog(
      id: id,
      farmId: farmId,
      types: {...types, def.typeId: def},
      audit: newAudit,
    );
  }

  StructureCatalog withoutType(String typeId, AuditMetadata newAudit) {
    final next = Map<String, StructureTypeDef>.from(types)..remove(typeId);
    return StructureCatalog(
      id: id,
      farmId: farmId,
      types: next,
      audit: newAudit,
    );
  }

  factory StructureCatalog.defaults(String farmId) {
    final audit = AuditMetadata.create(
      actorId: 'system',
      actorType: ActorType.human,
    );
    const predefined = [
      StructureTypeDef(
        typeId: 'raised_bed',
        name: 'Raised Bed',
        description: 'Organic raised growing bed for vegetables or herbs',
        geometryType: GisGeometryType.polygon,
        colorValue: 0xFF7B4B2A,
        defaultFieldValues: {
          'mulchType': 'Dry Leaves',
          'soilMix': 'Compost + Loam',
          'irrigation': 'Drip',
        },
        isPredefined: true,
      ),
      StructureTypeDef(
        typeId: 'vertical_wall',
        name: 'Vertical Wall / Trellis',
        description: 'Vertical growing wall, creeper trellis, or living fence',
        geometryType: GisGeometryType.polyline,
        colorValue: 0xFF2E7D32,
        defaultFieldValues: {
          'heightM': 2.0,
          'material': 'Bamboo & Wire',
          'orientation': 'North-South',
        },
        isPredefined: true,
      ),
      StructureTypeDef(
        typeId: 'bamboo_structure',
        name: 'Bamboo Structure / Mandap',
        description: 'Bamboo trellis arch, shade frame, or organic pergola',
        geometryType: GisGeometryType.polygon,
        colorValue: 0xFF9E7B2F,
        defaultFieldValues: {
          'heightM': 2.5,
          'bambooSpecies': 'Bambusa balcooa',
          'treated': true,
        },
        isPredefined: true,
      ),
      StructureTypeDef(
        typeId: 'compost_pit',
        name: 'Compost Pit / Vermi Bed',
        description: 'Composting bay, vermicompost pit, or bio-digester',
        geometryType: GisGeometryType.polygon,
        colorValue: 0xFF5D4037,
        defaultFieldValues: {
          'capacityKg': 500,
          'compostMethod': 'Vermicompost',
        },
        isPredefined: true,
      ),
      StructureTypeDef(
        typeId: 'shade_house',
        name: 'Shade Net / Polyhouse',
        description: 'Protected nursery or shade-net cultivation structure',
        geometryType: GisGeometryType.polygon,
        colorValue: 0xFF00695C,
        defaultFieldValues: {
          'shadePercent': 50,
          'heightM': 3.0,
        },
        isPredefined: true,
      ),
      StructureTypeDef(
        typeId: 'water_feature',
        name: 'Water Tank / Pond / Swale',
        description: 'Rainwater harvesting pond, contour swale, or tank',
        geometryType: GisGeometryType.polygon,
        colorValue: 0xFF1565C0,
        defaultFieldValues: {
          'capacityLiters': 10000,
          'depthM': 2.0,
        },
        isPredefined: true,
      ),
    ];

    return StructureCatalog(
      id: docIdFor(farmId),
      farmId: farmId,
      types: {for (final d in predefined) d.typeId: d},
      audit: audit,
    );
  }

  factory StructureCatalog.fromMap(Map<String, dynamic> map) {
    final farmId = map['farmId'] as String? ?? 'default';
    final defaults = StructureCatalog.defaults(farmId);
    final rawTypes = map['types'] is Map
        ? Map<String, dynamic>.from(map['types'] as Map)
        : const <String, dynamic>{};

    final merged = Map<String, StructureTypeDef>.from(defaults.types);
    for (final entry in rawTypes.entries) {
      if (entry.value is Map) {
        merged[entry.key] = StructureTypeDef.fromMap(
          entry.key,
          Map<String, dynamic>.from(entry.value as Map),
        );
      }
    }

    return StructureCatalog(
      id: map['id'] as String? ?? docIdFor(farmId),
      farmId: farmId,
      types: merged,
      audit: AuditMetadata.fromMap(
        Map<String, dynamic>.from(map['audit'] as Map? ?? const {}),
      ),
    );
  }

  Map<String, dynamic> toMap() => {
        'type': DocType.structureCatalog,
        'schemaVersion': 1,
        'id': id,
        'farmId': farmId,
        'types': {
          for (final entry in types.entries) entry.key: entry.value.toMap(),
        },
        'audit': audit.toMap(),
      };
}

/// Geometry payload embedded on a [FarmStructure] document.
class StructureGeometry {
  final GisGeometryType type;
  final GeoPoint? point;
  final List<GeoPoint> coordinates;

  const StructureGeometry({
    required this.type,
    this.point,
    this.coordinates = const [],
  });

  GeoPoint? get effectiveCenter {
    if (point != null) return point;
    if (coordinates.isEmpty) return null;
    double lat = 0;
    double lng = 0;
    for (final p in coordinates) {
      lat += p.latitude;
      lng += p.longitude;
    }
    return GeoPoint(
      latitude: lat / coordinates.length,
      longitude: lng / coordinates.length,
    );
  }

  factory StructureGeometry.fromMap(Map<String, dynamic> map) {
    return StructureGeometry(
      type: GisGeometryType.fromString(map['type'] as String?),
      point: map['point'] is Map
          ? GeoPoint.fromMap(Map<String, dynamic>.from(map['point'] as Map))
          : null,
      coordinates: (map['coordinates'] as List<dynamic>?)
              ?.whereType<Map>()
              .map((m) => GeoPoint.fromMap(Map<String, dynamic>.from(m)))
              .toList() ??
          const [],
    );
  }

  Map<String, dynamic> toMap() => {
        'type': type.name,
        if (point != null) 'point': point!.toMap(),
        if (coordinates.isNotEmpty)
          'coordinates': coordinates.map((p) => p.toMap()).toList(),
      };
}

/// A placed farm structure document carrying `typeId` (referencing
/// [StructureCatalog]), `geometry`, and optional instance `fieldValues` overrides.
class FarmStructure {
  final String id;
  final String farmId;
  final String typeId;
  final String name;
  final String? code;
  final String? zoneId;
  final String? subZoneId;
  final StructureGeometry geometry;
  final double? areaSqMeters;
  final double? lengthMeters;
  /// Per-instance overrides merged on top of the global catalog's `defaultFieldValues`.
  final Map<String, dynamic> fieldValues;
  final AuditMetadata audit;

  const FarmStructure({
    required this.id,
    required this.farmId,
    required this.typeId,
    required this.name,
    this.code,
    this.zoneId,
    this.subZoneId,
    required this.geometry,
    this.areaSqMeters,
    this.lengthMeters,
    this.fieldValues = const {},
    required this.audit,
  });

  /// Resolves effective field values by combining global catalog defaults with
  /// per-instance overrides.
  Map<String, dynamic> resolvedFieldValues(StructureCatalog catalog) {
    final defaults = catalog.typeById(typeId)?.defaultFieldValues ?? const {};
    return {...defaults, ...fieldValues};
  }

  Map<String, dynamic>? toGeoJsonFeature(StructureCatalog catalog) {
    final typeName = catalog.typeById(typeId)?.name ?? typeId;
    final props = {
      'name': name,
      'typeId': typeId,
      'structureType': typeName,
      'geometryType': geometry.type.name,
      if (code != null) 'code': code,
      ...resolvedFieldValues(catalog),
    };

    if (geometry.type == GisGeometryType.polygon &&
        geometry.coordinates.length >= 3) {
      final ring = [
        ...geometry.coordinates.map((p) => [p.longitude, p.latitude]),
        [geometry.coordinates.first.longitude, geometry.coordinates.first.latitude],
      ];
      return {
        'type': 'Feature',
        'id': id,
        'properties': props,
        'geometry': {
          'type': 'Polygon',
          'coordinates': [ring],
        },
      };
    }
    if (geometry.type == GisGeometryType.polyline &&
        geometry.coordinates.length >= 2) {
      return {
        'type': 'Feature',
        'id': id,
        'properties': props,
        'geometry': {
          'type': 'LineString',
          'coordinates':
              geometry.coordinates.map((p) => [p.longitude, p.latitude]).toList(),
        },
      };
    }
    final pt = geometry.effectiveCenter;
    if (pt == null) return null;
    return {
      'type': 'Feature',
      'id': id,
      'properties': props,
      'geometry': {
        'type': 'Point',
        'coordinates': [pt.longitude, pt.latitude],
      },
    };
  }

  FarmStructure copyWith({
    String? name,
    String? code,
    String? zoneId,
    String? subZoneId,
    StructureGeometry? geometry,
    double? areaSqMeters,
    double? lengthMeters,
    Map<String, dynamic>? fieldValues,
    AuditMetadata? audit,
  }) {
    return FarmStructure(
      id: id,
      farmId: farmId,
      typeId: typeId,
      name: name ?? this.name,
      code: code ?? this.code,
      zoneId: zoneId ?? this.zoneId,
      subZoneId: subZoneId ?? this.subZoneId,
      geometry: geometry ?? this.geometry,
      areaSqMeters: areaSqMeters ?? this.areaSqMeters,
      lengthMeters: lengthMeters ?? this.lengthMeters,
      fieldValues: fieldValues ?? this.fieldValues,
      audit: audit ?? this.audit,
    );
  }

  factory FarmStructure.fromMap(Map<String, dynamic> map) {
    return FarmStructure(
      id: map['id'] as String,
      farmId: map['farmId'] as String,
      typeId: map['typeId'] as String? ?? 'raised_bed',
      name: map['name'] as String? ?? 'Unnamed Structure',
      code: map['code'] as String?,
      zoneId: map['zoneId'] as String?,
      subZoneId: map['subZoneId'] as String?,
      geometry: map['geometry'] is Map
          ? StructureGeometry.fromMap(
              Map<String, dynamic>.from(map['geometry'] as Map),
            )
          : const StructureGeometry(type: GisGeometryType.point),
      areaSqMeters: (map['areaSqMeters'] as num?)?.toDouble(),
      lengthMeters: (map['lengthMeters'] as num?)?.toDouble(),
      fieldValues: map['fieldValues'] is Map
          ? Map<String, dynamic>.from(map['fieldValues'] as Map)
          : const {},
      audit: AuditMetadata.fromMap(
        Map<String, dynamic>.from(map['audit'] as Map? ?? const {}),
      ),
    );
  }

  Map<String, dynamic> toMap() => {
        'type': DocType.structure,
        'schemaVersion': 1,
        'id': id,
        'farmId': farmId,
        'typeId': typeId,
        'name': name,
        if (code != null) 'code': code,
        if (zoneId != null) 'zoneId': zoneId,
        if (subZoneId != null) 'subZoneId': subZoneId,
        'geometry': geometry.toMap(),
        if (areaSqMeters != null) 'areaSqMeters': areaSqMeters,
        if (lengthMeters != null) 'lengthMeters': lengthMeters,
        if (fieldValues.isNotEmpty) 'fieldValues': fieldValues,
        'audit': audit.toMap(),
      };
}
