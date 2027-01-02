import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'models/tactical_models.dart';
import 'screens/login_screen.dart';
import 'screens/officer_screen.dart';
import 'services/auth_service.dart';
import 'services/gps_service.dart';
import 'services/har_service.dart';
import 'services/isochrone_api_client.dart';
import 'services/push_notification_service.dart';
import 'services/tee_signing_service.dart';
import 'theme/tactical_theme.dart';
import 'widgets/status_badge.dart';

void main() {
  runApp(const KochiTacticalApp());
}

class KochiTacticalApp extends StatefulWidget {
  const KochiTacticalApp({super.key, this.authService});

  final AuthService? authService;

  @override
  State<KochiTacticalApp> createState() => _KochiTacticalAppState();
}

class _KochiTacticalAppState extends State<KochiTacticalApp> {
  late final AuthService _authService = widget.authService ?? AuthService();
  late final bool _ownsAuthService = widget.authService == null;
  AuthSession? _session;
  bool _restoring = true;

  @override
  void initState() {
    super.initState();
    _restore();
  }

  @override
  void dispose() {
    if (_ownsAuthService) _authService.dispose();
    super.dispose();
  }

  Future<void> _restore() async {
    final restored = await _authService.restoreSession();
    if (!mounted) return;
    setState(() {
      _session = restored;
      _restoring = false;
    });
  }

  Future<void> _handleLogout() async {
    await _authService.logout();
    if (!mounted) return;
    setState(() => _session = null);
  }

  @override
  Widget build(BuildContext context) {
    Widget home;
    if (_restoring) {
      home = const Scaffold(
        body: Center(
          child: CircularProgressIndicator(color: TacticalColors.cyan),
        ),
      );
    } else if (_session == null) {
      home = LoginScreen(
        authService: _authService,
        onAuthenticated: (session) => setState(() => _session = session),
      );
    } else {
      home = OfficerHomeShell(
        key: ValueKey(_session!.user.unitId),
        session: _session!,
        authService: _authService,
        onSessionRefreshed: (session) => setState(() => _session = session),
        onLogout: _handleLogout,
      );
    }

    return MaterialApp(
      title: 'Kochi Field Officer',
      debugShowCheckedModeBanner: false,
      theme: buildTacticalTheme(),
      home: home,
    );
  }
}

class OfficerHomeShell extends StatefulWidget {
  const OfficerHomeShell({
    super.key,
    required this.session,
    required this.authService,
    required this.onSessionRefreshed,
    required this.onLogout,
  });

  final AuthSession session;
  final AuthService authService;
  final ValueChanged<AuthSession> onSessionRefreshed;
  final VoidCallback onLogout;

  @override
  State<OfficerHomeShell> createState() => _OfficerHomeShellState();
}

class _OfficerHomeShellState extends State<OfficerHomeShell> with WidgetsBindingObserver {
  late final IsochroneApiClient _api = IsochroneApiClient(
    accessToken: widget.session.accessToken,
  );
  final GpsService _gps = GpsService();
  final HarService _har = HarService();
  final TeeSigningService _tee = TeeSigningService();
  final PushNotificationService _push = PushNotificationService();

  OperationState? _operation;
  UnitSnapshot? _unit;
  String? _dutyStatus;
  HarSnapshot _harSnapshot = const HarSnapshot();
  List<PeerSnapshot> _peers = const [];
  bool _wsConnected = false;
  bool _manualDisconnect = false;
  bool _inForeground = true;

  GpsStatus _gpsStatus = GpsStatus.initializing;
  String? _gpsDetail;
  GpsFix? _lastFix;
  DateTime? _lastTelemetrySent;
  DateTime? _lastSyncedAt;

  WebSocketChannel? _unitWs;
  StreamSubscription<dynamic>? _unitWsSub;
  Timer? _syncTimer;
  Timer? _wsReconnectTimer;

