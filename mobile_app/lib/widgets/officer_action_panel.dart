import 'package:material_ui/material_ui.dart';

import '../models/tactical_models.dart';
import '../services/auth_service.dart';
import '../services/gps_service.dart';
import '../services/har_service.dart';
import '../theme/tactical_theme.dart';
import 'movement_health_card.dart';
import 'status_badge.dart';

/// Officer-only tactical action panel (locked to signed-in unit, real GPS only).
class OfficerActionPanel extends StatelessWidget {
  const OfficerActionPanel({
    super.key,
    required this.officer,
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
    required this.onLogout,
  });

  final AuthUser officer;
  final UnitSnapshot unit;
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
  final VoidCallback onLogout;

  (String, Color) _gpsVisual() {
    switch (gpsStatus) {
      case GpsStatus.tracking:
        return ('GPS LOCK', TacticalColors.emerald);
      case GpsStatus.initializing:
        return ('ACQUIRING', TacticalColors.cyan);
      case GpsStatus.permissionDenied:
        return ('NO PERMISSION', TacticalColors.red);
      case GpsStatus.serviceDisabled:
        return ('GPS OFF', TacticalColors.amber);
      case GpsStatus.error:
        return ('GPS ERROR', TacticalColors.red);
    }
  }

  @override
  Widget build(BuildContext context) {
    final hasReroute = unit.rerouteSuggestion?.available == true;
    final (gpsLabel, gpsColor) = _gpsVisual();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Locked officer identity & live link status
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: PanelSectionHeader(
                        icon: Icons.badge_outlined,
                        title: 'Field Unit Profile',
                      ),
                    ),
                    GestureDetector(
                      onTap: onToggleWs,
                      child: TacticalPill(
                        icon: wsConnected ? Icons.wifi : Icons.wifi_off,
                        label: wsConnected ? 'LIVE' : 'OFFLINE',
                        color: wsConnected ? TacticalColors.emerald : TacticalColors.red,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  decoration: BoxDecoration(
                    color: TacticalColors.bg,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: TacticalColors.border),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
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
                            const SizedBox(height: 2),
                            Text(
                              '${officer.zoneId} • ${officer.stationId}',
                              style: const TextStyle(
                                color: TacticalColors.textMuted,
                                fontSize: 10.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                      StatusBadge(
                        state: unit.state,
                        isStraggler: unit.isStraggler,
                        isOffline: unit.isOffline,
                        compact: true,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: KpiTile(
                        label: 'ETA',
                        value: formatEta(unit.etaS),
                        color: TacticalColors.cyan,
                        compact: true,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: KpiTile(
                        label: 'DISTANCE',
                        value: formatDistance(unit.distanceToDestM),
                        color: unit.withinArrivalGeofence
                            ? TacticalColors.emerald
                            : TacticalColors.amber,
                        compact: true,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: KpiTile(
                        label: 'ISOCHRONE',
                        value: unit.insideIsochrone ? 'IN' : 'OUT',
                        color: unit.insideIsochrone
                            ? TacticalColors.cyan
                            : TacticalColors.red,
                        compact: true,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),

        if (hasReroute) ...[
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.all(11),
            decoration: BoxDecoration(
              color: TacticalColors.emerald.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: TacticalColors.emerald.withValues(alpha: 0.5)),
            ),
            child: Row(
              children: [
                const Icon(Icons.alt_route, color: TacticalColors.emerald, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Faster Route Available',
                        style: TextStyle(
                          color: TacticalColors.emerald,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        'Saves ${formatEta(unit.rerouteSuggestion!.timeSavedS)} via bypass',
                        style: const TextStyle(
                          color: TacticalColors.textSecondary,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ),
                ),
                FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: TacticalColors.emerald,
                    foregroundColor: TacticalColors.bg,
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  ),
                  onPressed: onAcceptReroute,
                  child: const Text(
                    'Accept',
                    style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
          ),
        ],

        const SizedBox(height: 10),

        // Primary tactical actions
        Row(
          children: [
            Expanded(
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: TacticalColors.sky,
                  foregroundColor: TacticalColors.bg,
                  padding: const EdgeInsets.symmetric(vertical: 12),
                ),
                onPressed: unit.state == 'ARRIVED' ? null : onAcknowledge,
                icon: const Icon(Icons.check_circle_outline, size: 17),
                label: Text(
                  unit.state == 'ASSIGNED' ? 'Acknowledge' : 'Acknowledged',
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: unit.withinArrivalGeofence
                      ? TacticalColors.emerald
                      : TacticalColors.panel,
                  foregroundColor: unit.withinArrivalGeofence
                      ? TacticalColors.bg
                      : TacticalColors.textSecondary,
                  side: BorderSide(
                    color: unit.withinArrivalGeofence
                        ? TacticalColors.emerald
                        : TacticalColors.border,
                  ),
                  padding: const EdgeInsets.symmetric(vertical: 12),
                ),
                onPressed: onConfirmArrival,
                icon: const Icon(Icons.fingerprint, size: 17),
                label: const Text(
                  'Confirm Arrival',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                ),
              ),
            ),
          ],
        ),

        const SizedBox(height: 12),

        // Live hardware GPS status card (no mock controls)
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: PanelSectionHeader(
                        icon: Icons.gps_fixed,
                        title: 'Device GPS Telemetry',
                      ),
                    ),
                    TacticalPill(
                      icon: Icons.satellite_alt,
                      label: gpsLabel,
                      color: gpsColor,
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                if (lastFix != null)
                  Text(
                    '${lastFix!.lat.toStringAsFixed(5)}, ${lastFix!.lon.toStringAsFixed(5)} '
                    '• ±${lastFix!.accuracyM.round()}m • ${lastFix!.speedKmh.toStringAsFixed(1)} km/h',
                    style: const TextStyle(
                      color: TacticalColors.textSecondary,
                      fontSize: 11,
                      fontFamily: 'monospace',
                    ),
                  )
                else
                  Text(
                    gpsDetail ?? 'Waiting for hardware GPS lock...',
                    style: TextStyle(
                      color: gpsStatus == GpsStatus.permissionDenied || gpsStatus == GpsStatus.error
                          ? TacticalColors.red
                          : TacticalColors.textMuted,
                      fontSize: 11,
                    ),
                  ),
                if (gpsStatus == GpsStatus.permissionDenied ||
                    gpsStatus == GpsStatus.serviceDisabled ||
                    gpsStatus == GpsStatus.error) ...[
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: onRetryGps,
                    icon: const Icon(Icons.refresh, size: 16),
                    label: const Text('Retry GPS Lock', style: TextStyle(fontSize: 11.5)),
                  ),
                ],
              ],
            ),
          ),
        ),

        const SizedBox(height: 12),

        if (harSnapshot != null) ...[
          MovementHealthCard(snapshot: harSnapshot!),
          const SizedBox(height: 12),
        ],

        // Quantized nearby peers card
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const PanelSectionHeader(
                  icon: Icons.security,
                  title: 'Nearby Peers (~75m Quantized)',
                ),
                const SizedBox(height: 4),
                const Text(
                  'Server-scoped chain-of-command view (no exact GPS or history).',
                  style: TextStyle(color: TacticalColors.textMuted, fontSize: 10.5),
                ),
                const SizedBox(height: 8),
                if (peers.isEmpty)
                  const Text(
                    'No other units assigned to this operation.',
                    style: TextStyle(color: TacticalColors.textMuted, fontSize: 11),
                  )
                else
                  ...peers.map((p) {
                    return Container(
                      margin: const EdgeInsets.only(bottom: 6),
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                      decoration: BoxDecoration(
                        color: TacticalColors.bg,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: TacticalColors.border),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '${p.callsign} (${p.rank})',
                                  style: const TextStyle(
                                    color: TacticalColors.textPrimary,
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w600,
                                    fontFamily: 'monospace',
                                  ),
                                ),
                                Text(
                                  '~${p.approxPosition.lat.toStringAsFixed(4)}, ${p.approxPosition.lon.toStringAsFixed(4)}',
                                  style: const TextStyle(
                                    color: TacticalColors.textMuted,
                                    fontSize: 10,
                                    fontFamily: 'monospace',
                                  ),
                                ),
                              ],
                            ),
                          ),
                          StatusBadge(
                            state: p.status,
                            isStraggler: p.isStraggler,
                            isOffline: p.isOffline,
                            compact: true,
                          ),
                        ],
                      ),
                    );
                  }),
              ],
            ),
          ),
        ),

        const SizedBox(height: 12),

        OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
            foregroundColor: TacticalColors.textSecondary,
            side: const BorderSide(color: TacticalColors.border),
            padding: const EdgeInsets.symmetric(vertical: 12),
          ),
          onPressed: onLogout,
          icon: const Icon(Icons.logout, size: 17),
          label: const Text('Sign Out', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
        ),
      ],
    );
  }
}
