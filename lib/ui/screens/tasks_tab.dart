import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:myfarm_shared/myfarm_shared.dart';

import '../../services/farm_store.dart';
import '../theme/farm_theme.dart';

/// Shared Admin dialog for creating a new [FarmTask] with optional Due Date,
/// assignee (Human / Bot / Robot), target location, and priority.
Future<void> showCreateTaskDialog(
  BuildContext context,
  FarmStore store, {
  String? initialTitle,
  String? initialDescription,
  String? initialLocationId,
  String? initialAssetId,
}) async {
  final titleCtrl = TextEditingController(text: initialTitle ?? '');
  final descCtrl = TextEditingController(text: initialDescription ?? '');
  var priority = TaskPriority.medium;
  Actor? assignee = store.actors.isNotEmpty ? store.actors.first : null;
  LocationNode? location = store.locationById(initialLocationId);
  DateTime? dueDate;

  final saved = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setDialogState) => AlertDialog(
        title: const Text('Create Farm Task / Mission'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: titleCtrl,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: 'Task Title *',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: descCtrl,
                maxLines: 2,
                decoration: const InputDecoration(
                  labelText: 'Instructions / Parameters (optional)',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<Actor?>(
                initialValue: assignee,
                decoration: const InputDecoration(
                  labelText: 'Assign to Human, Bot, or Robot',
                  border: OutlineInputBorder(),
                ),
                items: [
                  const DropdownMenuItem<Actor?>(
                    value: null,
                    child: Text('Unassigned'),
                  ),
                  ...store.actors.where((a) => a.active).map(
                        (a) => DropdownMenuItem<Actor?>(
                          value: a,
                          child: Text(
                            '${a.name} (${a.actorType.displayName})',
                          ),
                        ),
                      ),
                ],
                onChanged: (v) => setDialogState(() => assignee = v),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<LocationNode?>(
                initialValue: location,
                decoration: const InputDecoration(
                  labelText: 'Target Location (optional)',
                  border: OutlineInputBorder(),
                ),
                items: [
                  const DropdownMenuItem<LocationNode?>(
                    value: null,
                    child: Text('Whole Farm'),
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
              DropdownButtonFormField<TaskPriority>(
                initialValue: priority,
                decoration: const InputDecoration(
                  labelText: 'Priority',
                  border: OutlineInputBorder(),
                ),
                items: TaskPriority.values
                    .map(
                      (p) => DropdownMenuItem(
                        value: p,
                        child: Text(p.displayName),
                      ),
                    )
                    .toList(),
                onChanged: (v) {
                  if (v != null) setDialogState(() => priority = v);
                },
              ),
              const SizedBox(height: 12),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.calendar_today_rounded, size: 20),
                title: Text(
                  dueDate == null
                      ? 'Schedule / Due Date (optional)'
                      : 'Due: ${DateFormat('EEE, MMM d, y').format(dueDate!)}',
                  style: const TextStyle(fontSize: 13),
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (dueDate != null)
                      IconButton(
                        tooltip: 'Clear Date',
                        icon: const Icon(Icons.clear, size: 18),
                        onPressed: () => setDialogState(() => dueDate = null),
                      ),
                    TextButton(
                      onPressed: () async {
                        final now = DateTime.now();
                        final picked = await showDatePicker(
                          context: ctx,
                          initialDate: dueDate ?? now.add(const Duration(days: 1)),
                          firstDate: now.subtract(const Duration(days: 1)),
                          lastDate: now.add(const Duration(days: 365)),
                        );
                        if (picked != null) {
                          setDialogState(() => dueDate = picked);
                        }
                      },
                      child: Text(dueDate == null ? 'Pick Date' : 'Change'),
                    ),
                  ],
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
            child: const Text('Create Task'),
          ),
        ],
      ),
    ),
  );

  if (saved == true && titleCtrl.text.trim().isNotEmpty) {
    await store.createTask(
      title: titleCtrl.text.trim(),
      description: descCtrl.text.trim(),
      priority: priority,
      assignedActor: assignee,
      locationNodeId: location?.id,
      assetId: initialAssetId,
      dueDate: dueDate,
    );
  }
}

/// Dedicated Tasks screen with two tabs:
/// 1. **Running** — all active (`inProgress` / `blocked`) tasks across Humans,
///    Bots, and Robots (scoped to assigned tasks for non-Admin actors).
/// 2. **Upcoming** — all scheduled / queued (`pending`) tasks.
class TasksTab extends StatelessWidget {
  final FarmStore store;
  const TasksTab({super.key, required this.store});

  Color _priorityColor(TaskPriority priority) => switch (priority) {
        TaskPriority.low => Colors.grey.shade600,
        TaskPriority.medium => FarmTheme.forestGreen,
        TaskPriority.high => FarmTheme.harvestGold,
        TaskPriority.urgent => Colors.red.shade700,
      };

