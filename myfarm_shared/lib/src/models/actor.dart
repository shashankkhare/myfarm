import 'common.dart';

enum ActorRole {
  admin,
  manager,
  worker,
  bot,
  robot;

  static ActorRole fromString(String? value) {
    return ActorRole.values.firstWhere(
      (e) => e.name == value,
      orElse: () => ActorRole.worker,
    );
  }

  String get displayName => switch (this) {
        ActorRole.admin => 'Admin',
        ActorRole.manager => 'Farm Manager',
        ActorRole.worker => 'Field Worker',
        ActorRole.bot => 'Software Bot',
        ActorRole.robot => 'Autonomous Robot',
      };
}

/// Represents a human farm user, a software bot, or a physical autonomous robot
/// created by an Admin to sync with the on-farm central Couchbase database.
class Actor {
  final String id;
  final String farmId;
  final String name;
  final ActorType actorType;
  final ActorRole role;
  final bool active;
  final List<String> capabilities;
  final String? hardwareId;
  final DateTime? lastSeenAt;
  final AuditMetadata audit;

  const Actor({
    required this.id,
    required this.farmId,
    required this.name,
    required this.actorType,
    required this.role,
    this.active = true,
    this.capabilities = const [],
    this.hardwareId,
    this.lastSeenAt,
    required this.audit,
  });

  bool get isAdmin => role == ActorRole.admin;
  bool get isBot => actorType == ActorType.bot;
  bool get isRobot => actorType == ActorType.robot;

  Actor copyWith({
    String? name,
    ActorRole? role,
    bool? active,
    List<String>? capabilities,
    String? hardwareId,
    DateTime? lastSeenAt,
    AuditMetadata? audit,
  }) {
    return Actor(
      id: id,
      farmId: farmId,
      name: name ?? this.name,
      actorType: actorType,
      role: role ?? this.role,
      active: active ?? this.active,
      capabilities: capabilities ?? this.capabilities,
      hardwareId: hardwareId ?? this.hardwareId,
      lastSeenAt: lastSeenAt ?? this.lastSeenAt,
      audit: audit ?? this.audit,
    );
  }

  factory Actor.fromMap(Map<String, dynamic> map) {
    return Actor(
      id: map['id'] as String,
      farmId: map['farmId'] as String,
      name: map['name'] as String? ?? 'Unnamed Actor',
      actorType: ActorType.fromString(map['actorType'] as String?),
      role: ActorRole.fromString(map['role'] as String?),
      active: map['active'] as bool? ?? true,
      capabilities: (map['capabilities'] as List<dynamic>?)
              ?.map((e) => e.toString())
              .toList() ??
          const [],
      hardwareId: map['hardwareId'] as String?,
      lastSeenAt: map['lastSeenAt'] != null
          ? DateTime.parse(map['lastSeenAt'] as String).toUtc()
          : null,
      audit: AuditMetadata.fromMap(
        Map<String, dynamic>.from(map['audit'] as Map? ?? const {}),
      ),
    );
  }

  Map<String, dynamic> toMap() => {
        'type': DocType.actor,
        'schemaVersion': 1,
        'id': id,
        'farmId': farmId,
        'name': name,
        'actorType': actorType.name,
        'role': role.name,
        'active': active,
        'capabilities': capabilities,
        if (hardwareId != null) 'hardwareId': hardwareId,
        if (lastSeenAt != null) 'lastSeenAt': lastSeenAt!.toIso8601String(),
        'audit': audit.toMap(),
      };
}
