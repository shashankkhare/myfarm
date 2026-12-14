import 'package:flutter/material.dart';

import '../../services/farm_store.dart';
import '../theme/farm_theme.dart';
import 'assets_tab.dart';
import 'farm_map_tab.dart';
import 'sync_actors_tab.dart';
import 'tasks_logs_tab.dart';
import 'tasks_tab.dart';
import 'workers_tab.dart';

class HomeShell extends StatefulWidget {
  final FarmStore store;
  const HomeShell({super.key, required this.store});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _selectedIndex = 0;

  @override
  Widget build(BuildContext context) {
    final store = widget.store;
    final wide = MediaQuery.sizeOf(context).width >= 820;

    final pages = [
      FarmMapTab(store: store),
      AssetsTab(store: store),
      TasksTab(store: store),
      WorkersTab(store: store),
      TasksLogsTab(store: store),
      SyncActorsTab(store: store),
    ];

    const destinations = [
      NavigationDestination(
        icon: Icon(Icons.home_outlined),
        selectedIcon: Icon(Icons.home_rounded),
        label: 'Home',
      ),
      NavigationDestination(
        icon: Icon(Icons.agriculture_outlined),
        selectedIcon: Icon(Icons.agriculture_rounded),
        label: 'Assets',
      ),
      NavigationDestination(
        icon: Icon(Icons.task_alt_outlined),
        selectedIcon: Icon(Icons.task_alt_rounded),
        label: 'Tasks',
      ),
      NavigationDestination(
        icon: Icon(Icons.groups_outlined),
        selectedIcon: Icon(Icons.groups_rounded),
        label: 'Workers',
      ),
      NavigationDestination(
        icon: Icon(Icons.visibility_outlined),
        selectedIcon: Icon(Icons.visibility_rounded),
        label: 'Logs & AI',
      ),
      NavigationDestination(
        icon: Icon(Icons.settings_outlined),
        selectedIcon: Icon(Icons.settings_rounded),
        label: 'Settings',
      ),
    ];

    final activeActor = store.activeActor;

    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            const Icon(Icons.eco_rounded),
            const SizedBox(width: 8),
            Text(store.farm?.name ?? 'MyFarm'),
          ],
        ),
        actions: [
          if (activeActor != null)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Chip(
                avatar: Icon(
                  FarmTheme.iconForActor(activeActor.actorType),
                  size: 16,
                  color: FarmTheme.colorForActor(activeActor.actorType),
                ),
                label: Text(
                  '${activeActor.name} (${activeActor.role.displayName})',
                  style: const TextStyle(fontSize: 12),
                ),
                backgroundColor: Colors.white,
              ),
            ),
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: Tooltip(
              message: store.syncStatus.label,
              child: Icon(
                store.syncStatus.isActive
                    ? Icons.sync_rounded
                    : Icons.offline_pin_rounded,
              ),
            ),
          ),
        ],
      ),
      body: Row(
        children: [
          if (wide)
            NavigationRail(
              selectedIndex: _selectedIndex,
              onDestinationSelected: (i) => setState(() => _selectedIndex = i),
              labelType: NavigationRailLabelType.all,
              destinations: destinations
                  .map(
                    (d) => NavigationRailDestination(
                      icon: d.icon,
                      selectedIcon: d.selectedIcon,
                      label: Text(d.label),
                    ),
                  )
                  .toList(),
            ),
          Expanded(child: pages[_selectedIndex]),
        ],
      ),
      bottomNavigationBar: wide
          ? null
          : NavigationBar(
              selectedIndex: _selectedIndex,
              onDestinationSelected: (i) => setState(() => _selectedIndex = i),
              destinations: destinations,
            ),
    );
  }
}
