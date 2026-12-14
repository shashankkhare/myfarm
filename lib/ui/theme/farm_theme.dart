import 'package:flutter/material.dart';
import 'package:myfarm_shared/myfarm_shared.dart';

class FarmTheme {
  static const Color forestGreen = Color(0xFF2D5A27);
  static const Color leafGreen = Color(0xFF4F8A3E);
  static const Color warmSoil = Color(0xFF7B4B2A);
  static const Color harvestGold = Color(0xFFD49A2A);
  static const Color creamSurface = Color(0xFFF6F7F2);

  static ThemeData light() {
    final scheme = ColorScheme.fromSeed(
      seedColor: forestGreen,
      primary: forestGreen,
      secondary: warmSoil,
      tertiary: harvestGold,
      surface: creamSurface,
    );

    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: creamSurface,
      appBarTheme: AppBarTheme(
        backgroundColor: forestGreen,
        foregroundColor: Colors.white,
        elevation: 0,
        centerTitle: false,
      ),
      cardTheme: CardThemeData(
        color: Colors.white,
        elevation: 1,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: Colors.grey.shade200),
        ),
      ),
      chipTheme: ChipThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    );
  }

  static IconData iconForLocation(LocationKind kind) => switch (kind) {
        LocationKind.zone => Icons.grid_view_rounded,
        LocationKind.subZone => Icons.layers_rounded,
        LocationKind.bed => Icons.view_stream_rounded,
        LocationKind.tree => Icons.park_rounded,
        LocationKind.structure => Icons.house_siding_rounded,
        LocationKind.line => Icons.timeline_rounded,
      };

  static Color colorForLocation(LocationKind kind) => switch (kind) {
        LocationKind.zone => forestGreen,
        LocationKind.subZone => Colors.teal.shade700,
        LocationKind.bed => warmSoil,
        LocationKind.tree => Colors.green.shade800,
        LocationKind.structure => Colors.blueGrey.shade700,
        LocationKind.line => Colors.blue.shade700,
      };

  static IconData iconForAsset(AssetCategory category) => switch (category) {
        AssetCategory.equipment => Icons.build_rounded,
        AssetCategory.tool => Icons.handyman_rounded,
        AssetCategory.machinery => Icons.agriculture_rounded,
        AssetCategory.inputInventory => Icons.inventory_2_rounded,
        AssetCategory.livestock => Icons.pets_rounded,
        AssetCategory.treeOrCrop => Icons.eco_rounded,
        AssetCategory.sensor => Icons.sensors_rounded,
        AssetCategory.robot => Icons.smart_toy_rounded,
        AssetCategory.infrastructure => Icons.water_drop_rounded,
        AssetCategory.other => Icons.category_rounded,
      };

  static IconData iconForActor(ActorType type) => switch (type) {
        ActorType.human => Icons.person_rounded,
        ActorType.bot => Icons.memory_rounded,
        ActorType.robot => Icons.precision_manufacturing_rounded,
      };

  static Color colorForActor(ActorType type) => switch (type) {
        ActorType.human => forestGreen,
        ActorType.bot => Colors.indigo.shade700,
        ActorType.robot => Colors.deepOrange.shade700,
      };
}
