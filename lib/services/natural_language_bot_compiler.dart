import 'dart:convert';
import 'dart:io';

import 'package:myfarm_shared/myfarm_shared.dart';

/// Compiled preview produced from an Admin's plain-English bot instruction
/// before saving the Bot [Actor] + [BotDefinition] into Couchbase.
class CompiledBotDraft {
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
  final String compilerSource;

  const CompiledBotDraft({
    required this.name,
    required this.naturalLanguagePrompt,
    required this.triggerKind,
    required this.intervalMinutes,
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
    this.compilerSource = 'Offline Rule Parser',
  });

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
}

/// Compiles plain-English farm bot instructions into a safe, structured
/// [CompiledBotDraft] / [BotDefinition].
///
/// 1. Tries local **Ollama** (`http://localhost:11434/api/chat` in JSON mode)
///    grounded with the farm's actual Zones, Sub-Zones, Beds, and Assets.
/// 2. Seamlessly falls back to a deterministic offline English parser if Ollama
///    is not running on the workstation.
class NaturalLanguageBotCompiler {
  final String ollamaBaseUrl;
  final String ollamaModel;

  const NaturalLanguageBotCompiler({
    this.ollamaBaseUrl = 'http://127.0.0.1:11434',
    this.ollamaModel = 'qwen2.5:7b',
  });

  Future<CompiledBotDraft> compile({
    required String prompt,
    required List<LocationNode> locations,
    required List<FarmAsset> assets,
  }) async {
    final cleaned = prompt.trim();
    final ollamaResult = await _tryOllama(
      prompt: cleaned,
      locations: locations,
      assets: assets,
    );
    if (ollamaResult != null) {
      return ollamaResult;
    }
    return parseOffline(
      prompt: cleaned,
      locations: locations,
      assets: assets,
    );
  }