  Widget _buildTaskList(
    BuildContext context, {
    required List<FarmTask> tasks,
    required bool isRunningTab,
    required DateFormat df,
  }) {
    if (tasks.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                isRunningTab
                    ? Icons.play_circle_outline_rounded
                    : Icons.event_available_rounded,
                size: 48,
                color: Colors.grey.shade400,
              ),
              const SizedBox(height: 12),
              Text(
                isRunningTab
                    ? 'No running tasks right now.'
                    : 'No upcoming tasks scheduled.',
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      color: Colors.grey.shade700,
                    ),
              ),
              const SizedBox(height: 4),
              Text(
                isRunningTab
                    ? 'Start an upcoming task or wait for a Human, Bot, or Robot to claim one.'
                    : (store.isAdmin
                        ? 'Tap "New Task" to schedule a task for a Human, Bot, or Robot.'
                        : 'New tasks assigned to you by the Admin will appear here.'),
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
              ),
            ],
          ),
        ),
      );
    }

    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 84),
      itemCount: tasks.length,
      itemBuilder: (ctx, i) {
        final task = tasks[i];
        final status = store.effectiveTaskStatus(task);
        final latestEvt = store.latestEventForTask(task.id);
        final assignee = store.actorById(task.assignedActorId);
        final loc = store.locationById(task.locationNodeId);
        final actorType = assignee?.actorType ?? task.assignedActorType;

        return Card(
          margin: const EdgeInsets.only(bottom: 10),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: ListTile(
              leading: CircleAvatar(
                backgroundColor: (status == TaskStatus.blocked
                        ? Colors.red.shade700
                        : isRunningTab
                            ? FarmTheme.harvestGold
                            : FarmTheme.forestGreen)
                    .withValues(alpha: 0.14),
                child: Icon(
                  status == TaskStatus.blocked
                      ? Icons.error_outline_rounded
                      : isRunningTab
                          ? Icons.timelapse_rounded
                          : Icons.schedule_rounded,
                  color: status == TaskStatus.blocked
                      ? Colors.red.shade700
                      : isRunningTab
                          ? FarmTheme.harvestGold
                          : FarmTheme.forestGreen,
                ),
              ),
              title: Row(
                children: [
                  Expanded(
                    child: Text(
                      task.title,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: _priorityColor(task.priority).withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      task.priority.displayName,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: _priorityColor(task.priority),
                      ),
                    ),
                  ),
                ],
              ),
              subtitle: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (task.description != null && task.description!.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        task.description!,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 10,
                    runSpacing: 4,
                    children: [
                      Text(
                        status.displayName,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: status == TaskStatus.blocked
                              ? Colors.red.shade700
                              : Colors.grey.shade800,
                        ),
                      ),
                      if (assignee != null)
                        Text(
                          '• ${assignee.name} (${assignee.actorType.displayName})',
                          style: const TextStyle(fontSize: 12),
                        ),
                      if (loc != null)
                        Text(
                          '• ${loc.name}',
                          style: const TextStyle(fontSize: 12),
                        ),
                      if (task.dueDate != null)
                        Text(
                          '• Due ${DateFormat('MMM d').format(task.dueDate!.toLocal())}',
                          style: TextStyle(
                            fontSize: 12,
                            color: FarmTheme.forestGreen,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      if (latestEvt != null)
                        Text(
                          '• Updated ${df.format(latestEvt.timestamp.toLocal())}',
                          style: TextStyle(
                            fontSize: 11,
                            color: Colors.grey.shade600,
                          ),
                        ),
                    ],
                  ),
                ],
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (isRunningTab)
                    FilledButton.tonalIcon(
                      onPressed: () =>
                          store.recordTaskEvent(task, TaskEventType.completed),
                      icon: const Icon(Icons.check_rounded, size: 16),
                      label: const Text('Done'),
                    )
                  else
                    FilledButton.tonalIcon(
                      onPressed: () =>
                          store.recordTaskEvent(task, TaskEventType.started),
                      icon: const Icon(Icons.play_arrow_rounded, size: 16),
                      label: const Text('Start'),
                    ),
                  const SizedBox(width: 4),
                  PopupMenuButton<TaskEventType>(
                    tooltip: 'Update Task Status',
                    onSelected: (evt) => store.recordTaskEvent(task, evt),
                    itemBuilder: (_) => const [
                      PopupMenuItem(
                        value: TaskEventType.started,
                        child: Text('Mark Running'),
                      ),
                      PopupMenuItem(
                        value: TaskEventType.blocked,
                        child: Text('Mark Blocked'),
                      ),
                      PopupMenuItem(
                        value: TaskEventType.completed,
                        child: Text('Mark Completed'),
                      ),
                    ],
                    child: Padding(
                      padding: const EdgeInsets.all(6),
                      child: actorType != null
                          ? Icon(
                              FarmTheme.iconForActor(actorType),
                              color: FarmTheme.colorForActor(actorType),
                            )
                          : const Icon(Icons.more_vert),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final df = DateFormat('MMM d, HH:mm');
    final running = store.runningTasks;
    final upcoming = store.upcomingTasks;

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
                    icon: const Icon(Icons.play_circle_outline_rounded),
                    text: 'Running (${running.length})',
                  ),
                  Tab(
                    icon: const Icon(Icons.upcoming_rounded),
                    text: 'Upcoming (${upcoming.length})',
                  ),
                ],
              ),
            ),
            Expanded(
              child: TabBarView(
                children: [
                  _buildTaskList(
                    context,
                    tasks: running,
                    isRunningTab: true,
                    df: df,
                  ),
                  _buildTaskList(
                    context,
                    tasks: upcoming,
                    isRunningTab: false,
                    df: df,
                  ),
                ],
              ),
            ),
          ],
        ),
        floatingActionButton: store.isAdmin
            ? FloatingActionButton.extended(
                heroTag: 'tasks_add_fab',
                onPressed: () => showCreateTaskDialog(context, store),
                icon: const Icon(Icons.add_task_rounded),
                label: const Text('New Task'),
              )
            : null,
      ),
    );
  }
}
