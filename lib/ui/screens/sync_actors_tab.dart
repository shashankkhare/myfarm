import 'dart:async';

import 'package:flutter/material.dart';
import 'package:myfarm_shared/myfarm_shared.dart';

import '../../services/esp32_node_provisioner.dart';
import '../../services/farm_store.dart';
import '../../services/natural_language_bot_compiler.dart';
import '../theme/farm_theme.dart';

/// Settings screen: Admin-only Actor management (Add, Edit, Delete) for
/// Humans, Software Bots, and Field Robots.
class SyncActorsTab extends StatelessWidget {
  final FarmStore store;
  const SyncActorsTab({super.key, required this.store});

  Future<void> _showActorDialog(BuildContext context, {Actor? existing}) async {
    final isEdit = existing != null;
    final nameCtrl = TextEditingController(text: existing?.name ?? '');
    final capsCtrl = TextEditingController(
      text: existing?.capabilities.join(', ') ?? '',
    );
    final hwCtrl = TextEditingController(text: existing?.hardwareId ?? '');
    var actorType = existing?.actorType ?? ActorType.human;
    var role = existing?.role ?? ActorRole.worker;
    var active = existing?.active ?? true;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(isEdit ? 'Edit Actor' : 'Add Actor'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SegmentedButton<ActorType>(
                  segments: const [
                    ButtonSegment(
                      value: ActorType.human,
                      icon: Icon(Icons.person_rounded),
                      label: Text('Human'),
                    ),
                    ButtonSegment(
                      value: ActorType.bot,
                      icon: Icon(Icons.memory_rounded),
                      label: Text('Bot'),
                    ),
                    ButtonSegment(
                      value: ActorType.robot,
                      icon: Icon(Icons.precision_manufacturing_rounded),
                      label: Text('Robot'),
                    ),
                  ],
                  selected: {actorType},
                  onSelectionChanged: (sel) {
                    setDialogState(() {
                      actorType = sel.first;
                      role = switch (actorType) {
                        ActorType.human =>
                          role == ActorRole.admin || role == ActorRole.manager
                              ? role
                              : ActorRole.worker,
                        ActorType.bot => ActorRole.bot,
                        ActorType.robot => ActorRole.robot,
                      };
                    });
                  },
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: nameCtrl,
                  autofocus: true,
                  decoration: InputDecoration(
                    labelText: '${actorType.displayName} Name *',
                    hintText: switch (actorType) {
                      ActorType.human => 'e.g. Ravi (Field Worker)',
                      ActorType.bot => 'e.g. CompostAlert Bot',
                      ActorType.robot => 'e.g. AgriRover-02',
                    },
                    border: const OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                if (actorType == ActorType.human) ...[
                  DropdownButtonFormField<ActorRole>(
                    initialValue: role,
                    decoration: const InputDecoration(
                      labelText: 'Role',
                      border: OutlineInputBorder(),
                    ),
                    items: const [
                      DropdownMenuItem(
                        value: ActorRole.admin,
                        child: Text('Admin'),
                      ),
                      DropdownMenuItem(
                        value: ActorRole.manager,
                        child: Text('Farm Manager'),
                      ),
                      DropdownMenuItem(
                        value: ActorRole.worker,
                        child: Text('Field Worker'),
                      ),
                    ],
                    onChanged: (v) {
                      if (v != null) setDialogState(() => role = v);
                    },
                  ),
                  const SizedBox(height: 12),
                ],
                if (actorType == ActorType.robot) ...[
                  TextField(
                    controller: hwCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Robot Hardware / Serial ID',
                      hintText: 'e.g. ROVER-SN-002',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                TextField(
                  controller: capsCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Capabilities (comma-separated)',
                    hintText: 'e.g. weeding, scouting, irrigation',
                    border: OutlineInputBorder(),
                  ),
                ),
                if (isEdit) ...[
                  const SizedBox(height: 8),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Active'),
                    value: active,
                    onChanged: (v) => setDialogState(() => active = v),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(isEdit ? 'Save Changes' : 'Add Actor'),
            ),
          ],
        ),
      ),
    );

    if (saved == true && nameCtrl.text.trim().isNotEmpty) {
      final caps = capsCtrl.text
          .split(',')
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList();
      if (isEdit) {
        await store.updateActor(
          existing,
          name: nameCtrl.text.trim(),
          actorType: actorType,
          role: role,
          capabilities: caps,
          hardwareId: hwCtrl.text.trim(),
          active: active,
        );
      } else {
        await store.createActor(
          name: nameCtrl.text.trim(),
          actorType: actorType,
          role: role,
          capabilities: caps,
          hardwareId: hwCtrl.text.trim(),
        );
      }
    }
  }

