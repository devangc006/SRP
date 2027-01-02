import 'package:material_ui/material_ui.dart';

import '../models/tactical_models.dart';
import '../services/auth_service.dart';
import '../services/gps_service.dart';
import '../services/har_service.dart';
import '../theme/tactical_theme.dart';
import '../widgets/movement_health_card.dart';
import '../widgets/officer_action_panel.dart';
import '../widgets/status_badge.dart';
import '../widgets/tactical_map_view.dart';

class OfficerScreen extends StatelessWidget {
  const OfficerScreen({
    super.key,
    required this.officer,
    required this.operation,
    required this.unit,
    required this.peers,
    required this.wsConnected,
    required this.gpsStatus,
    this.gpsDetail,
    this.lastFix,
    this.harSnapshot,
    required this.onToggleWs,
    required this.onAcknowledge,
    required this.onAcceptReroute,
    required this.onConfirmArrival,
    required this.onRetryGps,
    required this.onRefresh,
    required this.onLogout,
  });

  final AuthUser officer;
  final OperationState? operation;
  final UnitSnapshot? unit;
  final List<PeerSnapshot> peers;
  final bool wsConnected;
  final GpsStatus gpsStatus;
  final String? gpsDetail;
  final GpsFix? lastFix;
  final HarSnapshot? harSnapshot;
  final VoidCallback onToggleWs;
  final VoidCallback onAcknowledge;
  final VoidCallback onAcceptReroute;
  final VoidCallback onConfirmArrival;
  final VoidCallback onRetryGps;
  final VoidCallback onRefresh;
  final VoidCallback onLogout;

