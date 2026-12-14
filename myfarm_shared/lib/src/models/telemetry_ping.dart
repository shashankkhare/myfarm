import 'common.dart';

/// How a moving actor or asset's position on the farm was determined.
enum TrackingSource {
  gps,
  camera,
  beacon,
  manual;

  static TrackingSource fromString(String? value) {
    return TrackingSource.values.firstWhere(
      (e) => e.name == value,
      orElse: () => TrackingSource.gps,
    );
  }

  String get displayName => switch (this) {
        TrackingSource.gps => 'GPS / RTK',
        TrackingSource.camera => 'Camera Vision',
        TrackingSource.beacon => 'Local Beacon / UWB',
        TrackingSource.manual => 'Manual Pin',
      };
}

/// Latest live position for a moving farm entity (human, robot, tractor,
/// livestock herd, etc.) reported via GPS, field camera vision, or local beacon.
/// Stored as one document per tracked target (`telemetry_<targetId>`) so LAN
/// replication stays lightweight and conflict-friendly.
class TelemetryPing {
  final String id;
  final String farmId;
  final String targetType; // 'Actor' or 'Asset'
  final String targetId;
  final String label;
  final ActorType? actorType;
  final GeoPoint geoPoint;
  final TrackingSource source;
  final String? sourceDeviceId; // e.g., camera ID or rover GPS unit
  final double? headingDegrees;
  final double? speedMps;
  final double? accuracyMeters;
  final double? batteryPercent;
  final DateTime timestamp;

  const TelemetryPing({
    required this.id,
    required this.farmId,
    required this.targetType,
    required this.targetId,
    required this.label,
    this.actorType,
    required this.geoPoint,
    this.source = TrackingSource.gps,
    this.sourceDeviceId,
    this.headingDegrees,
    this.speedMps,
    this.accuracyMeters,
    this.batteryPercent,
    required this.timestamp,
  });

  static String docIdFor(String targetId) => 'telemetry_$targetId';

  factory TelemetryPing.fromMap(Map<String, dynamic> map) {
    return TelemetryPing(
      id: map['id'] as String,
      farmId: map['farmId'] as String,
      targetType: map['targetType'] as String? ?? DocType.asset,
      targetId: map['targetId'] as String? ?? '',
      label: map['label'] as String? ?? 'Tracked Entity',
      actorType: map['actorType'] != null
          ? ActorType.fromString(map['actorType'] as String?)
          : null,
      geoPoint: GeoPoint.fromMap(
        Map<String, dynamic>.from(map['geoPoint'] as Map),
      ),
      source: TrackingSource.fromString(map['source'] as String?),
      sourceDeviceId: map['sourceDeviceId'] as String?,
      headingDegrees: (map['headingDegrees'] as num?)?.toDouble(),
      speedMps: (map['speedMps'] as num?)?.toDouble(),
      accuracyMeters: (map['accuracyMeters'] as num?)?.toDouble(),
      batteryPercent: (map['batteryPercent'] as num?)?.toDouble(),
      timestamp: map['timestamp'] != null
          ? DateTime.parse(map['timestamp'] as String).toUtc()
          : DateTime.now().toUtc(),
    );
  }

  Map<String, dynamic> toMap() => {
        'type': DocType.telemetry,
        'schemaVersion': 1,
        'id': id,
        'farmId': farmId,
        'targetType': targetType,
        'targetId': targetId,
        'label': label,
        if (actorType != null) 'actorType': actorType!.name,
        'geoPoint': geoPoint.toMap(),
        'source': source.name,
        if (sourceDeviceId != null) 'sourceDeviceId': sourceDeviceId,
        if (headingDegrees != null) 'headingDegrees': headingDegrees,
        if (speedMps != null) 'speedMps': speedMps,
        if (accuracyMeters != null) 'accuracyMeters': accuracyMeters,
        if (batteryPercent != null) 'batteryPercent': batteryPercent,
        'timestamp': timestamp.toIso8601String(),
      };
}
