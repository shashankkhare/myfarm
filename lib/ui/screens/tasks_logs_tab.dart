import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:myfarm_shared/myfarm_shared.dart';

import '../../services/farm_store.dart';
import '../theme/farm_theme.dart';
import 'tasks_tab.dart';

/// Displays:
/// 1. Field Observations & AI Bot Alerts (any actor logs observations offline;
///    AI Bots interpret them and emit [BotEvent] alerts for the Admin, who can
///    convert an alert into a task with one click).
/// 2. Chronological Audit Log.
class TasksLogsTab extends StatelessWidget {
  final FarmStore store;
  const TasksLogsTab({super.key, required this.store});

  Future<void> _showLogObservationDialog(BuildContext context) async {
    final notesCtrl = TextEditingController();
    var category = ObservationCategory.cropHealth;
    LocationNode? location;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Log Field Observation'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'Saved offline and synced to AI Bots for automated interpretation and Admin alerts.',
                  style: TextStyle(fontSize: 12),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<ObservationCategory>(
                  initialValue: category,
                  decoration: const InputDecoration(
                    labelText: 'Category',
                    border: OutlineInputBorder(),
                  ),
                  items: ObservationCategory.values
                      .map(
                        (c) => DropdownMenuItem(
                          value: c,
                          child: Text(c.displayName),
                        ),
                      )
                      .toList(),
                  onChanged: (v) {
                    if (v != null) setDialogState(() => category = v);
                  },
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<LocationNode?>(
                  initialValue: location,
                  decoration: const InputDecoration(
                    labelText: 'Zone / Sub-Zone / Bed (optional)',
                    border: OutlineInputBorder(),
                  ),
                  items: [
                    const DropdownMenuItem<LocationNode?>(
                      value: null,
                      child: Text('General / Current Spot'),
                    ),
                    ...store.locations.map(
                      (l) => DropdownMenuItem<LocationNode?>(
                        value: l,
                        child: Text('${l.kind.displayName}: ${l.name}'),
                      ),
                    ),
                  ],
                  onChanged: (v) => setDialogState(() => location = v),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: notesCtrl,
                  maxLines: 3,
                  autofocus: true,
                  decoration: const InputDecoration(
                    labelText: 'Observation Details *',
                    hintText:
                        'e.g. Yellowing leaves & aphids spotted on Tomato Bed 1',
                    border: OutlineInputBorder(),
                  ),
                ),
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
              child: const Text('Log Observation'),
            ),
          ],
        ),
      ),
    );

    if (saved == true && notesCtrl.text.trim().isNotEmpty) {
      await store.logObservation(
        category: category,
        notes: notesCtrl.text.trim(),
        locationNodeId: location?.id,
        geoPoint: location?.effectiveCenter ?? store.farm?.center,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final df = DateFormat('MMM d, HH:mm');

    return DefaultTabController(
      length: 2,
      child: Scaffold(
        body: Column(
          children: [
            Material(
              color: Colors.white,
              child: TabBar(
                tabs: [
                  Tab(
                    icon: const Icon(Icons.visibility_rounded),
                    text:
                        'Observations & AI (${store.observations.length}/${store.botEvents.length})',
                  ),
                  const Tab(
                    icon: Icon(Icons.history_rounded),
                    text: 'Audit Log',
                  ),
                ],
              ),
            ),
            Expanded(
              child: TabBarView(
                children: [
                  // 1. Field Observations & AI Bot Alerts Tab
                  ListView(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 84),
                    children: [
                      if (store.isAdmin) ...[
                        Text(
                          'AI Bot Events for Admin (${store.botEvents.length})',
                          style: Theme.of(context).textTheme.titleSmall,
                        ),
                        const SizedBox(height: 6),
                        if (store.botEvents.isEmpty)
                          const Card(
                            child: Padding(
                              padding: EdgeInsets.all(14),
                              child: Text(
                                'No AI Bot alerts yet. When actors log observations, AI Bots on the farm LAN will interpret them and post alerts here.',
                                style: TextStyle(fontSize: 12),
                              ),
                            ),
                          )
                        else
                          for (final evt in store.botEvents)
                            Card(
                              margin: const EdgeInsets.only(bottom: 8),
                              child: ListTile(
                                leading: Icon(
                                  Icons.smart_toy_rounded,
                                  color: evt.severity == AlertSeverity.critical
                                      ? Colors.red.shade700
                                      : FarmTheme.harvestGold,
                                ),
                                title: Text(
                                  evt.title,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                subtitle: Text(
                                  '${evt.summary}${evt.recommendedAction != null ? '\nRecommended: ${evt.recommendedAction}' : ''}\n${evt.botName} • ${df.format(evt.timestamp.toLocal())}',
                                ),
                                isThreeLine: true,
                                trailing: TextButton(
                                  onPressed: () => showCreateTaskDialog(
                                    context,
                                    store,
                                    initialTitle: evt.title,
                                    initialDescription:
                                        evt.recommendedAction ?? evt.summary,
                                    initialLocationId: evt.locationNodeId,
                                    initialAssetId: evt.assetId,
                                  ),
                                  child: const Text('Make Task'),
                                ),
                              ),
                            ),
                        const SizedBox(height: 14),
                      ],
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              'Field Observations (${store.observations.length})',
                              style: Theme.of(context).textTheme.titleSmall,
                            ),
                          ),
                          FilledButton.icon(
                            onPressed: () => _showLogObservationDialog(context),
                            icon: const Icon(Icons.add_comment_rounded, size: 16),
                            label: const Text('Log Observation'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      if (store.observations.isEmpty)
                        const Card(
                          child: Padding(
                            padding: EdgeInsets.all(14),
                            child: Text(
                              'No field observations logged yet.',
                              style: TextStyle(fontSize: 12),
                            ),
                          ),
                        )
                      else
                        for (final obs in store.observations)
                          Card(
                            margin: const EdgeInsets.only(bottom: 8),
                            child: ListTile(
                              leading: CircleAvatar(
                                radius: 18,
                                backgroundColor:
                                    FarmTheme.colorForActor(obs.actorType)
                                        .withValues(alpha: 0.14),
                                child: Icon(
                                  FarmTheme.iconForActor(obs.actorType),
                                  color: FarmTheme.colorForActor(obs.actorType),
                                  size: 18,
                                ),
                              ),
                              title: Text(obs.notes),
                              subtitle: Text(
                                '${obs.category.displayName} • ${obs.actorName} • ${df.format(obs.timestamp.toLocal())}',
                              ),
                            ),
                          ),
                    ],
                  ),

                  // 2. Append-Only Audit Log Tab
                  ListView.builder(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                    itemCount: store.logs.length,
                    itemBuilder: (ctx, i) {
                      final log = store.logs[i];
                      final color = FarmTheme.colorForActor(log.actorType);
                      return Card(
                        margin: const EdgeInsets.only(bottom: 8),
                        child: ListTile(
                          dense: true,
                          leading: CircleAvatar(
                            radius: 18,
                            backgroundColor: color.withValues(alpha: 0.14),
                            child: Icon(
                              FarmTheme.iconForActor(log.actorType),
                              color: color,
                              size: 18,
                            ),
                          ),
                          title: Text(log.summary),
                          subtitle: Text(
                            '${log.actorName} (${log.actorType.displayName}) • ${df.format(log.timestamp.toLocal())}',
                          ),
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
          ],
        ),
        floatingActionButton: FloatingActionButton.extended(
          heroTag: 'obs_add_fab',
          onPressed: () => _showLogObservationDialog(context),
          icon: const Icon(Icons.add_comment_rounded),
          label: const Text('Log Observation'),
        ),
      ),
    );
  }
}
