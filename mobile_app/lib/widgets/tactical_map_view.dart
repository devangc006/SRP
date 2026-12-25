import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:material_ui/material_ui.dart';

import '../models/tactical_models.dart';
import '../theme/tactical_theme.dart';

/// Officer-only dark tactical map powered by `flutter_map` + `latlong2` raster tiles.
/// Renders the dynamic Valhalla isochrone, real 50m geodesic arrival geofence,
/// active route / reroute suggestion, quantized peer markers (~75m), and unit pin.
class TacticalMapView extends StatefulWidget {
  const TacticalMapView({
    super.key,
    required this.operation,
    required this.unit,
    this.peers = const [],
    this.isCompact = false,
    this.topOverlay,
  });

  final OperationState operation;
  final UnitSnapshot unit;
  final List<PeerSnapshot> peers;
  final bool isCompact;
  final Widget? topOverlay;

  @override
  State<TacticalMapView> createState() => _TacticalMapViewState();
}

class _TacticalMapViewState extends State<TacticalMapView> {
  final MapController _mapController = MapController();

  late List<LatLng> _isochronePts;
  late List<Polyline> _routeLines;

  LatLng _toLatLng(GeoPoint p) => LatLng(p.lat, p.lon);

  @override
  void initState() {
    super.initState();
    _rebuildGeometry();
  }