  Future<void> _showCreateEnglishBotDialog(BuildContext context) async {
    final promptCtrl = TextEditingController();
    final nameCtrl = TextEditingController();
    const compiler = NaturalLanguageBotCompiler();
    CompiledBotDraft? draft;
    var compiling = false;

    const examples = [
      'Check humidity level on Bed 1 every 30 minutes and alert me if below 40%',
      'Whenever someone logs a pest observation in North Zone, alert Admin',
      'Alert critical if AgriRover battery drops below 20%',
    ];

    final approved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.auto_awesome_rounded, color: FarmTheme.forestGreen),
              SizedBox(width: 8),
              Text('Create Bot with English'),
            ],
          ),
          content: SizedBox(
            width: 480,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Describe what the bot should monitor in plain English. Local Ollama + MCP compiles it into a safe, auditable BotDefinition.',
                    style: TextStyle(fontSize: 12),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: promptCtrl,
                    maxLines: 3,
                    autofocus: true,
                    decoration: const InputDecoration(
                      labelText: 'Bot Instruction (English) *',
                      hintText:
                          'e.g. Check humidity level on Bed 1 every 30 minutes and alert me if below 40%',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      for (final ex in examples)
                        ActionChip(
                          label: Text(
                            ex,
                            style: const TextStyle(fontSize: 11),
                            overflow: TextOverflow.ellipsis,
                          ),
                          onPressed: () {
                            promptCtrl.text = ex;
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      FilledButton.tonalIcon(
                        onPressed: compiling
                            ? null
                            : () async {
                                if (promptCtrl.text.trim().isEmpty) return;
                                setDialogState(() => compiling = true);
                                final compiled = await compiler.compile(
                                  prompt: promptCtrl.text.trim(),
                                  locations: store.locations,
                                  assets: store.assets,
                                );
                                if (!ctx.mounted) return;
                                setDialogState(() {
                                  compiling = false;
                                  draft = compiled;
                                  nameCtrl.text = compiled.name;
                                });
                              },
                        icon: compiling
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.psychology_rounded, size: 18),
                        label: Text(
                          compiling ? 'Compiling...' : 'Compile Preview',
                        ),
                      ),
                    ],
                  ),
                  if (draft != null) ...[
                    const SizedBox(height: 14),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: FarmTheme.forestGreen.withValues(alpha: 0.06),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: FarmTheme.forestGreen.withValues(alpha: 0.25),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              const Icon(
                                Icons.verified_outlined,
                                size: 16,
                                color: FarmTheme.forestGreen,
                              ),
                              const SizedBox(width: 6),
                              const Expanded(
                                child: Text(
                                  'Compiled Bot Preview',
                                  style: TextStyle(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 13,
                                  ),
                                ),
                              ),
                              Chip(
                                label: Text(
                                  draft!.compilerSource,
                                  style: const TextStyle(fontSize: 10),
                                ),
                                visualDensity: VisualDensity.compact,
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          TextField(
                            controller: nameCtrl,
                            decoration: const InputDecoration(
                              labelText: 'Bot Name',
                              border: OutlineInputBorder(),
                              isDense: true,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            'Rule: ${draft!.ruleSummary}',
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Alert Severity: ${draft!.alertSeverity.displayName}',
                            style: const TextStyle(fontSize: 12),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'MCP Tools: ${draft!.allowedTools.join(', ')}',
                            style: TextStyle(
                              fontSize: 11,
                              color: Colors.grey.shade700,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton.icon(
              onPressed: draft == null ? null : () => Navigator.pop(ctx, true),
              icon: const Icon(Icons.check_rounded, size: 18),
              label: const Text('Approve & Create Bot'),
            ),
          ],
        ),
      ),
    );

    if (approved == true && draft != null) {
      final finalDraft = CompiledBotDraft(
        name: nameCtrl.text.trim().isNotEmpty
            ? nameCtrl.text.trim()
            : draft!.name,
        naturalLanguagePrompt: draft!.naturalLanguagePrompt,
        triggerKind: draft!.triggerKind,
        intervalMinutes: draft!.intervalMinutes,
        locationNodeId: draft!.locationNodeId,
        locationLabel: draft!.locationLabel,
        assetId: draft!.assetId,
        assetLabel: draft!.assetLabel,
        observationCategory: draft!.observationCategory,
        metric: draft!.metric,
        operator: draft!.operator,
        threshold: draft!.threshold,
        unit: draft!.unit,
        keyword: draft!.keyword,
        allowedTools: draft!.allowedTools,
        alertSeverity: draft!.alertSeverity,
        compilerSource: draft!.compilerSource,
      );
      await store.createBotFromDraft(finalDraft);
    }
  }

  Future<void> _confirmDeleteActor(BuildContext context, Actor actor) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Actor'),
        content: Text(
          'Are you sure you want to delete "${actor.name}" (${actor.actorType.displayName})?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red.shade700),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await store.deleteActor(actor);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _GatewayHealthCard(store: store),
        const SizedBox(height: 14),
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Settings — Actors',
                    style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'Manage farm Humans, Bots, and Robots (${store.actors.length})',
                    style: TextStyle(fontSize: 12, color: Colors.grey.shade700),
                  ),
                ],
              ),
            ),
            if (store.isAdmin)
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  OutlinedButton.icon(
                    onPressed: () => _showCreateEnglishBotDialog(context),
                    icon: const Icon(Icons.auto_awesome_rounded, size: 18),
                    label: const Text('Create Bot (English)'),
                  ),
                  FilledButton.icon(
                    onPressed: () => _showActorDialog(context),
                    icon: const Icon(Icons.person_add_alt_1_rounded),
                    label: const Text('Add Actor'),
                  ),
                ],
              )
            else
              const Chip(
                avatar: Icon(Icons.lock_outline, size: 16),
                label: Text('Admin Only'),
              ),
          ],
        ),
        const SizedBox(height: 16),
        if (store.actors.isEmpty)
          const Card(
            child: Padding(
              padding: EdgeInsets.all(16),
              child: Text('No actors configured yet.'),
            ),
          )
        else
          for (final actor in store.actors)
            Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                leading: CircleAvatar(
                  backgroundColor: FarmTheme.colorForActor(actor.actorType)
                      .withValues(alpha: 0.14),
                  child: Icon(
                    FarmTheme.iconForActor(actor.actorType),
                    color: FarmTheme.colorForActor(actor.actorType),
                  ),
                ),
                title: Row(
                  children: [
                    Text(
                      actor.name,
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        color: actor.active ? null : Colors.grey.shade500,
                      ),
                    ),
                    const SizedBox(width: 8),
                    if (!actor.active)
                      const Chip(
                        label: Text('Inactive'),
                        visualDensity: VisualDensity.compact,
                      ),
                    if (store.activeActor?.id == actor.id)
                      const Chip(
                        label: Text('Current'),
                        visualDensity: VisualDensity.compact,
                      ),
                  ],
                ),
                subtitle: Builder(
                  builder: (_) {
                    final botDef = store.botDefinitionForActor(actor.id);
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          [
                            actor.actorType.displayName,
                            actor.role.displayName,
                            if (actor.hardwareId != null) actor.hardwareId!,
                            if (actor.capabilities.isNotEmpty)
                              actor.capabilities.join(', '),
                          ].join(' • '),
                        ),
                        if (botDef != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 3),
                            child: Text(
                              'English Rule: ${botDef.ruleSummary}',
                              style: const TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: FarmTheme.forestGreen,
                              ),
                            ),
                          ),
                      ],
                    );
                  },
                ),
                trailing: store.isAdmin
                    ? Wrap(
                        spacing: 4,
                        children: [
                          IconButton(
                            tooltip: 'Edit Actor',
                            onPressed: () =>
                                _showActorDialog(context, existing: actor),
                            icon: const Icon(Icons.edit_outlined),
                          ),
                          IconButton(
                            tooltip: store.activeActor?.id == actor.id
                                ? 'Cannot delete current actor'
                                : 'Delete Actor',
                            onPressed: store.activeActor?.id == actor.id
                                ? null
                                : () => _confirmDeleteActor(context, actor),
                            icon: Icon(
                              Icons.delete_outline,
                              color: store.activeActor?.id == actor.id
                                  ? Colors.grey.shade400
                                  : Colors.red.shade700,
                            ),
                          ),
                        ],
                      )
                    : null,
              ),
            ),
      ],
    );
  }
}

