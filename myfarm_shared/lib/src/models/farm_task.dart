import 'common.dart';

enum TaskStatus {
  todo,
  inProgress,
  blocked,
  done;

  static TaskStatus fromString(String? value) {
    return TaskStatus.values.firstWhere(
      (e) => e.name == value,
      orElse: () => TaskStatus.todo,
    );
  }

  String get displayName => switch (this) {
        TaskStatus.todo => 'To Do',
        TaskStatus.inProgress => 'In Progress',
        TaskStatus.blocked => 'Blocked',
        TaskStatus.done => 'Done',
      };
}

enum TaskPriority {
  low,
  medium,
  high,
  urgent;

  static TaskPriority fromString(String? value) {
    return TaskPriority.values.firstWhere(
      (e) => e.name == value,
      orElse: () => TaskPriority.medium,
    );
  }

  String get displayName => switch (this) {
        TaskPriority.low => 'Low',
        TaskPriority.medium => 'Medium',
        TaskPriority.high => 'High',
        TaskPriority.urgent => 'Urgent',
      };
}

/// A maintenance, field work, or automated mission task assignable to a human,
/// software bot, or physical robot.
class FarmTask {
  final String id;
  final String farmId;
  final String title;
  final String? description;
  final TaskStatus status;
  final TaskPriority priority;
  final String? assetId;
  final String? locationNodeId;
  final String? assignedActorId;
  final ActorType? assignedActorType;
  final DateTime? dueDate;
  final DateTime? completedAt;
  final AuditMetadata audit;

  const FarmTask({
    required this.id,
    required this.farmId,
    required this.title,
    this.description,
    this.status = TaskStatus.todo,
    this.priority = TaskPriority.medium,
    this.assetId,
    this.locationNodeId,
    this.assignedActorId,
    this.assignedActorType,
    this.dueDate,
    this.completedAt,
    required this.audit,
  });

  FarmTask copyWith({
    String? title,
    String? description,
    TaskStatus? status,
    TaskPriority? priority,
    String? assetId,
    String? locationNodeId,
    String? assignedActorId,
    ActorType? assignedActorType,
    DateTime? dueDate,
    DateTime? completedAt,
    AuditMetadata? audit,
  }) {
    return FarmTask(
      id: id,
      farmId: farmId,
      title: title ?? this.title,
      description: description ?? this.description,
      status: status ?? this.status,
      priority: priority ?? this.priority,
      assetId: assetId ?? this.assetId,
      locationNodeId: locationNodeId ?? this.locationNodeId,
      assignedActorId: assignedActorId ?? this.assignedActorId,
      assignedActorType: assignedActorType ?? this.assignedActorType,
      dueDate: dueDate ?? this.dueDate,
      completedAt: completedAt ?? this.completedAt,
      audit: audit ?? this.audit,
    );
  }

  factory FarmTask.fromMap(Map<String, dynamic> map) {
    return FarmTask(
      id: map['id'] as String,
      farmId: map['farmId'] as String,
      title: map['title'] as String? ?? 'Untitled Task',
      description: map['description'] as String?,
      status: TaskStatus.fromString(map['status'] as String?),
      priority: TaskPriority.fromString(map['priority'] as String?),
      assetId: map['assetId'] as String?,
      locationNodeId: map['locationNodeId'] as String?,
      assignedActorId: map['assignedActorId'] as String?,
      assignedActorType: map['assignedActorType'] != null
          ? ActorType.fromString(map['assignedActorType'] as String?)
          : null,
      dueDate: map['dueDate'] != null
          ? DateTime.parse(map['dueDate'] as String).toUtc()
          : null,
      completedAt: map['completedAt'] != null
          ? DateTime.parse(map['completedAt'] as String).toUtc()
          : null,
      audit: AuditMetadata.fromMap(
        Map<String, dynamic>.from(map['audit'] as Map? ?? const {}),
      ),
    );
  }

  Map<String, dynamic> toMap() => {
        'type': DocType.task,
        'schemaVersion': 1,
        'id': id,
        'farmId': farmId,
        'title': title,
        if (description != null) 'description': description,
        'status': status.name,
        'priority': priority.name,
        if (assetId != null) 'assetId': assetId,
        if (locationNodeId != null) 'locationNodeId': locationNodeId,
        if (assignedActorId != null) 'assignedActorId': assignedActorId,
        if (assignedActorType != null)
          'assignedActorType': assignedActorType!.name,
        if (dueDate != null) 'dueDate': dueDate!.toIso8601String(),
        if (completedAt != null) 'completedAt': completedAt!.toIso8601String(),
        'audit': audit.toMap(),
      };
}

/// Lifecycle events appended by Humans, Bots, or Robots onto a [FarmTask]
/// without mutating the Admin's [FarmTask] document (zero offline conflicts).
enum TaskEventType {
  claimed,
  started,
  progress,
  blocked,
  completed;

  static TaskEventType fromString(String? value) {
    return TaskEventType.values.firstWhere(
      (e) => e.name == value,
      orElse: () => TaskEventType.progress,
    );
  }

  TaskStatus get resultingStatus => switch (this) {
        TaskEventType.claimed => TaskStatus.inProgress,
        TaskEventType.started => TaskStatus.inProgress,
        TaskEventType.progress => TaskStatus.inProgress,
        TaskEventType.blocked => TaskStatus.blocked,
        TaskEventType.completed => TaskStatus.done,
      };

  String get displayName => switch (this) {
        TaskEventType.claimed => 'Claimed',
        TaskEventType.started => 'Started',
        TaskEventType.progress => 'Progress Update',
        TaskEventType.blocked => 'Blocked',
        TaskEventType.completed => 'Completed',
      };
}

/// Immutable, append-only task status/progress event written offline by an actor.
class TaskEvent {
  final String id;
  final String farmId;
  final String taskId;
  final String actorId;
  final String actorName;
  final ActorType actorType;
  final TaskEventType eventType;
  final String? notes;
  final GeoPoint? geoPoint;
  final DateTime timestamp;

  const TaskEvent({
    required this.id,
    required this.farmId,
    required this.taskId,
    required this.actorId,
    required this.actorName,
    required this.actorType,
    required this.eventType,
    this.notes,
    this.geoPoint,
    required this.timestamp,
  });

  factory TaskEvent.fromMap(Map<String, dynamic> map) {
    return TaskEvent(
      id: map['id'] as String,
      farmId: map['farmId'] as String,
      taskId: map['taskId'] as String? ?? '',
      actorId: map['actorId'] as String? ?? 'system',
      actorName: map['actorName'] as String? ?? 'Actor',
      actorType: ActorType.fromString(map['actorType'] as String?),
      eventType: TaskEventType.fromString(map['eventType'] as String?),
      notes: map['notes'] as String?,
      geoPoint: map['geoPoint'] is Map
          ? GeoPoint.fromMap(Map<String, dynamic>.from(map['geoPoint'] as Map))
          : null,
      timestamp: map['timestamp'] != null
          ? DateTime.parse(map['timestamp'] as String).toUtc()
          : DateTime.now().toUtc(),
    );
  }

  Map<String, dynamic> toMap() => {
        'type': DocType.taskEvent,
        'schemaVersion': 1,
        'id': id,
        'farmId': farmId,
        'taskId': taskId,
        'actorId': actorId,
        'actorName': actorName,
        'actorType': actorType.name,
        'eventType': eventType.name,
        if (notes != null) 'notes': notes,
        if (geoPoint != null) 'geoPoint': geoPoint!.toMap(),
        'timestamp': timestamp.toIso8601String(),
      };
}
