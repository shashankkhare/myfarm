import 'dart:math' as math;

import 'package:latlong2/latlong.dart';
import 'package:turf/turf.dart' as turf;

/// Standard GIS geometry service backed by `package:turf` (Dart port of Turf.js,
/// RFC 7946 GeoJSON: `Point`, `LineString`, `Polygon`).
class GisGeometry {
  static const double sqMetersPerAcre = 4046.8564224;

  static turf.Position _toPos(LatLng p) => turf.Position(p.longitude, p.latitude);

  static turf.Polygon _toTurfPolygon(List<LatLng> points) {
    final ring = [
      ...points.map(_toPos),
      _toPos(points.first),
    ];
    return turf.Polygon(coordinates: [ring]);
  }

  static turf.LineString _toTurfLine(List<LatLng> points) {
    return turf.LineString(coordinates: points.map(_toPos).toList());
  }

  /// Geodesic polygon area in square meters via `turf.area`.
  static double polygonAreaSqMeters(List<LatLng> points) {
    if (points.length < 3) return 0;
    return (turf.area(_toTurfPolygon(points)) ?? 0).toDouble();
  }

  static double sqMetersToAcres(double sqMeters) => sqMeters / sqMetersPerAcre;

  static double acresToSqMeters(double acres) => acres * sqMetersPerAcre;

  static double hectaresToAcres(double hectares) => hectares * 2.4710538147;

  /// Computes a geographic bounding box around [center] large enough to cover
  /// a farm of [acres] plus surrounding context ([marginFactor], default 1.6x).
  static ({LatLng southWest, LatLng northEast, double halfSpanMeters})
      boundingBoxForAcres({
    required LatLng center,
    required double acres,
    double marginFactor = 1.6,
    double minHalfSpanMeters = 250.0,
  }) {
    final safeAcres = acres <= 0 ? 5.0 : acres;
    final sideMeters = math.sqrt(acresToSqMeters(safeAcres));
    final halfSpanMeters =
        math.max(minHalfSpanMeters, (sideMeters / 2.0) * marginFactor);

    final latRad = center.latitude * math.pi / 180.0;
    const metersPerDegLat = 111320.0;
    final metersPerDegLng = math.max(1.0, 111320.0 * math.cos(latRad).abs());

    final dLat = halfSpanMeters / metersPerDegLat;
    final dLng = halfSpanMeters / metersPerDegLng;

    return (
      southWest: LatLng(center.latitude - dLat, center.longitude - dLng),
      northEast: LatLng(center.latitude + dLat, center.longitude + dLng),
      halfSpanMeters: halfSpanMeters,
    );
  }

  /// Computes a padded bounding box around a polygon using `turf.bbox`.
  static ({LatLng southWest, LatLng northEast}) boundingBoxForPolygon(
    List<LatLng> points, {
    double padFraction = 0.25,
  }) {
    final box = turf.bbox(_toTurfPolygon(points));
    final minLng = box.lng1.toDouble();
    final minLat = box.lat1.toDouble();
    final maxLng = box.lng2.toDouble();
    final maxLat = box.lat2.toDouble();

    final dLat = math.max(0.001, (maxLat - minLat) * padFraction);
    final dLng = math.max(0.001, (maxLng - minLng) * padFraction);

    return (
      southWest: LatLng(minLat - dLat, minLng - dLng),
      northEast: LatLng(maxLat + dLat, maxLng + dLng),
    );
  }

  /// Centroid of a polygon or point list via `turf.centroid`.
  static LatLng centroid(List<LatLng> points) {
    if (points.isEmpty) return const LatLng(0, 0);
    if (points.length == 1) return points.first;
    final geom = points.length >= 3
        ? _toTurfPolygon(points)
        : _toTurfLine(points);
    final c = turf.centroid(geom).geometry!.coordinates;
    return LatLng(c.lat.toDouble(), c.lng.toDouble());
  }