  @override
  void didUpdateWidget(covariant TacticalMapView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.operation.isochronePolygon != widget.operation.isochronePolygon ||
        oldWidget.unit.route != widget.unit.route ||
        oldWidget.unit.rerouteSuggestion != widget.unit.rerouteSuggestion ||
        oldWidget.unit.profileType != widget.unit.profileType) {
      _rebuildGeometry();
    }
  }

  void _rebuildGeometry() {
    _isochronePts = widget.operation.isochronePolygon.map(_toLatLng).toList();

    final lines = <Polyline>[];
    if (widget.unit.route.length >= 2) {
      lines.add(
        Polyline(
          points: widget.unit.route.map(_toLatLng).toList(),
          color: TacticalColors.sky.withValues(alpha: 0.95),
          strokeWidth: 4.0,
          pattern: widget.unit.profileType == RoutingProfile.foot
              ? const StrokePattern.dotted()
              : const StrokePattern.solid(),
        ),
      );
    }

    final reroute = widget.unit.rerouteSuggestion;
    if (reroute != null && reroute.available && reroute.suggestedRoute.length >= 2) {
      lines.add(
        Polyline(
          points: reroute.suggestedRoute.map(_toLatLng).toList(),
          color: TacticalColors.emerald.withValues(alpha: 0.92),
          strokeWidth: 3.2,
          pattern: StrokePattern.dashed(segments: const [8, 6]),
        ),
      );
    }
    _routeLines = lines;
  }

  void _zoomBy(double delta) {
    try {
      final cam = _mapController.camera;
      _mapController.move(cam.center, (cam.zoom + delta).clamp(10.0, 19.0));
    } catch (_) {
      // Ignore taps before map completes first layout.
    }
  }

  void _recenter() {
    try {
      _mapController.move(_toLatLng(widget.unit.position), 14.0);
    } catch (_) {
      // Ignore taps before map completes first layout.
    }
  }

  @override
  Widget build(BuildContext context) {
    final destLatLng = _toLatLng(widget.operation.dest);
    final unit = widget.unit;
    final unitVisual = statusVisualFor(
      state: unit.state,
      isStraggler: unit.isStraggler,
      isOffline: unit.isOffline,
    );

    final markers = <Marker>[
      Marker(
        point: destLatLng,
        width: 28,
        height: 28,
        child: Container(
          decoration: BoxDecoration(
            color: TacticalColors.emerald,
            shape: BoxShape.circle,
            border: Border.all(color: const Color(0xFFECFDF5), width: 2.5),
            boxShadow: [
              BoxShadow(
                color: TacticalColors.emerald.withValues(alpha: 0.45),
                blurRadius: 10,
                spreadRadius: 2,
              ),
            ],
          ),
          child: const Icon(Icons.flag, size: 14, color: Color(0xFF052218)),
        ),
      ),
      for (final peer in widget.peers)
        Marker(
          point: _toLatLng(peer.approxPosition),
          width: 20,
          height: 20,
          child: Tooltip(
            message: '${peer.callsign} (${peer.rank}) • ~75m',
            child: Container(
              decoration: BoxDecoration(
                color: statusVisualFor(
                  state: peer.status,
                  isStraggler: peer.isStraggler,
                  isOffline: peer.isOffline,
                ).color.withValues(alpha: 0.55),
                shape: BoxShape.circle,
                border: Border.all(color: const Color(0xFFCBD5E1), width: 1.5),
              ),
            ),
          ),
        ),
      Marker(
        point: _toLatLng(unit.position),
        width: 84,
        height: 44,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 18,
              height: 18,
              decoration: BoxDecoration(
                color: unitVisual.color,
                shape: BoxShape.circle,
                border: Border.all(color: TacticalColors.bg, width: 2.2),
                boxShadow: [
                  BoxShadow(
                    color: TacticalColors.sky.withValues(alpha: 0.6),
                    blurRadius: 10,
                    spreadRadius: 2,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 2),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
              decoration: BoxDecoration(
                color: TacticalColors.bg.withValues(alpha: 0.85),
                borderRadius: BorderRadius.circular(3),
                border: Border.all(color: TacticalColors.border),
              ),
              child: Text(
                unit.callsign.replaceFirst('KCH-', ''),
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: TacticalColors.sky,
                  fontSize: 8.5,
                  fontWeight: FontWeight.w700,
                  fontFamily: 'monospace',
                ),
              ),
            ),
          ],
        ),
      ),
    ];

    return ClipRect(
      child: Container(
        color: TacticalColors.bg,
        child: Stack(
          children: [
            Positioned.fill(
              child: FlutterMap(
                mapController: _mapController,
                options: MapOptions(
                  initialCenter: destLatLng,
                  initialZoom: 13.0,
                  minZoom: 10.0,
                  maxZoom: 19.0,
                ),
                children: [
                  TileLayer(
                    urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                    userAgentPackageName: 'com.example.mobile_app',
                    maxZoom: 19,
                  ),
                  if (_isochronePts.length >= 3)
                    PolygonLayer(
                      polygons: [
                        Polygon(
                          points: _isochronePts,
                          color: TacticalColors.cyan.withValues(alpha: 0.16),
                          borderColor: TacticalColors.cyan,
                          borderStrokeWidth: 2.2,
                        ),
                      ],
                    ),
                  CircleLayer(
                    circles: [
                      CircleMarker(
                        point: destLatLng,
                        radius: widget.operation.geofenceRadiusM,
                        useRadiusInMeter: true,
                        color: TacticalColors.emerald.withValues(alpha: 0.16),
                        borderColor: TacticalColors.emerald.withValues(alpha: 0.9),
                        borderStrokeWidth: 1.8,
                      ),
                    ],
                  ),
                  if (_routeLines.isNotEmpty) PolylineLayer(polylines: _routeLines),
                  MarkerLayer(markers: markers),
                  const SimpleAttributionWidget(
                    source: Text(
                      '© OpenStreetMap © CARTO',
                      style: TextStyle(fontSize: 9.5),
                    ),
                  ),
                ],
              ),
            ),

            if (widget.topOverlay != null)
              Positioned(
                top: 10,
                left: 10,
                right: 10,
                child: widget.topOverlay!,
              ),

            if (!widget.isCompact)
              Positioned(
                bottom: 28,
                left: 12,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: TacticalColors.surface.withValues(alpha: 0.9),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: TacticalColors.border),
                  ),
                  child: const Wrap(
                    spacing: 10,
                    runSpacing: 4,
                    children: [
                      _LegendDot(color: TacticalColors.cyan, label: 'Isochrone'),
                      _LegendDot(color: TacticalColors.emerald, label: '50m Geofence'),
                      _LegendDot(color: TacticalColors.sky, label: 'Route'),
                      _LegendDot(color: TacticalColors.slate, label: 'Peers ~75m'),
                    ],
                  ),
                ),
              ),

            Positioned(
              right: 12,
              bottom: widget.isCompact ? null : 28,
              top: widget.isCompact ? (widget.topOverlay != null ? 92 : 12) : null,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _ZoomButton(icon: Icons.add, tooltip: 'Zoom in', onTap: () => _zoomBy(1.0)),
                  const SizedBox(height: 6),
                  _ZoomButton(icon: Icons.remove, tooltip: 'Zoom out', onTap: () => _zoomBy(-1.0)),
                  const SizedBox(height: 6),
                  _ZoomButton(icon: Icons.my_location, tooltip: 'Center on unit', onTap: _recenter),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _LegendDot extends StatelessWidget {
  const _LegendDot({required this.color, required this.label});

  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 9,
          height: 9,
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.3),
            border: Border.all(color: color, width: 1.6),
            shape: BoxShape.circle,
          ),
        ),
        const SizedBox(width: 4),
        Text(
          label,
          style: const TextStyle(color: TacticalColors.textSecondary, fontSize: 10),
        ),
      ],
    );
  }
}

class _ZoomButton extends StatelessWidget {
  const _ZoomButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: TacticalColors.surface.withValues(alpha: 0.92),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
          side: const BorderSide(color: TacticalColors.border),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: onTap,
          child: SizedBox(
            width: 34,
            height: 34,
            child: Icon(icon, size: 17, color: TacticalColors.textPrimary),
          ),
        ),
      ),
    );
  }
}
