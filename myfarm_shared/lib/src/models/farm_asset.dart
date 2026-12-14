import 'common.dart';

/// Broad categories for organic farm assets that can be placed anywhere in the field.
enum AssetCategory {
  equipment,
  tool,
  machinery,
  inputInventory,
  livestock,
  treeOrCrop,
  sensor,
  robot,
  infrastructure,
  other;

  static AssetCategory fromString(String? value) {
    return AssetCategory.values.firstWhere(
      (e) => e.name == value,
      orElse: () => AssetCategory.other,
    );
  }

  String get displayName => switch (this) {
        AssetCategory.equipment => 'Equipment',
        AssetCategory.tool => 'Tools',
        AssetCategory.machinery => 'Machinery',
        AssetCategory.inputInventory => 'Inputs & Inventory',
        AssetCategory.livestock => 'Livestock',
        AssetCategory.treeOrCrop => 'Trees & Crops',
        AssetCategory.sensor => 'Sensors',
        AssetCategory.robot => 'Robots',
        AssetCategory.infrastructure => 'Infrastructure',
        AssetCategory.other => 'Other',
      };
}

/// Distinguishes permanent/fixed assets that can be anchored to the farm GIS map
/// (e.g., borewell, pump house, compost pit, greenhouse, solar fence) from mobile
/// assets (e.g., tillers, tools, robots, livestock, bagged inputs).
enum AssetMobility {
  immovable,
  movable;

  static AssetMobility fromString(
    String? value, {
    AssetCategory? fallbackCategory,
  }) {
    if (value != null) {
      return AssetMobility.values.firstWhere(
        (e) => e.name == value,
        orElse: () => defaultForCategory(fallbackCategory),
      );
    }
    return defaultForCategory(fallbackCategory);
  }

  static AssetMobility defaultForCategory(AssetCategory? category) =>
      switch (category) {
        AssetCategory.infrastructure ||
        AssetCategory.treeOrCrop =>
          AssetMobility.immovable,
        _ => AssetMobility.movable,
      };

  String get displayName => switch (this) {
        AssetMobility.immovable => 'Immovable',
        AssetMobility.movable => 'Movable',
      };
}

enum AssetStatus {
  active,
  inUse,
  maintenance,
  lowStock,
  depleted,
  retired;

  static AssetStatus fromString(String? value) {
    return AssetStatus.values.firstWhere(
      (e) => e.name == value,
      orElse: () => AssetStatus.active,
    );
  }

  String get displayName => switch (this) {
        AssetStatus.active => 'Active',
        AssetStatus.inUse => 'In Use',
        AssetStatus.maintenance => 'Maintenance',
        AssetStatus.lowStock => 'Low Stock',
        AssetStatus.depleted => 'Depleted',
        AssetStatus.retired => 'Retired',
      };
}

/// Flexible placement for any asset: can reference a node in the spatial hierarchy
/// (Zone -> Sub-Zone -> Bed/Tree) AND/OR carry a free field GPS coordinate or label.
class AssetPlacement {
  final String? locationNodeId;
  final String? zoneId;
  final String? subZoneId;
  final GeoPoint? geoPoint;
  final String? fieldLabel;

  const AssetPlacement({
    this.locationNodeId,
    this.zoneId,
    this.subZoneId,
    this.geoPoint,
    this.fieldLabel,
  });

  bool get isUnplaced =>
      locationNodeId == null &&
      zoneId == null &&
      subZoneId == null &&
      geoPoint == null &&
      (fieldLabel == null || fieldLabel!.isEmpty);

  AssetPlacement copyWith({
    String? locationNodeId,
    String? zoneId,
    String? subZoneId,
    GeoPoint? geoPoint,
    String? fieldLabel,
  }) {
    return AssetPlacement(
      locationNodeId: locationNodeId ?? this.locationNodeId,
      zoneId: zoneId ?? this.zoneId,
      subZoneId: subZoneId ?? this.subZoneId,
      geoPoint: geoPoint ?? this.geoPoint,
      fieldLabel: fieldLabel ?? this.fieldLabel,
    );
  }

  factory AssetPlacement.fromMap(Map<String, dynamic> map) {
    final hasLegacyPlotId = map.containsKey('plotId');
    return AssetPlacement(
      locationNodeId: map['locationNodeId'] as String?,
      zoneId:
          hasLegacyPlotId ? map['plotId'] as String? : map['zoneId'] as String?,
      subZoneId: hasLegacyPlotId
          ? map['zoneId'] as String?
          : map['subZoneId'] as String?,
      geoPoint: map['geoPoint'] is Map
          ? GeoPoint.fromMap(Map<String, dynamic>.from(map['geoPoint'] as Map))
          : null,
      fieldLabel: map['fieldLabel'] as String?,
    );
  }

