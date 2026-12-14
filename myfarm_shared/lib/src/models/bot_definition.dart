import 'common.dart';
import 'observation.dart';

/// How a user-created natural-language bot is triggered on the Farm LAN.
enum BotTriggerKind {
  schedule,
  observation,
  telemetry;

  static BotTriggerKind fromString(String? value) {
    return BotTriggerKind.values.firstWhere(
      (e) => e.name == value,
      orElse: () => BotTriggerKind.schedule,
    );
  }

  String get displayName => switch (this) {
        BotTriggerKind.schedule => 'Scheduled Check',
        BotTriggerKind.observation => 'On Field Observation',
        BotTriggerKind.telemetry => 'On Live Telemetry',
      };
}

/// Deterministic comparison operator compiled from natural language.
enum BotRuleOperator {
  lessThan,
  greaterThan,
  contains,
  any;

  static BotRuleOperator fromString(String? value) {
    return BotRuleOperator.values.firstWhere(
      (e) => e.name == value,
      orElse: () => BotRuleOperator.any,
    );
  }

  String get symbol => switch (this) {
        BotRuleOperator.lessThan => '<',
        BotRuleOperator.greaterThan => '>',
        BotRuleOperator.contains => 'contains',
        BotRuleOperator.any => 'matches',
      };
}

/// Structured, safe, auditable bot specification compiled from an Admin's
/// plain-English instruction (e.g. "Create a bot to check humidity level on
/// Bed 1 every 30 minutes and alert me if below 40%").
///
/// Synced via Couchbase to `farm:<farmId>:observations` & `farm:<farmId>:admin`
/// so the local Ollama + MCP Bot Runner executes it automatically offline.
class BotDefinition {
  final String id;
  final String farmId;
  final String actorId;
  final String name;
  final String naturalLanguagePrompt;
  final BotTriggerKind triggerKind;
  final int intervalMinutes;
  final String? locationNodeId;
  final String? locationLabel;
  final String? assetId;
  final String? assetLabel;
  final ObservationCategory? observationCategory;
  final String? metric;
  final BotRuleOperator operator;
  final double? threshold;
  final String? unit;
  final String? keyword;
  final List<String> allowedTools;
  final AlertSeverity alertSeverity;
  final bool enabled;
  final AuditMetadata audit;

  const BotDefinition({
    required this.id,
    required this.farmId,
    required this.actorId,
    required this.name,
    required this.naturalLanguagePrompt,
    this.triggerKind = BotTriggerKind.schedule,
    this.intervalMinutes = 30,
    this.locationNodeId,
    this.locationLabel,
    this.assetId,
    this.assetLabel,
    this.observationCategory,
    this.metric,
    this.operator = BotRuleOperator.any,
    this.threshold,
    this.unit,
    this.keyword,
    this.allowedTools = const [
      'get_farm_layout',
      'get_latest_telemetry',
      'get_recent_observations',
      'emit_bot_event',
    ],
    this.alertSeverity = AlertSeverity.warning,
    this.enabled = true,
    required this.audit,
  });

  /// Human-readable one-line summary of the compiled rule.
  String get ruleSummary {
    final parts = <String>[];
    if (triggerKind == BotTriggerKind.schedule) {
      parts.add('Every ${intervalMinutes}m');
    } else {
      parts.add(triggerKind.displayName);
    }
    if (locationLabel != null && locationLabel!.isNotEmpty) {
      parts.add(locationLabel!);
    } else if (assetLabel != null && assetLabel!.isNotEmpty) {
      parts.add(assetLabel!);
    }
    if (metric != null && threshold != null) {
      final u = unit ?? '';
      final numStr = threshold! == threshold!.roundToDouble()
          ? threshold!.toInt().toString()
          : threshold!.toStringAsFixed(1);
      parts.add('$metric ${operator.symbol} $numStr$u');
    } else if (keyword != null && keyword!.isNotEmpty) {
      parts.add('contains "$keyword"');
    } else if (observationCategory != null) {
      parts.add(observationCategory!.displayName);
    }
    return parts.join(' • ');
  }