  AuthUser get _officer => widget.session.user;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _har.listen((snap) {
      if (!mounted) return;
      setState(() => _harSnapshot = snap);
    });
    _syncTacticalView();
    _connectUnitWs();
    _startGps();
    _push.start(
      api: _api,
      unitId: _officer.unitId,
      onForegroundDispatch: (title, body) {
        _showMessage('$title — $body');
        _syncTacticalView();
      },
    );
    _startSyncTimer();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _inForeground = true;
      _startSyncTimer();
      _syncTacticalView();
      if (!_wsConnected && !_manualDisconnect) {
        _connectUnitWs();
      }
    } else if (state == AppLifecycleState.paused || state == AppLifecycleState.detached) {
      _inForeground = false;
      _syncTimer?.cancel();
      _syncTimer = null;
      _wsReconnectTimer?.cancel();
      _wsReconnectTimer = null;
    }
  }

  void _startSyncTimer() {
    _syncTimer?.cancel();
    // Officers do not join the Admin-only operation broadcast socket, so poll
    // the minimal server-filtered tactical-view payload every 10s while in foreground.
    _syncTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      final last = _lastSyncedAt;
      if (last != null && DateTime.now().difference(last) < const Duration(seconds: 8)) {
        return;
      }
      _syncTacticalView();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _syncTimer?.cancel();
    _wsReconnectTimer?.cancel();
    _disconnectWs();
    _gps.stop();
    _har.dispose();
    _push.stop();
    _api.dispose();
    super.dispose();
  }

  void _showMessage(String text, {bool isError = false}) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          text,
          style: TextStyle(color: isError ? TacticalColors.red : TacticalColors.textPrimary),
        ),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  void _disconnectWs() {
    _unitWsSub?.cancel();
    _unitWsSub = null;
    _unitWs?.sink.close();
    _unitWs = null;
  }

  void _scheduleWsReconnect() {
    if (_manualDisconnect || !_inForeground || !mounted) return;
    _wsReconnectTimer?.cancel();
    _wsReconnectTimer = Timer(const Duration(seconds: 4), () {
      if (!_manualDisconnect && _inForeground && mounted && !_wsConnected) {
        _connectUnitWs();
      }
    });
  }

  void _connectUnitWs() {
    _wsReconnectTimer?.cancel();
    _disconnectWs();
    try {
      final channel = _api.connectUnitWs(_officer.unitId);
      _unitWs = channel;
      _unitWsSub = channel.stream.listen(
        (_) {
          if (mounted && !_wsConnected) setState(() => _wsConnected = true);
        },
        onError: (_) {
          if (mounted) setState(() => _wsConnected = false);
          _scheduleWsReconnect();
        },
        onDone: () {
          if (mounted) setState(() => _wsConnected = false);
          _scheduleWsReconnect();
        },
      );
      if (mounted) setState(() => _wsConnected = true);
    } catch (_) {
      if (mounted) setState(() => _wsConnected = false);
      _scheduleWsReconnect();
    }
  }

  void _syncHarMode() {
    final canStart = _gpsStatus == GpsStatus.tracking;
    if (!canStart) {
      if (_gpsStatus == GpsStatus.permissionDenied ||
          _gpsStatus == GpsStatus.serviceDisabled) {
        _har.setMode(HarDutyMode.off);
      }
      return;
    }
    final targetMode = resolveHarDutyMode(
      hasActiveOperation: _operation != null,
      dutyStatus: _dutyStatus,
    );
    _har.setMode(targetMode);
  }

  Future<void> _startGps() async {
    await _gps.start(
      onStatus: (status, detail) {
        if (!mounted) return;
        setState(() {
          _gpsStatus = status;
          _gpsDetail = detail;
        });
        _syncHarMode();
      },
      onFix: (fix) {
        if (!mounted) return;
        setState(() => _lastFix = fix);
        _har.feedGps(fix);
        _maybeSendTelemetry(fix);
      },
    );
  }

  Future<void> _maybeSendTelemetry(GpsFix fix) async {
    final now = DateTime.now();
    if (_lastTelemetrySent != null &&
        now.difference(_lastTelemetrySent!) < const Duration(seconds: 5)) {
      return;
    }
    _lastTelemetrySent = now;
    final harActive = _harSnapshot.sensorHealth != 'OFF';
    try {
      await _api.postTelemetry(
        unitId: _officer.unitId,
        lat: fix.lat,
        lon: fix.lon,
        speedKmh: fix.speedKmh,
        source: 'FLUTTER_GPS',
        sirenActive: true,
        activity: harActive ? _harSnapshot.activity : null,
        activityConfidence:
            harActive && _harSnapshot.hasPrediction ? _harSnapshot.confidence : null,
        gpsAccuracyM: fix.accuracyM,
        batteryPct: _harSnapshot.batteryPct >= 0 ? _harSnapshot.batteryPct : null,
        sensorHealth: harActive ? _harSnapshot.sensorHealth : null,
      );
      await _syncTacticalView();
    } on ApiException catch (e) {
      if (e.statusCode == 401) {
        await _tryRefreshOrLogout();
      }
    } catch (_) {
      // Transient offline state; next GPS tick retries automatically.
    }
  }

  Future<bool> _tryRefreshOrLogout() async {
    final refreshToken = widget.session.refreshToken;
    if (refreshToken.isNotEmpty) {
      final refreshed = await widget.authService.refreshSession(refreshToken);
      if (refreshed != null) {
        _api.setAccessToken(refreshed.accessToken);
        widget.onSessionRefreshed(refreshed);
        _connectUnitWs();
        return true;
      }
    }
    widget.onLogout();
    return false;
  }

  void _applyTacticalView(Map<String, dynamic> json) {
    final rawOp = json['active_operation'];
    final rawUnit = json['unit'];
    final rawPeers = json['peers'];
    final dutyStatus = rawUnit is Map<String, dynamic>
        ? rawUnit['duty_status']?.toString()
        : null;

    final peers = <PeerSnapshot>[];
    if (rawPeers is List) {
      for (final entry in rawPeers) {
        if (entry is Map<String, dynamic>) {
          final parsed = PeerSnapshot.fromJson(entry);
          if (parsed != null) peers.add(parsed);
        }
      }
    }

    if (rawOp is! Map<String, dynamic> || rawUnit is! Map<String, dynamic>) {
      setState(() {
        _operation = null;
        _unit = null;
        _dutyStatus = dutyStatus;
        _peers = peers;
      });
      _syncHarMode();
      return;
    }

    final dest = GeoPoint(
      ((rawOp['dest_lat'] as num?) ?? 9.9742).toDouble(),
      ((rawOp['dest_lon'] as num?) ?? 76.2815).toDouble(),
    );
    final unitSnap = UnitSnapshot.fromJson(rawUnit, fallbackPosition: dest);
    final remainingS = ((rawOp['remaining_s'] as num?) ?? 0.0).toDouble();
    final geofenceRadiusM = ((rawOp['geofence_radius_m'] as num?) ?? 50.0).toDouble();

    final opState = OperationState(
      id: (rawOp['id'] ?? '').toString(),
      title: (rawOp['title'] ?? 'Active Operation').toString(),
      dest: dest,
      remainingS: remainingS,
      routingProfile: routingProfileFromApi(_officer.profileType),
      isochronePolygon: geoPointsFromGeoJson(rawOp['isochrone_geojson']),
      geofenceRadiusM: geofenceRadiusM,
    );

    _lastSyncedAt = DateTime.now();
    setState(() {
      _operation = opState;
      _unit = unitSnap;
      _dutyStatus = dutyStatus;
      _peers = peers;
    });
    _syncHarMode();
  }

  Future<void> _syncTacticalView() async {
    try {
      final json = await _api.getOfficerTacticalView(_officer.unitId);
      if (!mounted) return;
      _applyTacticalView(json);
    } on ApiException catch (e) {
      if (e.statusCode == 401) {
        await _tryRefreshOrLogout();
      }
    } catch (_) {
      // Keep last known view when network drops temporarily.
    }
  }

  void _toggleWs() {
    if (_wsConnected) {
      _manualDisconnect = true;
      _wsReconnectTimer?.cancel();
      _disconnectWs();
      setState(() => _wsConnected = false);
      _showMessage('Link disconnected.');
    } else {
      _manualDisconnect = false;
      _connectUnitWs();
      _syncTacticalView();
      _showMessage('Reconnecting...');
    }
  }

  Future<void> _acknowledge() async {
    final op = _operation;
    if (op == null) return;
    try {
      await _api.acknowledgeOperation(op.id, _officer.unitId);
      await _syncTacticalView();
      _showMessage('Operation acknowledged.');
    } catch (e) {
      _showMessage('Acknowledge failed: $e', isError: true);
    }
  }

  Future<void> _acceptReroute() async {
    final op = _operation;
    if (op == null) return;
    try {
      await _api.acceptReroute(op.id, _officer.unitId);
      await _syncTacticalView();
      _showMessage('Reroute accepted.');
    } catch (e) {
      _showMessage('Reroute failed: $e', isError: true);
    }
  }

  Future<void> _confirmArrival() async {
    final op = _operation;
    if (op == null) return;
    try {
      final challenge = await _api.requestArrivalChallenge(op.id, _officer.unitId);
      if (!challenge.withinGeofence) {
        _showMessage(
          'Outside ${challenge.geofenceRadiusM.round()}m arrival geofence '
          '(${formatDistance(challenge.distanceToDestM)} away).',
          isError: true,
        );
        return;
      }
      final signed = await _tee.signArrivalNonce(
        api: _api,
        opId: op.id,
        unitId: _officer.unitId,
        nonce: challenge.nonce,
      );
      await _api.verifyArrival(
        opId: op.id,
        unitId: _officer.unitId,
        nonce: challenge.nonce,
        signatureB64: signed.signatureB64,
      );
      await _syncTacticalView();
      _showMessage('ARRIVED confirmed (${signed.modeLabel}).');
    } on TeeSigningException catch (e) {
      _showMessage(e.message, isError: true);
    } catch (e) {
      _showMessage('Arrival verification failed: $e', isError: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final op = _operation;
    return Scaffold(
      appBar: PreferredSize(
        preferredSize: const Size.fromHeight(54),
        child: Container(
          decoration: const BoxDecoration(
            color: TacticalColors.surface,
            border: Border(bottom: BorderSide(color: TacticalColors.border)),
          ),
          child: SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                children: [
                  Container(
                    width: 30,
                    height: 30,
                    decoration: BoxDecoration(
                      color: TacticalColors.cyan.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: TacticalColors.cyan.withValues(alpha: 0.5)),
                    ),
                    child: const Icon(Icons.shield_outlined, size: 17, color: TacticalColors.cyan),
                  ),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _officer.badgeNo,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: TacticalColors.textPrimary,
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            fontFamily: 'monospace',
                          ),
                        ),
                        Text(
                          op != null
                              ? '${op.title} • T-${formatEta(op.remainingS)}'
                              : '${_officer.rank} • ${_officer.zoneId}',
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: TacticalColors.textMuted,
                            fontSize: 10.5,
                            fontFamily: 'monospace',
                          ),
                        ),
                      ],
                    ),
                  ),
                  GestureDetector(
                    onTap: _toggleWs,
                    child: TacticalPill(
                      icon: _wsConnected ? Icons.wifi : Icons.wifi_off,
                      label: _wsConnected ? 'LIVE' : 'OFFLINE',
                      color: _wsConnected ? TacticalColors.emerald : TacticalColors.red,
                    ),
                  ),
                  const SizedBox(width: 4),
                  IconButton(
                    tooltip: 'Sign Out',
                    onPressed: widget.onLogout,
                    icon: const Icon(Icons.logout, size: 19, color: TacticalColors.textSecondary),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
      body: OfficerScreen(
        officer: _officer,
        operation: _operation,
        unit: _unit,
        peers: _peers,
        wsConnected: _wsConnected,
        gpsStatus: _gpsStatus,
        gpsDetail: _gpsDetail,
        lastFix: _lastFix,
        harSnapshot: _harSnapshot,
        onToggleWs: _toggleWs,
        onAcknowledge: _acknowledge,
        onAcceptReroute: _acceptReroute,
        onConfirmArrival: _confirmArrival,
        onRetryGps: _startGps,
        onRefresh: _syncTacticalView,
        onLogout: widget.onLogout,
      ),
    );
  }
}