  Map<String, dynamic> toMap() => {
        if (locationNodeId != null) 'locationNodeId': locationNodeId,
        if (zoneId != null) 'zoneId': zoneId,
        if (subZoneId != null) 'subZoneId': subZoneId,
        if (geoPoint != null) 'geoPoint': geoPoint!.toMap(),
        if (fieldLabel != null) 'fieldLabel': fieldLabel,
      };
}

/// Polymorphic organic farm asset placed anywhere in the field.
class FarmAsset {
  final String id;
  final String farmId;
  final String name;
  final String? code;
  final AssetCategory category;
  final AssetMobility mobility;
  final AssetStatus status;
  final AssetPlacement placement;
  final double? quantity;
  final String? unit;
  final String? assignedActorId;
  final String? notes;
  final List<String> tags;
  final Map<String, dynamic> attributes;
  final AuditMetadata audit;

  const FarmAsset({
    required this.id,
    required this.farmId,
    required this.name,
    this.code,
    required this.category,
    this.mobility = AssetMobility.movable,
    this.status = AssetStatus.active,
    this.placement = const AssetPlacement(),
    this.quantity,
    this.unit,
    this.assignedActorId,
    this.notes,
    this.tags = const [],
    this.attributes = const {},
    required this.audit,
  });

  bool get isImmovable => mobility == AssetMobility.immovable;
  bool get isMovable => mobility == AssetMobility.movable;

  FarmAsset copyWith({
    String? name,
    String? code,
    AssetCategory? category,
    AssetMobility? mobility,
    AssetStatus? status,
    AssetPlacement? placement,
    double? quantity,
    String? unit,
    String? assignedActorId,
    String? notes,
    List<String>? tags,
    Map<String, dynamic>? attributes,
    AuditMetadata? audit,
  }) {
    return FarmAsset(
      id: id,
      farmId: farmId,
      name: name ?? this.name,
      code: code ?? this.code,
      category: category ?? this.category,
      mobility: mobility ?? this.mobility,
      status: status ?? this.status,
      placement: placement ?? this.placement,
      quantity: quantity ?? this.quantity,
      unit: unit ?? this.unit,
      assignedActorId: assignedActorId ?? this.assignedActorId,
      notes: notes ?? this.notes,
      tags: tags ?? this.tags,
      attributes: attributes ?? this.attributes,
      audit: audit ?? this.audit,
    );
  }

  factory FarmAsset.fromMap(Map<String, dynamic> map) {
    final category = AssetCategory.fromString(map['category'] as String?);
    return FarmAsset(
      id: map['id'] as String,
      farmId: map['farmId'] as String,
      name: map['name'] as String? ?? 'Unnamed Asset',
      code: map['code'] as String?,
      category: category,
      mobility: AssetMobility.fromString(
        map['mobility'] as String?,
        fallbackCategory: category,
      ),
      status: AssetStatus.fromString(map['status'] as String?),
      placement: map['placement'] is Map
          ? AssetPlacement.fromMap(
              Map<String, dynamic>.from(map['placement'] as Map),
            )
          : const AssetPlacement(),
      quantity: (map['quantity'] as num?)?.toDouble(),
      unit: map['unit'] as String?,
      assignedActorId: map['assignedActorId'] as String?,
      notes: map['notes'] as String?,
      tags: (map['tags'] as List<dynamic>?)
              ?.map((e) => e.toString())
              .toList() ??
          const [],
      attributes: map['attributes'] is Map
          ? Map<String, dynamic>.from(map['attributes'] as Map)
          : const {},
      audit: AuditMetadata.fromMap(
        Map<String, dynamic>.from(map['audit'] as Map? ?? const {}),
      ),
    );
  }

  Map<String, dynamic> toMap() => {
        'type': DocType.asset,
        'schemaVersion': 2,
        'id': id,
        'farmId': farmId,
        'name': name,
        if (code != null) 'code': code,
        'category': category.name,
        'mobility': mobility.name,
        'status': status.name,
        'placement': placement.toMap(),
        if (placement.locationNodeId != null)
          'locationNodeId': placement.locationNodeId,
        if (placement.zoneId != null) 'zoneId': placement.zoneId,
        if (placement.subZoneId != null) 'subZoneId': placement.subZoneId,
        if (quantity != null) 'quantity': quantity,
        if (unit != null) 'unit': unit,
        if (assignedActorId != null) 'assignedActorId': assignedActorId,
        if (notes != null) 'notes': notes,
        'tags': tags,
        'attributes': attributes,
        'audit': audit.toMap(),
      };
}
