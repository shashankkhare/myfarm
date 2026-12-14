import 'common.dart';

/// Immutable, append-only audit & activity log entry.
/// Using append-only documents avoids merge conflicts when multiple humans,
/// bots, and robots record field events offline before syncing to the farm server.
class ActivityLog {
  final String id;
  final String farmId;
  final String actorId;
  final String actorName;
  final ActorType actorType;
  final String action;
  final String targetType;
  final String targetId;
  final String summary;
  final DateTime timestamp;
  final GeoPoint? geoPoint;
  final String? deviceId;
  final Map<String, dynamic> payload;

  const ActivityLog({
    required this.id,
    required this.farmId,
    required this.actorId,
    required this.actorName,
    required this.actorType,
    required this.action,
    required this.targetType,
    required this.targetId,
    required this.summary,
    required this.timestamp,
    this.geoPoint,
    this.deviceId,
    this.payload = const {},
  });

  factory ActivityLog.fromMap(Map<String, dynamic> map) {
    return ActivityLog(
      id: map['id'] as String,
      farmId: map['farmId'] as String,
      actorId: map['actorId'] as String? ?? 'system',
      actorName: map['actorName'] as String? ?? 'System',
      actorType: ActorType.fromString(map['actorType'] as String?),
      action: map['action'] as String? ?? 'event',
      targetType: map['targetType'] as String? ?? 'Farm',
      targetId: map['targetId'] as String? ?? '',
      summary: map['summary'] as String? ?? '',
      timestamp: map['timestamp'] != null
          ? DateTime.parse(map['timestamp'] as String).toUtc()
          : DateTime.now().toUtc(),
      geoPoint: map['geoPoint'] is Map
          ? GeoPoint.fromMap(Map<String, dynamic>.from(map['geoPoint'] as Map))
          : null,
      deviceId: map['deviceId'] as String?,
      payload: map['payload'] is Map
          ? Map<String, dynamic>.from(map['payload'] as Map)
          : const {},
    );
  }

  Map<String, dynamic> toMap() => {
        'type': DocType.activityLog,
        'schemaVersion': 1,
        'id': id,
        'farmId': farmId,
        'actorId': actorId,
        'actorName': actorName,
        'actorType': actorType.name,
        'action': action,
        'targetType': targetType,
        'targetId': targetId,
        'summary': summary,
        'timestamp': timestamp.toIso8601String(),
        if (geoPoint != null) 'geoPoint': geoPoint!.toMap(),
        if (deviceId != null) 'deviceId': deviceId,
        'payload': payload,
      };
}
