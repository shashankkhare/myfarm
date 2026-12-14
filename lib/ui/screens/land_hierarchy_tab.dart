import 'package:flutter/material.dart';
import 'package:myfarm_shared/myfarm_shared.dart';

import '../../services/farm_store.dart';
import '../theme/farm_theme.dart';

/// Spatial hierarchy browser: Farm -> Plots -> Zones -> Beds / Trees / Structures.
class LandHierarchyTab extends StatelessWidget {
  final FarmStore store;
  const LandHierarchyTab({super.key, required this.store});

  Future<void> _showAddLocationDialog(
    BuildContext context, {
    LocationNode? parent,
  }) async {
    final allowedKinds = parent == null
        ? [LocationKind.zone]
        : parent.kind.allowedChildKinds;
    if (allowedKinds.isEmpty) return;

    var selectedKind = allowedKinds.first;
    final nameCtrl = TextEditingController();
    final codeCtrl = TextEditingController();
    final cropCtrl = TextEditingController();
    final areaCtrl = TextEditingController();

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(
            parent == null
                ? 'Add Plot'
                : 'Add inside ${parent.name}',
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (allowedKinds.length > 1)
                  DropdownButtonFormField<LocationKind>(
                    initialValue: selectedKind,
                    decoration: const InputDecoration(
                      labelText: 'Location Type',
                      border: OutlineInputBorder(),
                    ),
                    items: allowedKinds
                        .map(
                          (k) => DropdownMenuItem(
                            value: k,
                            child: Text(k.displayName),
                          ),
                        )
                        .toList(),
                    onChanged: (v) {
                      if (v != null) setDialogState(() => selectedKind = v);
                    },
                  ),
                const SizedBox(height: 12),
                TextField(
                  controller: nameCtrl,
                  decoration: InputDecoration(
                    labelText: '${selectedKind.displayName} Name',
                    border: const OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: codeCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Code / Tag (e.g. P-03, BD-102)',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: cropCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Crop / Tree Species (optional)',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: areaCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Area (m², optional)',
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
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );

    if (saved == true && nameCtrl.text.trim().isNotEmpty) {
      await store.createLocation(
        kind: selectedKind,
        name: nameCtrl.text.trim(),
        code: codeCtrl.text.trim(),
        parent: parent,
        speciesOrCrop: cropCtrl.text.trim(),
        areaSqMeters: double.tryParse(areaCtrl.text.trim()),
        geoPoint: parent?.effectiveCenter ?? store.farm?.center,
      );
    }
  }

  Widget _buildNodeTile(BuildContext context, LocationNode node, int depth) {
    final children = store.childrenOf(node.id);
    final placedAssets = store.assetsAtLocation(node.id);
    final color = FarmTheme.colorForLocation(node.kind);

    return Padding(
      padding: EdgeInsets.only(left: depth * 14.0, bottom: 8),
      child: Card(
        child: ExpansionTile(
          initiallyExpanded: depth == 0,
          leading: CircleAvatar(
            backgroundColor: color.withValues(alpha: 0.14),
            child: Icon(FarmTheme.iconForLocation(node.kind), color: color),
          ),
          title: Text(
            '${node.code != null ? '[${node.code}] ' : ''}${node.name}',
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          subtitle: Text(
            [
              node.kind.displayName,
              if (node.speciesOrCrop != null) node.speciesOrCrop!,
              if (node.areaSqMeters != null)
                '${node.areaSqMeters!.toStringAsFixed(0)} m²',
              '${placedAssets.length} asset(s)',
            ].join(' • '),
          ),
          trailing: node.kind.allowedChildKinds.isNotEmpty
              ? IconButton(
                  tooltip: 'Add child inside ${node.name}',
                  icon: const Icon(Icons.add_circle_outline),
                  onPressed: () => _showAddLocationDialog(context, parent: node),
                )
              : null,
          children: [
            if (children.isEmpty && placedAssets.isEmpty)
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text('No sub-locations or assets yet.'),
                ),
              ),
            for (final child in children)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: _buildNodeTile(context, child, depth + 1),
              ),
            if (placedAssets.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: placedAssets
                      .map(
                        (a) => Chip(
                          avatar: Icon(
                            FarmTheme.iconForAsset(a.category),
                            size: 16,
                          ),
                          label: Text(a.name),
                        ),
                      )
                      .toList(),
                ),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final zones = store.zones;

    return Scaffold(
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            'Farm Spatial Hierarchy',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 4),
          Text(
            'Organize ${store.farm?.name ?? 'your farm'} into Zones → Sub-Zones → Beds & Trees.',
            style: Theme.of(context).textTheme.bodyMedium,
          ),
          const SizedBox(height: 16),
          if (zones.isEmpty)
            const Card(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Text('No zones yet. Tap "+ Add Zone" to create one.'),
              ),
            )
          else
            for (final zone in zones) _buildNodeTile(context, zone, 0),
          const SizedBox(height: 72),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        heroTag: 'land_add_zone',
        onPressed: () => _showAddLocationDialog(context),
        icon: const Icon(Icons.add_rounded),
        label: const Text('Add Zone'),
      ),
    );
  }
}