  Widget _buildStandby() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 380),
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.radar, size: 42, color: TacticalColors.cyan),
                  const SizedBox(height: 12),
                  Text(
                    '${officer.badgeNo} • ${officer.rank}',
                    style: const TextStyle(
                      color: TacticalColors.textPrimary,
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      fontFamily: 'monospace',
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '${officer.zoneId} • ${officer.stationId}',
                    style: const TextStyle(color: TacticalColors.textMuted, fontSize: 12),
                  ),
                  const SizedBox(height: 14),
                  const Text(
                    'On Duty — Standby',
                    style: TextStyle(
                      color: TacticalColors.emerald,
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'No active convergence operation is assigned to your unit yet. '
                    'Your live GPS is reporting automatically when permitted.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: TacticalColors.textSecondary, fontSize: 12),
                  ),
                  const SizedBox(height: 12),
                  if (lastFix != null)
                    Text(
                      'GPS: ${lastFix!.lat.toStringAsFixed(5)}, ${lastFix!.lon.toStringAsFixed(5)} '
                      '(±${lastFix!.accuracyM.round()}m)',
                      style: const TextStyle(
                        color: TacticalColors.textMuted,
                        fontSize: 11,
                        fontFamily: 'monospace',
                      ),
                    )
                  else
                    Text(
                      gpsDetail ?? 'Acquiring GPS lock...',
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: TacticalColors.amber, fontSize: 11),
                    ),
                  if (harSnapshot != null) ...[
                    const SizedBox(height: 14),
                    MovementHealthCard(snapshot: harSnapshot!),
                  ],
                  const SizedBox(height: 18),
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: TacticalColors.cyan,
                            foregroundColor: const Color(0xFF062129),
                          ),
                          onPressed: onRefresh,
                          icon: const Icon(Icons.refresh, size: 17),
                          label: const Text('Refresh'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: onLogout,
                          icon: const Icon(Icons.logout, size: 17),
                          label: const Text('Sign Out'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPanel(UnitSnapshot activeUnit) {
    return OfficerActionPanel(
      officer: officer,
      unit: activeUnit,
      peers: peers,
      wsConnected: wsConnected,
      gpsStatus: gpsStatus,
      gpsDetail: gpsDetail,
      lastFix: lastFix,
      harSnapshot: harSnapshot,
      onToggleWs: onToggleWs,
      onAcknowledge: onAcknowledge,
      onAcceptReroute: onAcceptReroute,
      onConfirmArrival: onConfirmArrival,
      onRetryGps: onRetryGps,
      onLogout: onLogout,
    );
  }

  Widget _buildMap({
    required OperationState activeOp,
    required UnitSnapshot activeUnit,
    required bool isCompact,
    Widget? topOverlay,
  }) {
    return TacticalMapView(
      operation: activeOp,
      unit: activeUnit,
      peers: peers,
      isCompact: isCompact,
      topOverlay: topOverlay,
    );
  }

  @override
  Widget build(BuildContext context) {
    final activeOp = operation;
    final activeUnit = unit;
    if (activeOp == null || activeUnit == null) {
      return _buildStandby();
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final isWide = constraints.maxWidth >= TacticalBreakpoints.officerSplitMin;

        if (isWide) {
          return Row(
            children: [
              SizedBox(
                width: 372,
                child: Container(
                  decoration: const BoxDecoration(
                    color: TacticalColors.surface,
                    border: Border(right: BorderSide(color: TacticalColors.border)),
                  ),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(12),
                    child: _buildPanel(activeUnit),
                  ),
                ),
              ),
              Expanded(
                child: _buildMap(
                  activeOp: activeOp,
                  activeUnit: activeUnit,
                  isCompact: false,
                ),
              ),
            ],
          );
        }

        // Mobile officer layout: Full-screen Map + Top HUD + Draggable Action Sheet
        return Stack(
          children: [
            Positioned.fill(
              child: _buildMap(
                activeOp: activeOp,
                activeUnit: activeUnit,
                isCompact: true,
                topOverlay: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    color: TacticalColors.surface.withValues(alpha: 0.93),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: TacticalColors.border),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              '${officer.badgeNo} • ${officer.rank}',
                              style: const TextStyle(
                                color: TacticalColors.textPrimary,
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                                fontFamily: 'monospace',
                              ),
                            ),
                            const SizedBox(height: 3),
                            Row(
                              children: [
                                StatusBadge(
                                  state: activeUnit.state,
                                  isStraggler: activeUnit.isStraggler,
                                  isOffline: activeUnit.isOffline,
                                  compact: true,
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  activeUnit.withinArrivalGeofence
                                      ? 'IN 50m GEOFENCE'
                                      : '${formatDistance(activeUnit.distanceToDestM)} away',
                                  style: TextStyle(
                                    color: activeUnit.withinArrivalGeofence
                                        ? TacticalColors.emerald
                                        : TacticalColors.textSecondary,
                                    fontSize: 10.5,
                                    fontFamily: 'monospace',
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            formatEta(activeUnit.etaS),
                            style: const TextStyle(
                              color: TacticalColors.cyan,
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                              fontFamily: 'monospace',
                            ),
                          ),
                          Text(
                            activeUnit.insideIsochrone ? 'INSIDE ISO' : 'OUTSIDE ISO',
                            style: TextStyle(
                              color: activeUnit.insideIsochrone
                                  ? TacticalColors.cyan
                                  : TacticalColors.red,
                              fontSize: 9,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 0.4,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
            DraggableScrollableSheet(
              initialChildSize: 0.36,
              minChildSize: 0.16,
              maxChildSize: 0.88,
              snap: true,
              snapSizes: const [0.16, 0.36, 0.88],
              builder: (context, scrollController) {
                return Container(
                  decoration: const BoxDecoration(
                    color: TacticalColors.surface,
                    borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
                    border: Border(top: BorderSide(color: TacticalColors.border)),
                    boxShadow: [
                      BoxShadow(
                        color: Color(0x88000000),
                        blurRadius: 18,
                        offset: Offset(0, -4),
                      ),
                    ],
                  ),
                  child: Column(
                    children: [
                      const SizedBox(height: 8),
                      Container(
                        width: 40,
                        height: 4,
                        decoration: BoxDecoration(
                          color: TacticalColors.border,
                          borderRadius: BorderRadius.circular(4),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Expanded(
                        child: SingleChildScrollView(
                          controller: scrollController,
                          padding: const EdgeInsets.all(12),
                          child: _buildPanel(activeUnit),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ],
        );
      },
    );
  }
}
