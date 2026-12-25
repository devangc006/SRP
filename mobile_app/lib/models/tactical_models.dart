/// Lightweight coordinate pair mapped to `package:latlong2/latlong.dart` in `TacticalMapView`.
class GeoPoint {
  const GeoPoint(this.lat, this.lon);

  final double lat;
  final double lon;
}

enum RoutingProfile { car, foot }

/// Convert a GeoJSON LineString, Polygon, or MultiPolygon into `List<GeoPoint>`.
/// GeoJSON coordinates are `[lon, lat]`; `GeoPoint` is `(lat, lon)`.
List<GeoPoint> geoPointsFromGeoJson(dynamic geojson) {
  if (geojson is! Map) return const [];
  final type = geojson['type']?.toString();
  final coords = geojson['coordinates'];
  if (coords is! List || coords.isEmpty) return const [];

  List<dynamic>? ring;
  if (type == 'LineString') {
    ring = coords;
  } else if (type == 'Polygon') {
    ring = coords.first is List ? coords.first as List<dynamic> : null;
  } else if (type == 'MultiPolygon') {
    final firstPoly = coords.first;
    if (firstPoly is List && firstPoly.isNotEmpty && firstPoly.first is List) {
      ring = firstPoly.first as List<dynamic>;
    }
  }
  if (ring == null) return const [];

  final points = <GeoPoint>[];
  for (final pair in ring) {
    if (pair is List && pair.length >= 2 && pair[0] is num && pair[1] is num) {
      points.add(GeoPoint((pair[1] as num).toDouble(), (pair[0] as num).toDouble()));
    }
  }
  return points;
}

RoutingProfile routingProfileFromApi(String? value) {
  return (value ?? '').toLowerCase() == 'foot' ? RoutingProfile.foot : RoutingProfile.car;
}

class RerouteSuggestion {
  const RerouteSuggestion({
    required this.available,
    required this.currentEtaS,
    required this.suggestedEtaS,
    required this.timeSavedS,
    required this.suggestedRoute,
  });

  final bool available;
  final double currentEtaS;
  final double suggestedEtaS;
  final double timeSavedS;
  final List<GeoPoint> suggestedRoute;

  static RerouteSuggestion? fromJson(dynamic json) {
    if (json is! Map<String, dynamic>) return null;
    final available = json['available'] == true;
    final route = geoPointsFromGeoJson(json['suggested_route_geojson']);
    if (!available || route.isEmpty) return null;
    return RerouteSuggestion(
      available: available,
      currentEtaS: ((json['current_eta_s'] as num?) ?? 0.0).toDouble(),
      suggestedEtaS: ((json['suggested_eta_s'] as num?) ?? 0.0).toDouble(),
      timeSavedS: ((json['time_saved_s'] as num?) ?? 0.0).toDouble(),
      suggestedRoute: route,
    );
  }
}

class UnitSnapshot {
  const UnitSnapshot({
    required this.unitId,
    required this.callsign,
    required this.rank,
    required this.stationId,
    required this.zoneId,
    required this.profileType,
    required this.position,
    required this.speedKmh,
    required this.state,
    required this.etaS,
    required this.insideIsochrone,
    required this.isStraggler,
    required this.isOffline,
    required this.distanceToDestM,
    required this.route,
    this.rerouteSuggestion,
  });

  final String unitId;
  final String callsign;
  final String rank;
  final String stationId;
  final String zoneId;
  final RoutingProfile profileType;
  final GeoPoint position;
  final double speedKmh;
  final String state;
  final double? etaS;
  final bool insideIsochrone;
  final bool isStraggler;
  final bool isOffline;
  final double distanceToDestM;
  final List<GeoPoint> route;
  final RerouteSuggestion? rerouteSuggestion;

  bool get withinArrivalGeofence => distanceToDestM <= 50.0;

  factory UnitSnapshot.fromJson(
    Map<String, dynamic> json, {
    GeoPoint fallbackPosition = const GeoPoint(9.9742, 76.2815),
  }) {
    final lat = (json['lat'] as num?)?.toDouble();
    final lon = (json['lon'] as num?)?.toDouble();
    final pos = (lat != null && lon != null) ? GeoPoint(lat, lon) : fallbackPosition;
    return UnitSnapshot(
      unitId: (json['unit_id'] ?? '').toString(),
      callsign: (json['callsign'] ?? json['unit_id'] ?? '').toString(),
      rank: (json['rank'] ?? '').toString(),
      stationId: (json['station_id'] ?? '').toString(),
      zoneId: (json['zone_id'] ?? '').toString(),
      profileType: routingProfileFromApi(json['profile_type']?.toString()),
      position: pos,
      speedKmh: ((json['speed_kmh'] as num?) ?? 0.0).toDouble(),
      state: (json['state'] ?? 'ASSIGNED').toString(),
      etaS: (json['eta_s'] as num?)?.toDouble(),
      insideIsochrone: json['inside_isochrone'] == true,
      isStraggler: json['is_straggler'] == true,
      isOffline: json['is_offline'] == true,
      distanceToDestM: ((json['distance_to_dest_m'] as num?) ?? double.infinity).toDouble(),
      route: geoPointsFromGeoJson(json['route_geojson']),
      rerouteSuggestion: RerouteSuggestion.fromJson(json['reroute_suggestion']),
    );
  }
}

/// Strictly server-filtered peer view (~75m quantized coordinates) for field officers.
class PeerSnapshot {
  const PeerSnapshot({
    required this.unitId,
    required this.callsign,
    required this.rank,
    required this.zoneId,
    required this.status,
    required this.approxPosition,
    required this.isStraggler,
    required this.isOffline,
  });

  final String unitId;
  final String callsign;
  final String rank;
  final String zoneId;
  final String status;
  final GeoPoint approxPosition;
  final bool isStraggler;
  final bool isOffline;

  static PeerSnapshot? fromJson(Map<String, dynamic> json) {
    final lat = (json['approx_lat'] as num?)?.toDouble();
    final lon = (json['approx_lon'] as num?)?.toDouble();
    if (lat == null || lon == null) return null;
    return PeerSnapshot(
      unitId: (json['unit_id'] ?? '').toString(),
      callsign: (json['callsign'] ?? json['unit_id'] ?? '').toString(),
      rank: (json['rank'] ?? '').toString(),
      zoneId: (json['zone_id'] ?? '').toString(),
      status: (json['status'] ?? 'ASSIGNED').toString(),
      approxPosition: GeoPoint(lat, lon),
      isStraggler: json['is_straggler'] == true,
      isOffline: json['is_offline'] == true,
    );
  }
}

/// Minimal active operation snapshot for the officer tactical map.
class OperationState {
  const OperationState({
    required this.id,
    required this.title,
    required this.dest,
    required this.remainingS,
    required this.routingProfile,
    required this.isochronePolygon,
    this.geofenceRadiusM = 50.0,
  });

  final String id;
  final String title;
  final GeoPoint dest;
  final double remainingS;
  final RoutingProfile routingProfile;
  final List<GeoPoint> isochronePolygon;
  final double geofenceRadiusM;
}
