import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:myfarm_shared/myfarm_shared.dart';

import '../../services/farm_store.dart';
import '../theme/farm_theme.dart';

/// Dedicated **Workers** screen on the left navigation pane showing all farm
/// actors (Humans, Bots, Robots) with:
/// - **Last Login** (`lastSeenAt`)
/// - **Status** (`Working` / `Blocked` / `Active` / `Inactive`)
/// - **Current Location** (`Zone > Sub-Zone`, `Zone`, `On Farm`, or `Outside`)
/// plus expandable assigned assets & tasks.
class WorkersTab extends StatefulWidget {
  final FarmStore store;
  const WorkersTab({super.key, required this.store});

  @override
  State<WorkersTab> createState() => _WorkersTabState();
}

class _WorkersTabState extends State<WorkersTab> {
  ActorType? _filterType;

  ({String label, Color color, IconData icon}) _actorStatus(
    FarmStore store,
    Actor actor,
  ) {
    if (!actor.active) {
      return (
        label: 'Inactive',
        color: Colors.grey.shade600,
        icon: Icons.pause_circle_outline_rounded,
      );
    }
    final actorTasks =
        store.tasks.where((t) => t.assignedActorId == actor.id).toList();
    final hasBlocked = actorTasks
        .any((t) => store.effectiveTaskStatus(t) == TaskStatus.blocked);
    if (hasBlocked) {
      return (
        label: 'Blocked',
        color: Colors.red.shade700,
        icon: Icons.error_outline_rounded,
      );
    }
    final hasRunning = actorTasks
        .any((t) => store.effectiveTaskStatus(t) == TaskStatus.inProgress);
    if (hasRunning) {
      return (
        label: 'Working',
        color: FarmTheme.harvestGold,
        icon: Icons.engineering_rounded,
      );
    }
    return (
      label: 'Active',
      color: FarmTheme.forestGreen,
      icon: Icons.check_circle_outline_rounded,
    );
  }

  @override
  Widget build(BuildContext context) {
    final store = widget.store;
    final df = DateFormat('MMM d, y • HH:mm');
    final filtered = _filterType == null
        ? store.actors
        : store.actors.where((a) => a.actorType == _filterType).toList();

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Workers',
                    style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${filtered.length} of ${store.actors.length} actors • Humans, Bots & Robots',
                    style: TextStyle(fontSize: 12, color: Colors.grey.shade700),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            ChoiceChip(
              label: Text('All (${store.actors.length})'),
              selected: _filterType == null,
              onSelected: (_) => setState(() => _filterType = null),
            ),
            for (final type in ActorType.values)
              ChoiceChip(
                avatar: Icon(
                  FarmTheme.iconForActor(type),
                  size: 16,
                  color: FarmTheme.colorForActor(type),
                ),
                label: Text(
                  '${type.displayName} (${store.actors.where((a) => a.actorType == type).length})',
                ),
                selected: _filterType == type,
                onSelected: (_) => setState(() => _filterType = type),
              ),
          ],
        ),
        const SizedBox(height: 14),
        if (filtered.isEmpty)
          const Card(
            child: Padding(
              padding: EdgeInsets.all(20),
              child: Text(
                'No actors match this filter. Add actors from Settings.',
                textAlign: TextAlign.center,
              ),
            ),
          )
        else
          for (final actor in filtered)
            _buildWorkerCard(context, store, actor, df),
      ],
    );
  }

  Widget _buildWorkerCard(
    BuildContext context,
    FarmStore store,
    Actor actor,
    DateFormat df,
  ) {
    final assignedAssets =
        store.assets.where((a) => a.assignedActorId == actor.id).toList();
    final actorTasks =
        store.tasks.where((t) => t.assignedActorId == actor.id).toList();
    final status = _actorStatus(store, actor);
    final locationLabel = store.resolveActorLocationLabel(actor);
    final isOutside = locationLabel == 'Outside';
    final lastLoginLabel = actor.lastSeenAt != null
        ? df.format(actor.lastSeenAt!.toLocal())
        : 'Never';
    final color = FarmTheme.colorForActor(actor.actorType);

    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: ExpansionTile(
        leading: CircleAvatar(
          backgroundColor: color.withValues(alpha: 0.14),
          child: Icon(FarmTheme.iconForActor(actor.actorType), color: color),
        ),
        title: Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              actor.name,
              style: TextStyle(
                fontWeight: FontWeight.w600,
                color: actor.active ? null : Colors.grey.shade500,
              ),
            ),
            Text(
              '(${actor.actorType.displayName} • ${actor.role.displayName})',
              style: TextStyle(fontSize: 12, color: Colors.grey.shade700),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: status.color.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(status.icon, size: 13, color: status.color),
                  const SizedBox(width: 4),
                  Text(
                    status.label,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: status.color,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        subtitle: Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Wrap(
            spacing: 16,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    isOutside
                        ? Icons.location_off_outlined
                        : Icons.location_on_rounded,
                    size: 15,
                    color: isOutside
                        ? Colors.grey.shade600
                        : FarmTheme.forestGreen,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    'Location: $locationLabel',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: isOutside
                          ? Colors.grey.shade600
                          : FarmTheme.forestGreen,
                    ),
                  ),
                ],
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.login_rounded,
                    size: 14,
                    color: Colors.grey.shade700,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    'Last login: $lastLoginLabel',
                    style: TextStyle(
                      fontSize: 12,
                      color: Colors.grey.shade700,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (actor.hardwareId != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(
                'Hardware ID: ${actor.hardwareId}',
                style: TextStyle(fontSize: 12, color: Colors.grey.shade700),
              ),
            ),
          if (actor.capabilities.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  for (final cap in actor.capabilities)
                    Chip(
                      label: Text(cap, style: const TextStyle(fontSize: 11)),
                      visualDensity: VisualDensity.compact,
                    ),
                ],
              ),
            ),
          Text(
            'Assigned Assets (${assignedAssets.length})',
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 4),
          if (assignedAssets.isEmpty)
            Text(
              'No assets assigned.',
              style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
            )
          else
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                for (final asset in assignedAssets)
                  Chip(
                    avatar: const Icon(Icons.agriculture_rounded, size: 14),
                    label: Text(asset.name, style: const TextStyle(fontSize: 12)),
                    visualDensity: VisualDensity.compact,
                  ),
              ],
            ),
          const SizedBox(height: 10),
          Text(
            'Assigned Tasks (${actorTasks.length})',
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 4),
          if (actorTasks.isEmpty)
            Text(
              'No tasks assigned.',
              style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
            )
          else
            for (final task in actorTasks)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Row(
                  children: [
                    Icon(
                      store.effectiveTaskStatus(task) == TaskStatus.done
                          ? Icons.check_circle_rounded
                          : store.effectiveTaskStatus(task) ==
                                  TaskStatus.inProgress
                              ? Icons.timelapse_rounded
                              : Icons.schedule_rounded,
                      size: 16,
                      color: store.effectiveTaskStatus(task) == TaskStatus.done
                          ? FarmTheme.forestGreen
                          : FarmTheme.harvestGold,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        task.title,
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                    Text(
                      store.effectiveTaskStatus(task).displayName,
                      style: TextStyle(
                        fontSize: 11,
                        color: Colors.grey.shade700,
                      ),
                    ),
                  ],
                ),
              ),
        ],
      ),
    );
  }
}
