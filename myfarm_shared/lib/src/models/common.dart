/// Document type discriminators stored in Couchbase Lite / Couchbase Server.
class DocType {
  static const String farm = 'Farm';
  static const String actor = 'Actor';
  static const String locationNode = 'LocationNode';
  static const String asset = 'Asset';
  static const String task = 'Task';
  static const String taskEvent = 'TaskEvent';
  static const String observation = 'Observation';
  static const String botEvent = 'BotEvent';
  static const String botDefinition = 'BotDefinition';
  static const String activityLog = 'ActivityLog';
  static const String telemetry = 'TelemetryPing';
  static const String structure = 'Structure';
  static const String structureCatalog = 'StructureCatalog';

  static const List<String> allSyncable = [
    farm,
    actor,
    locationNode,
    structure,
    structureCatalog,
    asset,
    task,
    taskEvent,
    observation,
    botEvent,
    botDefinition,
    activityLog,
    telemetry,
  ];
}

/// Identifies whether an actor is a human user, a software bot (automation/scheduler),
/// or a physical autonomous field robot.
enum ActorType {
  human,
  bot,
  robot;

  static ActorType fromString(String? value) {
    return ActorType.values.firstWhere(
      (e) => e.name == value,
      orElse: () => ActorType.human,
    );
  }

  String get displayName => switch (this) {
        ActorType.human => 'Human',
        ActorType.bot => 'Bot',
        ActorType.robot => 'Robot',
      };
}

/// Valid GIS geometry primitives supported across MyFarm's map editor and GeoJSON export.
enum GisGeometryType {
  point,
  polyline,
  polygon;

  static GisGeometryType fromString(String? value) {
    return GisGeometryType.values.firstWhere(
      (e) => e.name == value,
      orElse: () => GisGeometryType.point,
    );
  }

  String get displayName => switch (this) {
        GisGeometryType.point => 'Point',
        GisGeometryType.polyline => 'Polyline',
        GisGeometryType.polygon => 'Polygon',
      };
}

/// Geographic coordinate for placing plots, zones, trees, or field assets.
class GeoPoint {
  final double latitude;
  final double longitude;
  final double? altitude;

  const GeoPoint({
    required this.latitude,
    required this.longitude,
    this.altitude,
  });

  factory GeoPoint.fromMap(Map<String, dynamic> map) {
    return GeoPoint(
      latitude: (map['latitude'] as num).toDouble(),
      longitude: (map['longitude'] as num).toDouble(),
      altitude: (map['altitude'] as num?)?.toDouble(),
    );
  }

  Map<String, dynamic> toMap() => {
        'latitude': latitude,
        'longitude': longitude,
        if (altitude != null) 'altitude': altitude,
      };

  @override
  String toString() =>
      '${latitude.toStringAsFixed(5)}, ${longitude.toStringAsFixed(5)}';
}

/// Audit metadata embedded on every mutable farm document to track
/// which human or robot created/updated it while offline or online.
class AuditMetadata {
  final String createdBy;
  final ActorType createdByType;
  final DateTime createdAt;
  final String updatedBy;
  final ActorType updatedByType;
  final DateTime updatedAt;
  final String? deviceId;

  const AuditMetadata({
    required this.createdBy,
    required this.createdByType,
    required this.createdAt,
    required this.updatedBy,
    required this.updatedByType,
    required this.updatedAt,
    this.deviceId,
  });

  factory AuditMetadata.create({
    required String actorId,
    required ActorType actorType,
    String? deviceId,
    DateTime? now,
  }) {
    final ts = (now ?? DateTime.now()).toUtc();
    return AuditMetadata(
      createdBy: actorId,
      createdByType: actorType,
      createdAt: ts,
      updatedBy: actorId,
      updatedByType: actorType,
      updatedAt: ts,
      deviceId: deviceId,
    );
  }

  AuditMetadata touch({
    required String actorId,
    required ActorType actorType,
    String? deviceId,
    DateTime? now,
  }) {
    return AuditMetadata(
      createdBy: createdBy,
      createdByType: createdByType,
      createdAt: createdAt,
      updatedBy: actorId,
      updatedByType: actorType,
      updatedAt: (now ?? DateTime.now()).toUtc(),
      deviceId: deviceId ?? this.deviceId,
    );
  }

  factory AuditMetadata.fromMap(Map<String, dynamic> map) {
    final now = DateTime.now().toUtc();
    return AuditMetadata(
      createdBy: map['createdBy'] as String? ?? 'system',
      createdByType: ActorType.fromString(map['createdByType'] as String?),
      createdAt: map['createdAt'] != null
          ? DateTime.parse(map['createdAt'] as String).toUtc()
          : now,
      updatedBy: map['updatedBy'] as String? ?? 'system',
      updatedByType: ActorType.fromString(map['updatedByType'] as String?),
      updatedAt: map['updatedAt'] != null
          ? DateTime.parse(map['updatedAt'] as String).toUtc()
          : now,
      deviceId: map['deviceId'] as String?,
    );
  }

  Map<String, dynamic> toMap() => {
        'createdBy': createdBy,
        'createdByType': createdByType.name,
        'createdAt': createdAt.toIso8601String(),
        'updatedBy': updatedBy,
        'updatedByType': updatedByType.name,
        'updatedAt': updatedAt.toIso8601String(),
        if (deviceId != null) 'deviceId': deviceId,
      };
}
