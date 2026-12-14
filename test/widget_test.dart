import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:myfarm/services/gis_geometry.dart';
import 'package:myfarm/services/natural_language_bot_compiler.dart';
import 'package:myfarm/services/offline_tile_manager.dart';
import 'package:myfarm_shared/myfarm_shared.dart';

void main() {
  test('OfflineTilePackManager converts LatLng to slippy-map tile coordinates',
      () {
    final tile = OfflineTilePackManager.latLngToTile(
      const LatLng(12.9716, 77.5946),
      16,
    );
    expect(tile.x, greaterThan(0));
    expect(tile.y, greaterThan(0));
  });

  test('GisGeometry computes polygon area and point-in-polygon containment',
      () {
    const plot = [
      LatLng(12.9725, 77.5935),
      LatLng(12.9725, 77.5945),
      LatLng(12.9715, 77.5945),
      LatLng(12.9715, 77.5935),
    ];

    final area = GisGeometry.polygonAreaSqMeters(plot);
    expect(area, greaterThan(10000));
    expect(GisGeometry.sqMetersToAcres(area), greaterThan(2.0));

    expect(
      GisGeometry.containsPoint(plot, const LatLng(12.9720, 77.5940)),
      isTrue,
    );
    expect(
      GisGeometry.containsPoint(plot, const LatLng(12.9700, 77.5900)),
      isFalse,
    );
  });

  test('Farm size in acres scales bounding box and estimated tile count', () {
    const center = LatLng(12.9716, 77.5946);
    final smallBox = GisGeometry.boundingBoxForAcres(center: center, acres: 2);
    final largeBox =
        GisGeometry.boundingBoxForAcres(center: center, acres: 100);

    expect(largeBox.halfSpanMeters, greaterThan(smallBox.halfSpanMeters));

    final smallTiles = OfflineTilePackManager.estimateTileCount(
      southWest: smallBox.southWest,
      northEast: smallBox.northEast,
      minZoom: 15,
      maxZoom: 18,
    );
    final largeTiles = OfflineTilePackManager.estimateTileCount(
      southWest: largeBox.southWest,
      northEast: largeBox.northEast,
      minZoom: 15,
      maxZoom: 18,
    );
    expect(largeTiles, greaterThan(smallTiles));
  });

  test('GisGeometry inserts polygon points without creating intersecting edges',
      () {
    // 3 points of a square; adding the 4th corner out of order would cross edges if appended
    const p1 = LatLng(12.9720, 77.5930);
    const p2 = LatLng(12.9710, 77.5940);
    const p3 = LatLng(12.9720, 77.5940);
    const p4 = LatLng(12.9710, 77.5930);

    var poly = <LatLng>[p1, p2, p3];
    poly = GisGeometry.insertPointNonIntersecting(poly, p4);

    expect(poly.length, 4);
    expect(GisGeometry.isSimplePolygon(poly), isTrue);

    // Adding a 5th point on the north edge keeps polygon non-intersecting
    poly = GisGeometry.insertPointNonIntersecting(
      poly,
      const LatLng(12.9724, 77.5935),
    );
    expect(poly.length, 5);
    expect(GisGeometry.isSimplePolygon(poly), isTrue);
  });

  test('NaturalLanguageBotCompiler parses English humidity bot for Bed 1', () {
    final audit = AuditMetadata.create(
      actorId: 'actor_admin',
      actorType: ActorType.human,
      deviceId: 'test',
    );
    final bed1 = LocationNode(
      id: 'loc_bed_1',
      farmId: 'farm_1',
      kind: LocationKind.bed,
      name: 'Tomato Bed 1',
      audit: audit,
    );

    final draft = NaturalLanguageBotCompiler.parseOffline(
      prompt:
          'Create a bot to check humidity level on Bed 1 every 30 minutes and alert me if below 40%',
      locations: [bed1],
      assets: const [],
    );

    expect(draft.locationNodeId, 'loc_bed_1');
    expect(draft.metric, 'humidity');
    expect(draft.operator, BotRuleOperator.lessThan);
    expect(draft.threshold, 40.0);
    expect(draft.intervalMinutes, 30);
    expect(draft.triggerKind, BotTriggerKind.schedule);
  });
}