/// Compact async health-check card displayed in Settings showing whether the
/// Workstation's USB Mesh Root Gateway & MQTT bridge are online.
class _GatewayHealthCard extends StatefulWidget {
  final FarmStore store;
  const _GatewayHealthCard({required this.store});

  @override
  State<_GatewayHealthCard> createState() => _GatewayHealthCardState();
}

class _GatewayHealthCardState extends State<_GatewayHealthCard> {
  List<GatewayHealthStatus> _gateways = const [];
  bool _checking = false;
  Timer? _pollTimer;

  @override
  void initState() {
    super.initState();
    _runHealthCheck();
    _pollTimer = Timer.periodic(
      const Duration(seconds: 5),
      (_) => _runHealthCheck(),
    );
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    super.dispose();
  }

  Future<void> _runHealthCheck() async {
    if (_checking) return;
    setState(() => _checking = true);
    final knownGatewayMacs = widget.store.assets
        .where((a) => a.attributes['nodeType'] == 'esp32_gateway')
        .map((a) => (a.attributes['mac'] ?? a.code ?? '').toString())
        .where((m) => m.isNotEmpty)
        .toSet();
    final results = await Esp32NodeProvisioner.checkAllGatewaysHealth(
      knownGatewayMacs: knownGatewayMacs,
    );
    if (!mounted) return;
    setState(() {
      _gateways = results;
      _checking = false;
    });
  }