  Future<CompiledBotDraft?> _tryOllama({
    required String prompt,
    required List<LocationNode> locations,
    required List<FarmAsset> assets,
  }) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 2);
    try {
      final uri = Uri.parse('$ollamaBaseUrl/api/chat');
      final req = await client.postUrl(uri).timeout(const Duration(seconds: 2));
      req.headers.contentType = ContentType.json;

      final locContext = locations
          .map((l) => {'id': l.id, 'name': l.name, 'kind': l.kind.name})
          .toList();
      final assetContext = assets
          .map((a) => {'id': a.id, 'name': a.name, 'category': a.category.name})
          .toList();

      final systemPrompt = '''
You are the MyFarm Offline Bot Compiler. Convert the farm admin's plain-English request into a STRICT JSON object matching this schema (no markdown, JSON only):
{
  "name": "Short human-readable bot name",
  "triggerKind": "schedule | observation | telemetry",
  "intervalMinutes": 30,
  "locationNodeId": "matching id from locations or null",
  "assetId": "matching id from assets or null",
  "observationCategory": "pestDisease | soilMoisture | cropHealth | equipmentIssue | livestock | weather | general | null",
  "metric": "humidity | soil_moisture | temperature | battery | ph | null",
  "operator": "lessThan | greaterThan | contains | any",
  "threshold": 40.0,
  "unit": "% | °C | null",
  "keyword": "optional keyword or null",
  "alertSeverity": "info | warning | critical"
}
Farm locations: ${jsonEncode(locContext)}
Farm assets: ${jsonEncode(assetContext)}
''';

      req.write(
        jsonEncode({
          'model': ollamaModel,
          'stream': false,
          'format': 'json',
          'messages': [
            {'role': 'system', 'content': systemPrompt},
            {'role': 'user', 'content': prompt},
          ],
        }),
      );

      final res = await req.close().timeout(const Duration(seconds: 6));
      if (res.statusCode != 200) return null;
      final body = await utf8.decodeStream(res);
      final decoded = jsonDecode(body) as Map<String, dynamic>;
      final content =
          (decoded['message'] as Map<String, dynamic>?)?['content'] as String?;
      if (content == null || content.trim().isEmpty) return null;

      final spec = jsonDecode(content) as Map<String, dynamic>;
      final locId = spec['locationNodeId'] as String?;
      final assetId = spec['assetId'] as String?;
      LocationNode? matchedLoc;
      for (final l in locations) {
        if (l.id == locId) {
          matchedLoc = l;
          break;
        }
      }
      FarmAsset? matchedAsset;
      for (final a in assets) {
        if (a.id == assetId) {
          matchedAsset = a;
          break;
        }
      }

      farmLog.i('Compiled natural-language bot via local Ollama ($ollamaModel)');
      return CompiledBotDraft(
        name: (spec['name'] as String?)?.trim().isNotEmpty == true
            ? (spec['name'] as String).trim()
            : 'Custom Farm Bot',
        naturalLanguagePrompt: prompt,
        triggerKind: BotTriggerKind.fromString(spec['triggerKind'] as String?),
        intervalMinutes:
            ((spec['intervalMinutes'] as num?)?.toInt() ?? 30).clamp(1, 1440),
        locationNodeId: matchedLoc?.id,
        locationLabel: matchedLoc?.name,
        assetId: matchedAsset?.id,
        assetLabel: matchedAsset?.name,
        observationCategory: spec['observationCategory'] != null
            ? ObservationCategory.fromString(
                spec['observationCategory'] as String?,
              )
            : null,
        metric: spec['metric'] as String?,
        operator: BotRuleOperator.fromString(spec['operator'] as String?),
        threshold: (spec['threshold'] as num?)?.toDouble(),
        unit: spec['unit'] as String?,
        keyword: spec['keyword'] as String?,
        alertSeverity:
            AlertSeverity.fromString(spec['alertSeverity'] as String?),
        compilerSource: 'Ollama ($ollamaModel)',
      );
    } catch (e) {
      farmLog.d('Ollama unavailable for bot compile; using offline parser: $e');
      return null;
    } finally {
      client.close(force: true);
    }
  }

  /// Deterministic offline English parser so bot creation works cleanly even
  /// before Ollama is installed/started on the workstation.
  static CompiledBotDraft parseOffline({
    required String prompt,
    required List<LocationNode> locations,
    required List<FarmAsset> assets,
  }) {
    final lower = prompt.toLowerCase();

    // 1. Match LocationNode (longest name first, or fuzzy "bed 1" -> Bed containing "1")
    LocationNode? matchedLoc;
    final sortedLocs = [...locations]
      ..sort((a, b) => b.name.length.compareTo(a.name.length));
    for (final loc in sortedLocs) {
      if (lower.contains(loc.name.toLowerCase())) {
        matchedLoc = loc;
        break;
      }
    }
    if (matchedLoc == null) {
      final bedMatch = RegExp(r'\bbed\s*#?(\w+)\b').firstMatch(lower);
      if (bedMatch != null) {
        final token = bedMatch.group(1)!;
        for (final loc in locations) {
          if (loc.kind == LocationKind.bed &&
              loc.name.toLowerCase().contains(token)) {
            matchedLoc = loc;
            break;
          }
        }
      }
    }

    // 2. Match FarmAsset
    FarmAsset? matchedAsset;
    final sortedAssets = [...assets]
      ..sort((a, b) => b.name.length.compareTo(a.name.length));
    for (final asset in sortedAssets) {
      if (lower.contains(asset.name.toLowerCase())) {
        matchedAsset = asset;
        break;
      }
    }

    // 3. Detect Metric & Observation Category
    String? metric;
    String? unit;
    ObservationCategory? obsCat;
    if (lower.contains('humidity')) {
      metric = 'humidity';
      unit = '%';
      obsCat = ObservationCategory.soilMoisture;
    } else if (lower.contains('moisture') || lower.contains('dry')) {
      metric = 'soil_moisture';
      unit = '%';
      obsCat = ObservationCategory.soilMoisture;
    } else if (lower.contains('temp')) {
      metric = 'temperature';
      unit = '°C';
      obsCat = ObservationCategory.weather;
    } else if (lower.contains('battery')) {
      metric = 'battery';
      unit = '%';
      obsCat = ObservationCategory.equipmentIssue;
    } else if (lower.contains('ph')) {
      metric = 'ph';
      obsCat = ObservationCategory.soilMoisture;
    } else if (lower.contains('pest') ||
        lower.contains('aphid') ||
        lower.contains('disease') ||
        lower.contains('fungus')) {
      obsCat = ObservationCategory.pestDisease;
    } else if (lower.contains('livestock') || lower.contains('cow')) {
      obsCat = ObservationCategory.livestock;
    }

    // 4. Detect Operator & Numeric Threshold
    var op = BotRuleOperator.any;
    double? threshold;
    final lessMatch = RegExp(
      r'(?:below|under|less than|drops? (?:below|under|to)|<)\s*(\d+(?:\.\d+)?)\s*(%|°c|c)?',
    ).firstMatch(lower);
    final greaterMatch = RegExp(
      r'(?:above|over|greater than|exceeds?|higher than|>)\s*(\d+(?:\.\d+)?)\s*(%|°c|c)?',
    ).firstMatch(lower);
    if (lessMatch != null) {
      op = BotRuleOperator.lessThan;
      threshold = double.tryParse(lessMatch.group(1)!);
      if (lessMatch.group(2) != null) unit = lessMatch.group(2)!.toUpperCase();
    } else if (greaterMatch != null) {
      op = BotRuleOperator.greaterThan;
      threshold = double.tryParse(greaterMatch.group(1)!);
      if (greaterMatch.group(2) != null) {
        unit = greaterMatch.group(2)!.toUpperCase();
      }
    }

    // 5. Detect Schedule / Trigger Kind
    var triggerKind = BotTriggerKind.schedule;
    var intervalMinutes = 30;
    final schedMatch = RegExp(
      r'every\s+(\d+)\s*(min|minute|minutes|hr|hour|hours)',
    ).firstMatch(lower);
    if (schedMatch != null) {
      final value = int.tryParse(schedMatch.group(1)!) ?? 30;
      final isHours = schedMatch.group(2)!.startsWith('h');
      intervalMinutes = (isHours ? value * 60 : value).clamp(1, 1440);
      triggerKind = BotTriggerKind.schedule;
    } else if (lower.contains('whenever') ||
        lower.contains('observation') ||
        obsCat == ObservationCategory.pestDisease) {
      triggerKind = BotTriggerKind.observation;
    } else if (metric == 'battery' || lower.contains('telemetry')) {
      triggerKind = BotTriggerKind.telemetry;
    }

    // 6. Detect Severity
    final severity = (lower.contains('critical') || lower.contains('urgent'))
        ? AlertSeverity.critical
        : (lower.contains('info') || lower.contains('summary'))
            ? AlertSeverity.info
            : AlertSeverity.warning;

    // 7. Synthesize clean Bot Name
    final targetName = matchedLoc?.name ??
        matchedAsset?.name ??
        (RegExp(r'\b(bed\s*#?\w+|zone\s*#?\w+)\b', caseSensitive: false)
                .firstMatch(prompt)
                ?.group(1) ??
            'Farm');
    final metricTitle = switch (metric) {
      'humidity' => 'Humidity',
      'soil_moisture' => 'Moisture',
      'temperature' => 'Temperature',
      'battery' => 'Battery',
      'ph' => 'Soil pH',
      _ => obsCat?.displayName ?? 'Monitor',
    };
    final botName = '$targetName $metricTitle Bot';

    return CompiledBotDraft(
      name: botName,
      naturalLanguagePrompt: prompt,
      triggerKind: triggerKind,
      intervalMinutes: intervalMinutes,
      locationNodeId: matchedLoc?.id,
      locationLabel: matchedLoc?.name ??
          (targetName != 'Farm' ? targetName : null),
      assetId: matchedAsset?.id,
      assetLabel: matchedAsset?.name,
      observationCategory: obsCat,
      metric: metric,
      operator: op,
      threshold: threshold,
      unit: unit,
      alertSeverity: severity,
      compilerSource: 'Offline Rule Parser',
    );
  }
}