  BotDefinition copyWith({
    String? name,
    String? naturalLanguagePrompt,
    BotTriggerKind? triggerKind,
    int? intervalMinutes,
    String? locationNodeId,
    String? locationLabel,
    String? assetId,
    String? assetLabel,
    ObservationCategory? observationCategory,
    String? metric,
    BotRuleOperator? operator,
    double? threshold,
    String? unit,
    String? keyword,
    List<String>? allowedTools,
    AlertSeverity? alertSeverity,
    bool? enabled,
    AuditMetadata? audit,
  }) {
    return BotDefinition(
      id: id,
      farmId: farmId,
      actorId: actorId,
      name: name ?? this.name,
      naturalLanguagePrompt:
          naturalLanguagePrompt ?? this.naturalLanguagePrompt,
      triggerKind: triggerKind ?? this.triggerKind,
      intervalMinutes: intervalMinutes ?? this.intervalMinutes,
      locationNodeId: locationNodeId ?? this.locationNodeId,
      locationLabel: locationLabel ?? this.locationLabel,
      assetId: assetId ?? this.assetId,
      assetLabel: assetLabel ?? this.assetLabel,
      observationCategory: observationCategory ?? this.observationCategory,
      metric: metric ?? this.metric,
      operator: operator ?? this.operator,
      threshold: threshold ?? this.threshold,
      unit: unit ?? this.unit,
      keyword: keyword ?? this.keyword,
      allowedTools: allowedTools ?? this.allowedTools,
      alertSeverity: alertSeverity ?? this.alertSeverity,
      enabled: enabled ?? this.enabled,
      audit: audit ?? this.audit,
    );
  }

  factory BotDefinition.fromMap(Map<String, dynamic> map) {
    return BotDefinition(
      id: map['id'] as String,
      farmId: map['farmId'] as String,
      actorId: map['actorId'] as String? ?? '',
      name: map['name'] as String? ?? 'Custom Bot',
      naturalLanguagePrompt: map['naturalLanguagePrompt'] as String? ?? '',
      triggerKind: BotTriggerKind.fromString(map['triggerKind'] as String?),
      intervalMinutes: (map['intervalMinutes'] as num?)?.toInt() ?? 30,
      locationNodeId: map['locationNodeId'] as String?,
      locationLabel: map['locationLabel'] as String?,
      assetId: map['assetId'] as String?,
      assetLabel: map['assetLabel'] as String?,
      observationCategory: map['observationCategory'] != null
          ? ObservationCategory.fromString(map['observationCategory'] as String?)
          : null,
      metric: map['metric'] as String?,
      operator: BotRuleOperator.fromString(map['operator'] as String?),
      threshold: (map['threshold'] as num?)?.toDouble(),
      unit: map['unit'] as String?,
      keyword: map['keyword'] as String?,
      allowedTools: (map['allowedTools'] as List?)
              ?.map((e) => e.toString())
              .toList() ??
          const [
            'get_farm_layout',
            'get_latest_telemetry',
            'get_recent_observations',
            'emit_bot_event',
          ],
      alertSeverity: AlertSeverity.fromString(map['alertSeverity'] as String?),
      enabled: map['enabled'] as bool? ?? true,
      audit: AuditMetadata.fromMap(
        Map<String, dynamic>.from(map['audit'] as Map? ?? const {}),
      ),
    );
  }

  Map<String, dynamic> toMap() => {
        'type': DocType.botDefinition,
        'schemaVersion': 1,
        'id': id,
        'farmId': farmId,
        'actorId': actorId,
        'name': name,
        'naturalLanguagePrompt': naturalLanguagePrompt,
        'triggerKind': triggerKind.name,
        'intervalMinutes': intervalMinutes,
        if (locationNodeId != null) 'locationNodeId': locationNodeId,
        if (locationLabel != null) 'locationLabel': locationLabel,
        if (assetId != null) 'assetId': assetId,
        if (assetLabel != null) 'assetLabel': assetLabel,
        if (observationCategory != null)
          'observationCategory': observationCategory!.name,
        if (metric != null) 'metric': metric,
        'operator': operator.name,
        if (threshold != null) 'threshold': threshold,
        if (unit != null) 'unit': unit,
        if (keyword != null) 'keyword': keyword,
        'allowedTools': allowedTools,
        'alertSeverity': alertSeverity.name,
        'enabled': enabled,
        'audit': audit.toMap(),
      };
}