  Color _levelColor(GatewayHealthLevel? level) => switch (level) {
        GatewayHealthLevel.healthy => FarmTheme.forestGreen,
        GatewayHealthLevel.degraded => Colors.amber.shade800,
        GatewayHealthLevel.offline => Colors.red.shade700,
        null => Colors.grey.shade600,
      };

  @override
  Widget build(BuildContext context) {
    final primary = _gateways.isNotEmpty ? _gateways.first : null;
    final onlineCount = _gateways
        .where((g) => g.level == GatewayHealthLevel.healthy)
        .length;
    final multiMode = _gateways.length > 1;
    final statusColor = _levelColor(primary?.level);
    final IconData statusIcon = switch (primary?.level) {
      GatewayHealthLevel.healthy => Icons.router_rounded,
      GatewayHealthLevel.degraded => Icons.warning_amber_rounded,
      GatewayHealthLevel.offline => Icons.portable_wifi_off_rounded,
      null => Icons.router_outlined,
    };

    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                CircleAvatar(
                  radius: 18,
                  backgroundColor: statusColor.withValues(alpha: 0.14),
                  child: Icon(statusIcon, size: 20, color: statusColor),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text(
                            multiMode
                                ? 'Farm Mesh Gateways (${_gateways.length})'
                                : 'Workstation Mesh Gateway',
                            style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 13,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: statusColor.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              _checking
                                  ? 'Checking...'
                                  : multiMode
                                      ? '$onlineCount/${_gateways.length} Online'
                                      : (primary?.level.label ?? 'Unknown'),
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: statusColor,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 3),
                      if (!multiMode)
                        Text(
                          _checking
                              ? 'Running async health check on USB & Gateway bridge...'
                              : (primary?.detail ?? 'Not checked yet.'),
                          style: TextStyle(
                            fontSize: 12,
                            color: Colors.grey.shade700,
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                IconButton(
                  tooltip: 'Re-check Gateway Health',
                  onPressed: _checking ? null : _runHealthCheck,
                  icon: _checking
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.refresh_rounded),
                ),
              ],
            ),
            if (multiMode) ...[
              const SizedBox(height: 8),
              const Divider(height: 1),
              const SizedBox(height: 6),
              for (final gw in _gateways)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Row(
                    children: [
                      Icon(
                        Icons.circle,
                        size: 9,
                        color: _levelColor(gw.level),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '${gw.name ?? gw.gatewayId ?? gw.port ?? 'Gateway'}'
                          '${gw.zone != null ? ' [${gw.zone}]' : ''} '
                          '(${gw.protocol.toUpperCase()}) — ${gw.detail}',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: Colors.grey.shade800,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
