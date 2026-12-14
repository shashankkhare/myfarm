import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/painting.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';
import 'package:myfarm_shared/myfarm_shared.dart';
import 'package:path_provider/path_provider.dart';

/// 1x1 transparent PNG used when a raster map tile is not yet cached locally,
/// allowing the offline GIS coordinate grid and farm polygons to render cleanly
/// with zero network requests.
final Uint8List _transparentTilePng = Uint8List.fromList(const [
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
  0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
  0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
  0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
  0x42, 0x60, 0x82,
]);

/// Strictly offline [TileProvider] for `flutter_map` that reads cached slippy-map
/// tiles (`{z}/{x}/{y}.png`) from local device storage without making any
/// internet requests.
class OfflineFileTileProvider extends TileProvider {
  final Directory tilesRootDir;

  OfflineFileTileProvider(this.tilesRootDir);

  @override
  ImageProvider getImage(TileCoordinates coordinates, TileLayer options) {
    final file = File(
      '${tilesRootDir.path}/${coordinates.z}/${coordinates.x}/${coordinates.y}.png',
    );
    if (file.existsSync()) {
      return FileImage(file);
    }
    return MemoryImage(_transparentTilePng);
  }
}

class OfflineTileStats {
  final int tileCount;
  final int totalBytes;

  const OfflineTileStats({required this.tileCount, required this.totalBytes});