  /// Standard Turf.js point-in-polygon check (`turf.booleanPointInPolygon`).
  static bool containsPoint(List<LatLng> polygon, LatLng point) {
    if (polygon.length < 3) return false;
    return turf.booleanPointInPolygon(_toPos(point), _toTurfPolygon(polygon));
  }

  /// Standard Turf.js self-intersection check using `turf.lineIntersect` across
  /// all non-adjacent polygon edges: returns true iff no two edges cross.
  static bool isSimplePolygon(List<LatLng> polygon) {
    final n = polygon.length;
    if (n < 4) return true;
    for (var i = 0; i < n; i++) {
      final edge1 = turf.Feature<turf.LineString>(
        geometry: _toTurfLine([polygon[i], polygon[(i + 1) % n]]),
      );
      for (var j = i + 2; j < n; j++) {
        if (i == 0 && j == n - 1) continue;
        final edge2 = turf.Feature<turf.LineString>(
          geometry: _toTurfLine([polygon[j], polygon[(j + 1) % n]]),
        );
        if (turf.lineIntersect(edge1, edge2).features.isNotEmpty) {
          return false;
        }
      }
    }
    return true;
  }

  /// Geodesic distance in meters between two points via `turf.distance`.
  static double distanceMeters(LatLng a, LatLng b) {
    return turf
        .distance(
          turf.Point(coordinates: _toPos(a)),
          turf.Point(coordinates: _toPos(b)),
          turf.Unit.meters,
        )
        .toDouble();
  }

  /// Inserts [newPoint] into [polygon] at the optimal edge position so that no
  /// two polygon edges intersect (preserving simple polygon structure).
  static List<LatLng> insertPointNonIntersecting(
    List<LatLng> polygon,
    LatLng newPoint,
  ) {
    final n = polygon.length;
    if (n < 3) {
      return [...polygon, newPoint];
    }

    int? bestIdx;
    double bestCost = double.infinity;

    for (var i = 0; i < n; i++) {
      final a = polygon[i];
      final b = polygon[(i + 1) % n];
      final candidate = List<LatLng>.from(polygon)..insert(i + 1, newPoint);
      if (!isSimplePolygon(candidate)) continue;

      final cost =
          distanceMeters(a, newPoint) + distanceMeters(newPoint, b) - distanceMeters(a, b);
      if (cost < bestCost) {
        bestCost = cost;
        bestIdx = i + 1;
      }
    }

    if (bestIdx != null) {
      return List<LatLng>.from(polygon)..insert(bestIdx, newPoint);
    }

    // Fallback: angular order around centroid guarantees a non-intersecting ring
    final all = [...polygon, newPoint];
    final c = centroid(all);
    all.sort((p1, p2) {
      final a1 = math.atan2(
        p1.latitude - c.latitude,
        p1.longitude - c.longitude,
      );
      final a2 = math.atan2(
        p2.latitude - c.latitude,
        p2.longitude - c.longitude,
      );
      return a1.compareTo(a2);
    });
    return all;
  }

  /// Total geodesic length of a `LineString` (polyline) in meters via `turf.length`.
  static double polylineLengthMeters(List<LatLng> points) {
    if (points.length < 2) return 0;
    return turf
        .length(turf.Feature(geometry: _toTurfLine(points)), turf.Unit.meters)
        .toDouble();
  }

  /// Minimum geodesic distance in meters from [point] to [polyline] via
  /// `turf.nearestPointOnLine` + `turf.distance`.
  static double distanceToPolylineMeters(LatLng point, List<LatLng> polyline) {
    if (polyline.isEmpty) return double.infinity;
    if (polyline.length == 1) return distanceMeters(point, polyline.first);
    final snapped = turf.nearestPointOnLine(
      _toTurfLine(polyline),
      turf.Point(coordinates: _toPos(point)),
    );
    final coords = snapped.geometry?.coordinates;
    if (coords == null) return double.infinity;
    return distanceMeters(
      point,
      LatLng(coords.lat.toDouble(), coords.lng.toDouble()),
    );
  }
}
