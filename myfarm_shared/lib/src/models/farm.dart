import 'common.dart';

/// Root entity representing an organic farm.
/// All synced documents carry [farmId] for Sync Gateway channel routing.
class Farm {
  final String id;
  final String name;
  final String? description;
  final double? totalAreaAcres;
  final GeoPoint? center;
  final List<GeoPoint> boundary;
  final bool organicCertified;
  final String? certificationId;
  final AuditMetadata audit;

  const Farm({
    required this.id,
    required this.name,
    this.description,
    this.totalAreaAcres,
    this.center,
    this.boundary = const [],
    this.organicCertified = true,
    this.certificationId,
    required this.audit,
  });

  Farm copyWith({
    String? name,
    String? description,
    double? totalAreaAcres,
    GeoPoint? center,
    List<GeoPoint>? boundary,
    bool? organicCertified,
    String? certificationId,
    AuditMetadata? audit,
  }) {
    return Farm(
      id: id,
      name: name ?? this.name,
      description: description ?? this.description,
      totalAreaAcres: totalAreaAcres ?? this.totalAreaAcres,
      center: center ?? this.center,
      boundary: boundary ?? this.boundary,
      organicCertified: organicCertified ?? this.organicCertified,
      certificationId: certificationId ?? this.certificationId,
      audit: audit ?? this.audit,
    );
  }

  factory Farm.fromMap(Map<String, dynamic> map) {
    return Farm(
      id: map['id'] as String,
      name: map['name'] as String? ?? 'My Organic Farm',
      description: map['description'] as String?,
      totalAreaAcres: (map['totalAreaAcres'] as num?)?.toDouble(),
      center: map['center'] is Map
          ? GeoPoint.fromMap(Map<String, dynamic>.from(map['center'] as Map))
          : null,
      boundary: (map['boundary'] as List<dynamic>?)
              ?.whereType<Map>()
              .map((m) => GeoPoint.fromMap(Map<String, dynamic>.from(m)))
              .toList() ??
          const [],
      organicCertified: map['organicCertified'] as bool? ?? true,
      certificationId: map['certificationId'] as String?,
      audit: AuditMetadata.fromMap(
        Map<String, dynamic>.from(map['audit'] as Map? ?? const {}),
      ),
    );
  }

  Map<String, dynamic> toMap() => {
        'type': DocType.farm,
        'schemaVersion': 1,
        'id': id,
        'farmId': id,
        'name': name,
        if (description != null) 'description': description,
        if (totalAreaAcres != null) 'totalAreaAcres': totalAreaAcres,
        if (center != null) 'center': center!.toMap(),
        if (boundary.isNotEmpty)
          'boundary': boundary.map((p) => p.toMap()).toList(),
        'organicCertified': organicCertified,
        if (certificationId != null) 'certificationId': certificationId,
        'audit': audit.toMap(),
      };
}