  String get formattedSize {
    if (totalBytes < 1024) return '$totalBytes B';
    if (totalBytes < 1024 * 1024) {
      return '${(totalBytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(totalBytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }
}

/// Manages local offline GIS tile packs on disk.
/// At runtime on the farm, no internet is required — tiles are served strictly
/// from [getTilesDirectory].
class OfflineTilePackManager {
  /// High-resolution satellite/aerial imagery (ideal for outlining organic farm
  /// plots, zones, and trees; does not violate OSM's bulk-download policy).
  static const String satelliteTileTemplate =
      'https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}';

  /// Clean Carto Voyager basemap (roads, labels, terrain).
  static const String cartoVoyagerTileTemplate =
      'https://a.basemaps.cartocdn.com/rastertiles/voyager/{z}/{x}/{y}.png';

  /// Topographic contour basemap (OpenTopoMap).
  static const String openTopoTileTemplate =
      'https://tile.opentopomap.org/{z}/{x}/{y}.png';

  /// Default basemap for farms: Satellite Imagery.
  static const String defaultTileTemplate = satelliteTileTemplate;

  static const Map<String, String> basemapPresets = {
    'Satellite Imagery (Best for Farms)': satelliteTileTemplate,
    'Carto Voyager (Roads & Labels)': cartoVoyagerTileTemplate,
    'OpenTopoMap (Topographic)': openTopoTileTemplate,
    'Local Farm LAN Tile Server':
        'http://192.168.1.50:8080/tiles/{z}/{x}/{y}.png',
  };

  static Future<Directory> getTilesDirectory() async {
    final docDir = await getApplicationDocumentsDirectory();
    final dir = Directory('${docDir.path}/myfarm_offline_tiles');
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }
    return dir;
  }

  static Future<OfflineTileStats> getStats() async {
    final dir = await getTilesDirectory();
    int count = 0;
    int bytes = 0;
    if (dir.existsSync()) {
      await for (final entity in dir.list(recursive: true, followLinks: false)) {
        if (entity is File && entity.path.endsWith('.png')) {
          count++;
          bytes += await entity.length();
        }
      }
    }
    return OfflineTileStats(tileCount: count, totalBytes: bytes);
  }

  static Future<void> clearCachedTiles() async {
    final dir = await getTilesDirectory();
    if (dir.existsSync()) {
      await dir.delete(recursive: true);
      await dir.create(recursive: true);
    }
  }

  /// Converts a geographic coordinate to slippy-map tile X/Y at zoom [z].
  static ({int x, int y}) latLngToTile(LatLng point, int z) {
    final n = math.pow(2.0, z).toDouble();
    final x = ((point.longitude + 180.0) / 360.0 * n).floor();
    final latRad = point.latitude * math.pi / 180.0;
    final y = ((1.0 -
                math.log(math.tan(latRad) + 1.0 / math.cos(latRad)) / math.pi) /
            2.0 *
            n)
        .floor();
    return (x: x, y: y);
  }

  /// Computes the exact number of tiles required for [southWest]..[northEast]
  /// across [minZoom]..[maxZoom] so the Admin can see the download footprint
  /// before fetching tiles.
  static int estimateTileCount({
    required LatLng southWest,
    required LatLng northEast,
    required int minZoom,
    required int maxZoom,
  }) {
    int total = 0;
    for (var z = minZoom; z <= maxZoom; z++) {
      final minTile =
          latLngToTile(LatLng(northEast.latitude, southWest.longitude), z);
      final maxTile =
          latLngToTile(LatLng(southWest.latitude, northEast.longitude), z);
      final xCount = (maxTile.x - minTile.x).abs() + 1;
      final yCount = (maxTile.y - minTile.y).abs() + 1;
      total += xCount * yCount;
    }
    return total;
  }

  /// Downloads map tiles for [southWest]..[northEast] across [minZoom]..[maxZoom]
  /// from an open-source tile server (OpenStreetMap or a local farm LAN tile
  /// server) into local storage for 100% offline use in the field.
  static Future<int> downloadRegion({
    required LatLng southWest,
    required LatLng northEast,
    required int minZoom,
    required int maxZoom,
    String tileUrlTemplate = defaultTileTemplate,
    void Function(int downloaded, int total)? onProgress,
  }) async {
    final root = await getTilesDirectory();
    final tasks = <({int z, int x, int y})>[];

    for (var z = minZoom; z <= maxZoom; z++) {
      final minTile = latLngToTile(LatLng(northEast.latitude, southWest.longitude), z);
      final maxTile = latLngToTile(LatLng(southWest.latitude, northEast.longitude), z);
      final xStart = math.min(minTile.x, maxTile.x);
      final xEnd = math.max(minTile.x, maxTile.x);
      final yStart = math.min(minTile.y, maxTile.y);
      final yEnd = math.max(minTile.y, maxTile.y);

      for (var x = xStart; x <= xEnd; x++) {
        for (var y = yStart; y <= yEnd; y++) {
          tasks.add((z: z, x: x, y: y));
        }
      }
    }

    int downloaded = 0;
    int savedCount = 0;
    int failedCount = 0;
    farmLog.i(
      'Downloading ${tasks.length} offline GIS tiles (Z$minZoom-Z$maxZoom) from $tileUrlTemplate → ${root.path}',
    );
    final client = http.Client();
    try {
      for (final t in tasks) {
        final targetFile = File('${root.path}/${t.z}/${t.x}/${t.y}.png');
        if (!targetFile.existsSync()) {
          final url = tileUrlTemplate
              .replaceAll('{z}', '${t.z}')
              .replaceAll('{x}', '${t.x}')
              .replaceAll('{y}', '${t.y}');
          try {
            final res = await client.get(
              Uri.parse(url),
              headers: const {
                'User-Agent':
                    'com.myfarm.workstation/0.1 (Flutter Linux; Organic Farm GIS)',
                'Accept': 'image/png,image/jpeg,image/*,*/*;q=0.8',
              },
            ).timeout(const Duration(seconds: 12));
            if (res.statusCode == 200 && res.bodyBytes.isNotEmpty) {
              targetFile.parent.createSync(recursive: true);
              await targetFile.writeAsBytes(res.bodyBytes);
              savedCount++;
            } else {
              failedCount++;
              farmLog.w('Tile HTTP ${res.statusCode}: $url');
            }
            // Polite pacing between requests
            await Future<void>.delayed(const Duration(milliseconds: 100));
          } catch (e) {
            failedCount++;
            farmLog.w('Tile download failed ($url): $e');
          }
        }
        downloaded++;
        onProgress?.call(downloaded, tasks.length);
      }
    } finally {
      client.close();
    }
    farmLog.i(
      'Offline tile pack finished: total=${tasks.length}, newlySaved=$savedCount, failed=$failedCount',
    );
    return downloaded;
  }
}
