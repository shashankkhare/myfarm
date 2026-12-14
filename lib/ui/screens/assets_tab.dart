import 'package:flutter/material.dart';
import 'package:myfarm_shared/myfarm_shared.dart';
import 'package:uuid/uuid.dart';

import '../../services/esp32_node_provisioner.dart';
import '../../services/farm_store.dart';
import '../theme/farm_theme.dart';

/// Filterable list of all organic farm assets placed anywhere in the field.
class AssetsTab extends StatefulWidget {
  final FarmStore store;
  const AssetsTab({super.key, required this.store});

  @override
  State<AssetsTab> createState() => _AssetsTabState();
}

class _AssetsTabState extends State<AssetsTab> {
  AssetCategory? _selectedCategory;
  AssetMobility? _selectedMobility;
  String _search = '';

  Future<void> _showAddAssetDialog() async {
    final nameCtrl = TextEditingController();
    final codeCtrl = TextEditingController();
    final qtyCtrl = TextEditingController();
    final unitCtrl = TextEditingController();
    final fieldLabelCtrl = TextEditingController();

    var category = AssetCategory.infrastructure;
    var mobility = AssetMobility.immovable;
    LocationNode? selectedLocation;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Create Farm Asset'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SegmentedButton<AssetMobility>(
                  segments: const [
                    ButtonSegment(
                      value: AssetMobility.immovable,
                      icon: Icon(Icons.push_pin_rounded),
                      label: Text('Immovable'),
                    ),
                    ButtonSegment(
                      value: AssetMobility.movable,
                      icon: Icon(Icons.directions_run_rounded),
                      label: Text('Movable'),
                    ),
                  ],
                  selected: {mobility},
                  onSelectionChanged: (sel) =>
                      setDialogState(() => mobility = sel.first),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: nameCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Asset Name',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<AssetCategory>(
                  initialValue: category,
                  decoration: const InputDecoration(
                    labelText: 'Category',
                    border: OutlineInputBorder(),
                  ),
                  items: AssetCategory.values
                      .map(
                        (c) => DropdownMenuItem(
                          value: c,
                          child: Text(c.displayName),
                        ),
                      )
                      .toList(),
                  onChanged: (v) {
                    if (v != null) {
                      setDialogState(() {
                        category = v;
                        mobility = AssetMobility.defaultForCategory(v);
                      });
                    }
                  },
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<LocationNode?>(
                  initialValue: selectedLocation,
                  decoration: const InputDecoration(
                    labelText: 'Place in Zone / Sub-Zone / Bed / Tree',
                    border: OutlineInputBorder(),
                  ),
                  items: [
                    const DropdownMenuItem<LocationNode?>(
                      value: null,
                      child: Text('Free Field Location (no node)'),
                    ),
                    ...widget.store.locations.map(
                      (loc) => DropdownMenuItem<LocationNode?>(
                        value: loc,
                        child: Text('${loc.kind.displayName}: ${loc.name}'),
                      ),
                    ),
                  ],
                  onChanged: (v) => setDialogState(() => selectedLocation = v),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: fieldLabelCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Field Spot / Landmark (optional)',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: qtyCtrl,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                          labelText: 'Quantity',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: unitCtrl,
                        decoration: const InputDecoration(
                          labelText: 'Unit (kg, L, head)',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: codeCtrl,
                  decoration: const InputDecoration(
                    labelText: 'QR / Asset Code (optional)',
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
              child: const Text('Save Asset'),
            ),
          ],
        ),
      ),
    );

    if (saved == true && nameCtrl.text.trim().isNotEmpty) {
      final placement = AssetPlacement(
        locationNodeId: selectedLocation?.id,
        zoneId: selectedLocation?.kind == LocationKind.zone
            ? selectedLocation?.id
            : selectedLocation?.zoneId,
        subZoneId: selectedLocation?.kind == LocationKind.subZone
            ? selectedLocation?.id
            : selectedLocation?.subZoneId,
        geoPoint:
            selectedLocation?.effectiveCenter ?? widget.store.farm?.center,
        fieldLabel: fieldLabelCtrl.text.trim().isEmpty
            ? null
            : fieldLabelCtrl.text.trim(),
      );

      await widget.store.createAsset(
        name: nameCtrl.text.trim(),
        category: category,
        mobility: mobility,
        code: codeCtrl.text.trim(),
        placement: placement,
        quantity: double.tryParse(qtyCtrl.text.trim()),
        unit: unitCtrl.text.trim(),
      );
    }
  }

  Future<void> _showAssignActorDialog(FarmAsset asset) async {
    if (!widget.store.isAdmin) return;
    final picked = await showDialog<Object?>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text('Assign "${asset.name}"'),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx, 'unassign'),
            child: const ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.person_off_outlined),
              title: Text('Unassigned'),
            ),
          ),
          for (final actor in widget.store.actors.where((a) => a.active))
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, actor),
              child: ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  FarmTheme.iconForActor(actor.actorType),
                  color: FarmTheme.colorForActor(actor.actorType),
                ),
                title: Text(actor.name),
                subtitle: Text(
                  '${actor.actorType.displayName} • ${actor.role.displayName}',
                ),
              ),
            ),
        ],
      ),
    );
    if (picked == 'unassign') {
      await widget.store.assignAssetToActor(asset, null);
    } else if (picked is Actor) {
      await widget.store.assignAssetToActor(asset, picked);
    }
  }

  Future<void> _showRegisterNodeDialog() async {
    if (!widget.store.isAdmin) return;
    final nameCtrl = TextEditingController(text: 'Bed 1 Soil & Climate Sensor');
    final knownGatewayMacs = widget.store.assets
        .where((a) => a.attributes['nodeType'] == 'esp32_gateway')
        .map((a) => (a.attributes['mac'] ?? a.code ?? '').toString())
        .where((m) => m.isNotEmpty)
        .toSet();

    var probedPorts = await Esp32NodeProvisioner.probeSerialPorts(
      knownGatewayMacs: knownGatewayMacs,
    );
    if (!mounted) return;

    var asGateway = false;
    ProbedUsbPort? pickDefaultPort(
      List<ProbedUsbPort> list,
      bool gatewayMode,
    ) {
      if (list.isEmpty) return null;
      if (!gatewayMode) {
        for (final p in list) {
          if (!p.isGateway) return p;
        }
      }
      return list.first;
    }

    var selectedPort = pickDefaultPort(probedPorts, asGateway);
    LocationNode? selectedLocation = widget.store.locations
        .cast<LocationNode?>()
        .firstWhere((l) => l?.kind == LocationKind.bed, orElse: () => null);
    var isTHigrow = true;
    var hasValveRelay = false;

    var busy = false;
    var probing = false;
    String? statusMsg;
    String? errorMsg;
    NodeRegistrationHandshake? handshake;
    final generatedAssetId =
        'asset_node_${const Uuid().v4().substring(0, 8)}';

    final registered = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final isProtectedGatewayBlocked =
              !asGateway && (selectedPort?.isGateway ?? false);

          return AlertDialog(
            title: const Row(
              children: [
                Icon(Icons.usb_rounded, color: FarmTheme.forestGreen),
                SizedBox(width: 8),
                Text('Register Hardware Node (USB)'),
              ],
            ),
            content: SizedBox(
              width: 490,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'MyFarm probes each USB port to distinguish your active Workstation Mesh Gateway from new field sensor/valve boards.',
                      style: TextStyle(fontSize: 12),
                    ),
                    const SizedBox(height: 12),
                    SegmentedButton<bool>(
                      segments: const [
                        ButtonSegment(
                          value: false,
                          icon: Icon(Icons.sensors_rounded, size: 16),
                          label: Text('Field Sensor / Valve'),
                        ),
                        ButtonSegment(
                          value: true,
                          icon: Icon(Icons.router_rounded, size: 16),
                          label: Text('Mesh Root Gateway'),
                        ),
                      ],
                      selected: {asGateway},
                      onSelectionChanged: busy
                          ? null
                          : (sel) => setDialogState(() {
                                asGateway = sel.first;
                                selectedPort =
                                    pickDefaultPort(probedPorts, asGateway);
                                nameCtrl.text = asGateway
                                    ? 'Workstation Mesh Root Gateway'
                                    : 'Bed 1 Soil & Climate Sensor';
                              }),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: DropdownButtonFormField<ProbedUsbPort?>(
                            initialValue: selectedPort,
                            isExpanded: true,
                            decoration: const InputDecoration(
                              labelText: 'USB Serial Port (Auto-Identified)',
                              border: OutlineInputBorder(),
                              isDense: true,
                            ),
                            items: probedPorts.isEmpty
                                ? const [
                                    DropdownMenuItem<ProbedUsbPort?>(
                                      value: null,
                                      child: Text('No USB board detected'),
                                    ),
                                  ]
                                : probedPorts
                                    .map(
                                      (p) => DropdownMenuItem<ProbedUsbPort?>(
                                        value: p,
                                        child: Text(
                                          p.label,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                    )
                                    .toList(),
                            onChanged: (busy || probing)
                                ? null
                                : (v) => setDialogState(() => selectedPort = v),
                          ),
                        ),
                        const SizedBox(width: 6),
                        IconButton(
                          tooltip: 'Re-probe USB Ports',
                          onPressed: (busy || probing)
                              ? null
                              : () async {
                                  setDialogState(() => probing = true);
                                  final fresh = await Esp32NodeProvisioner
                                      .probeSerialPorts(
                                    knownGatewayMacs: knownGatewayMacs,
                                  );
                                  if (!ctx.mounted) return;
                                  setDialogState(() {
                                    probing = false;
                                    probedPorts = fresh;
                                    selectedPort =
                                        pickDefaultPort(fresh, asGateway);
                                  });
                                },
                          icon: probing
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.refresh_rounded),
                        ),
                      ],
                    ),
                    if (isProtectedGatewayBlocked)
                      Container(
                        margin: const EdgeInsets.only(top: 8),
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: Colors.amber.shade50,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: Colors.amber.shade400),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.shield_outlined,
                              size: 18,
                              color: Colors.amber.shade900,
                            ),
                            const SizedBox(width: 8),
                            const Expanded(
                              child: Text(
                                'This port is your active Mesh Root Gateway. Plug your new sensor/valve board into another USB port (e.g. /dev/ttyUSB1) and click Refresh.',
                                style: TextStyle(fontSize: 11),
                              ),
                            ),
                          ],
                        ),
                      ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: nameCtrl,
                      enabled: !busy,
                      decoration: const InputDecoration(
                        labelText: 'Node Name *',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                    if (!asGateway) ...[
                      const SizedBox(height: 10),
                      DropdownButtonFormField<LocationNode?>(
                        initialValue: selectedLocation,
                        decoration: const InputDecoration(
                          labelText: 'Target Zone / Sub-Zone / Bed',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                        items: [
                          const DropdownMenuItem<LocationNode?>(
                            value: null,
                            child: Text('Unassigned / Whole Farm'),
                          ),
                          ...widget.store.locations.map(
                            (loc) => DropdownMenuItem<LocationNode?>(
                              value: loc,
                              child:
                                  Text('${loc.kind.displayName}: ${loc.name}'),
                            ),
                          ),
                        ],
                        onChanged: busy
                            ? null
                            : (v) => setDialogState(() => selectedLocation = v),
                      ),
                      const SizedBox(height: 10),
                      SegmentedButton<bool>(
                        segments: const [
                          ButtonSegment(
                            value: true,
                            icon: Icon(Icons.eco_outlined, size: 16),
                            label: Text('LilyGO T-Higrow'),
                          ),
                          ButtonSegment(
                            value: false,
                            icon: Icon(Icons.memory_rounded, size: 16),
                            label: Text('ESP32 DevKit'),
                          ),
                        ],
                        selected: {isTHigrow},
                        onSelectionChanged: busy
                            ? null
                            : (sel) =>
                                setDialogState(() => isTHigrow = sel.first),
                      ),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        title: const Text('Solenoid Valve Relay Attached'),
                        subtitle: const Text(
                          'Enable if a 5V relay/valve is wired to this node',
                          style: TextStyle(fontSize: 11),
                        ),
                        value: hasValveRelay,
                        onChanged: busy
                            ? null
                            : (v) => setDialogState(() => hasValveRelay = v),
                      ),
                    ],
                    const SizedBox(height: 8),
                    if (busy)
                      Row(
                        children: [
                          const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              statusMsg ?? 'Working...',
                              style: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    if (errorMsg != null)
                      Container(
                        margin: const EdgeInsets.only(top: 8),
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: Colors.red.shade50,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: Colors.red.shade200),
                        ),
                        child: Text(
                          errorMsg!,
                          style: TextStyle(
                            fontSize: 11,
                            color: Colors.red.shade800,
                          ),
                        ),
                      ),
                    if (handshake != null)
                      Container(
                        margin: const EdgeInsets.only(top: 8),
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: FarmTheme.forestGreen.withValues(alpha: 0.08),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color:
                                FarmTheme.forestGreen.withValues(alpha: 0.35),
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Row(
                              children: [
                                Icon(
                                  Icons.verified_rounded,
                                  size: 16,
                                  color: FarmTheme.forestGreen,
                                ),
                                SizedBox(width: 6),
                                Text(
                                  'Hardware Verified & Responding!',
                                  style: TextStyle(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 12,
                                    color: FarmTheme.forestGreen,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            Text(
                              'MAC ID: ${handshake!.macAddress}',
                              style: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            Text(
                              'Status: ${handshake!.readingsSummary}',
                              style: const TextStyle(fontSize: 12),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: busy ? null : () => Navigator.pop(ctx, false),
                child: const Text('Cancel'),
              ),
              if (handshake == null)
                FilledButton.icon(
                  onPressed: (busy ||
                          probing ||
                          selectedPort == null ||
                          isProtectedGatewayBlocked)
                      ? null
                      : () async {
                          setDialogState(() {
                            busy = true;
                            errorMsg = null;
                            statusMsg = 'Starting firmware provisioner...';
                          });
                          try {
                            final result =
                                await Esp32NodeProvisioner.flashAndVerify(
                              port: selectedPort!.port,
                              farmId: widget.store.farm?.id ?? 'farm_myfarm',
                              assetId: generatedAssetId,
                              locationNodeId:
                                  selectedLocation?.id ?? 'unassigned',
                              isTHigrow: isTHigrow,
                              hasValveRelay: hasValveRelay,
                              asGateway: asGateway,
                              onProgress: (msg) {
                                if (ctx.mounted) {
                                  setDialogState(() => statusMsg = msg);
                                }
                              },
                            );
                            if (!ctx.mounted) return;
                            setDialogState(() {
                              busy = false;
                              handshake = result;
                            });
                          } catch (e) {
                            if (!ctx.mounted) return;
                            setDialogState(() {
                              busy = false;
                              errorMsg = e.toString();
                            });
                          }
                        },
                  icon: const Icon(Icons.system_update_alt_rounded, size: 18),
                  label: const Text('Flash & Verify'),
                )
              else
                FilledButton.icon(
                  onPressed: () => Navigator.pop(ctx, true),
                  icon: const Icon(Icons.check_rounded, size: 18),
                  label: Text(
                    asGateway ? 'Register Gateway' : 'Register Node',
                  ),
                ),
            ],
          );
        },
      ),
    );

    if (registered == true && handshake != null) {
      await widget.store.registerEsp32Node(
        assetId: generatedAssetId,
        name: nameCtrl.text.trim().isNotEmpty
            ? nameCtrl.text.trim()
            : (asGateway
                ? 'Mesh Gateway ${handshake!.macAddress}'
                : 'ESP32 Node ${handshake!.macAddress}'),
        handshake: handshake!,
        isTHigrow: isTHigrow,
        hasValveRelay: hasValveRelay,
        location: asGateway ? null : selectedLocation,
      );
    }
  }

  Future<void> _confirmDeregisterNode(FarmAsset asset) async {
    final mac = asset.attributes['mac'] ?? asset.code ?? 'unknown';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Deregister Sensor / Valve Node'),
        content: Text(
          'Deregister "${asset.name}" (MAC: $mac) from this farm workstation?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red.shade700),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Deregister'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await widget.store.deregisterEsp32Node(asset);
    }
  }

  @override
  Widget build(BuildContext context) {
    final filtered = widget.store.assets.where((a) {
      if (_selectedMobility != null && a.mobility != _selectedMobility) {
        return false;
      }
      if (_selectedCategory != null && a.category != _selectedCategory) {
        return false;
      }
      if (_search.isNotEmpty &&
          !a.name.toLowerCase().contains(_search.toLowerCase())) {
        return false;
      }
      return true;
    }).toList();

    return Scaffold(
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: TextField(
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search),
                hintText: 'Search equipment, compost, livestock, robots...',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              onChanged: (v) => setState(() => _search = v),
            ),
          ),
          SizedBox(
            height: 44,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              children: [
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: const Text('All'),
                    selected: _selectedMobility == null && _selectedCategory == null,
                    onSelected: (_) => setState(() {
                      _selectedMobility = null;
                      _selectedCategory = null;
                    }),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: const Text('Immovable'),
                    selected: _selectedMobility == AssetMobility.immovable,
                    onSelected: (_) => setState(
                      () => _selectedMobility =
                          _selectedMobility == AssetMobility.immovable
                              ? null
                              : AssetMobility.immovable,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: const Text('Movable'),
                    selected: _selectedMobility == AssetMobility.movable,
                    onSelected: (_) => setState(
                      () => _selectedMobility =
                          _selectedMobility == AssetMobility.movable
                              ? null
                              : AssetMobility.movable,
                    ),
                  ),
                ),
                for (final cat in AssetCategory.values)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(cat.displayName),
                      selected: _selectedCategory == cat,
                      onSelected: (_) => setState(
                        () => _selectedCategory =
                            _selectedCategory == cat ? null : cat,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 84),
              itemCount: filtered.length,
              itemBuilder: (ctx, i) {
                final asset = filtered[i];
                final assignee = widget.store.actorById(asset.assignedActorId);
                return Card(
                  margin: const EdgeInsets.only(bottom: 10),
                  child: ListTile(
                    leading: CircleAvatar(
                      backgroundColor:
                          FarmTheme.warmSoil.withValues(alpha: 0.14),
                      child: Icon(
                        FarmTheme.iconForAsset(asset.category),
                        color: FarmTheme.warmSoil,
                      ),
                    ),
                    title: Text(
                      asset.name,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    subtitle: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${asset.mobility.displayName} • ${asset.category.displayName} • ${widget.store.describePlacement(asset.placement)}',
                        ),
                        if (asset.attributes['nodeType'] == 'esp32_mesh' ||
                            asset.attributes['nodeType'] == 'esp32_gateway')
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Text(
                              '${asset.attributes['nodeType'] == 'esp32_gateway' ? 'GATEWAY' : 'NODE'} • MAC: ${asset.attributes['mac'] ?? asset.code ?? ''} • ${asset.attributes['readingsSummary'] ?? 'Registered'}',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: asset.attributes['nodeType'] ==
                                        'esp32_gateway'
                                    ? Colors.deepPurple.shade700
                                    : Colors.blue.shade800,
                              ),
                            ),
                          ),
                        if (assignee != null)
                          Text(
                            'Assigned: ${assignee.name} (${assignee.actorType.displayName})',
                            style: const TextStyle(
                              fontWeight: FontWeight.w600,
                              color: FarmTheme.forestGreen,
                            ),
                          ),
                        if (asset.quantity != null)
                          Text(
                            'Stock: ${asset.quantity} ${asset.unit ?? ''}',
                            style: const TextStyle(fontWeight: FontWeight.w500),
                          ),
                      ],
                    ),
                    trailing: Wrap(
                      spacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (widget.store.isAdmin &&
                            (asset.attributes['nodeType'] == 'esp32_mesh' ||
                                asset.attributes['nodeType'] ==
                                    'esp32_gateway'))
                          IconButton(
                            tooltip: 'Deregister Hardware Node',
                            icon: Icon(
                              Icons.link_off_rounded,
                              color: Colors.red.shade700,
                            ),
                            onPressed: () => _confirmDeregisterNode(asset),
                          ),
                        if (widget.store.isAdmin)
                          IconButton(
                            tooltip: 'Assign Asset to Actor (Admin Only)',
                            icon: const Icon(Icons.assignment_ind_outlined),
                            onPressed: () => _showAssignActorDialog(asset),
                          ),
                        PopupMenuButton<AssetStatus>(
                          initialValue: asset.status,
                          onSelected: (status) =>
                              widget.store.updateAssetStatus(asset, status),
                          itemBuilder: (ctx) => AssetStatus.values
                              .map(
                                (s) => PopupMenuItem(
                                  value: s,
                                  child: Text(s.displayName),
                                ),
                              )
                              .toList(),
                          child: Chip(label: Text(asset.status.displayName)),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
      floatingActionButton: Wrap(
        spacing: 10,
        children: [
          if (widget.store.isAdmin)
            FloatingActionButton.extended(
              heroTag: 'assets_register_node',
              backgroundColor: Colors.blue.shade700,
              foregroundColor: Colors.white,
              onPressed: _showRegisterNodeDialog,
              icon: const Icon(Icons.usb_rounded),
              label: const Text('Register Node (USB)'),
            ),
          FloatingActionButton.extended(
            heroTag: 'assets_add',
            onPressed: _showAddAssetDialog,
            icon: const Icon(Icons.add_rounded),
            label: const Text('Add Asset'),
          ),
        ],
      ),
    );
  }
}
