import 'package:material_ui/material_ui.dart';

/// Exact tactical dark palette matching the Isochrone React/Tailwind frontend.
class TacticalColors {
  TacticalColors._();

  static const Color bg = Color(0xFF0B0F14);
  static const Color surface = Color(0xFF111827);
  static const Color panel = Color(0xFF151D2B);
  static const Color border = Color(0xFF1F2937);

  static const Color textPrimary = Color(0xFFF1F5F9);
  static const Color textSecondary = Color(0xFF94A3B8);
  static const Color textMuted = Color(0xFF64748B);

  // Operational status accents
  static const Color cyan = Color(0xFF06B6D4); // Isochrone / INSIDE_ISOCHRONE
  static const Color emerald = Color(0xFF10B981); // ARRIVED / Geofence
  static const Color amber = Color(0xFFF59E0B); // EN_ROUTE / Euclidean baseline
  static const Color sky = Color(0xFF38BDF8); // ACKNOWLEDGED / Self route
  static const Color red = Color(0xFFEF4444); // STRAGGLER / OFFLINE
  static const Color slate = Color(0xFF94A3B8); // STANDBY / ASSIGNED
}

class TacticalBreakpoints {
  TacticalBreakpoints._();

  static const double officerSplitMin = 900;
}

ThemeData buildTacticalTheme() {
  final base = ThemeData.dark(useMaterial3: true);
  return base.copyWith(
    scaffoldBackgroundColor: TacticalColors.bg,
    canvasColor: TacticalColors.surface,
    colorScheme: const ColorScheme.dark(
      primary: TacticalColors.cyan,
      onPrimary: Color(0xFF062129),
      secondary: TacticalColors.emerald,
      onSecondary: Color(0xFF052218),
      error: TacticalColors.red,
      surface: TacticalColors.surface,
      onSurface: TacticalColors.textPrimary,
      outline: TacticalColors.border,
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: TacticalColors.surface,
      foregroundColor: TacticalColors.textPrimary,
      elevation: 0,
      surfaceTintColor: Colors.transparent,
    ),
    cardTheme: CardThemeData(
      color: TacticalColors.panel,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: const BorderSide(color: TacticalColors.border),
      ),
    ),
    dividerTheme: const DividerThemeData(
      color: TacticalColors.border,
      thickness: 1,
      space: 1,
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: TacticalColors.bg,
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
      labelStyle: const TextStyle(color: TacticalColors.textSecondary, fontSize: 12),
      hintStyle: const TextStyle(color: TacticalColors.textMuted, fontSize: 12),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: const BorderSide(color: TacticalColors.border),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: const BorderSide(color: TacticalColors.border),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: const BorderSide(color: TacticalColors.cyan, width: 1.5),
      ),
    ),
    sliderTheme: SliderThemeData(
      activeTrackColor: TacticalColors.cyan,
      inactiveTrackColor: TacticalColors.border,
      thumbColor: TacticalColors.cyan,
      overlayColor: TacticalColors.cyan.withValues(alpha: 0.16),
      trackHeight: 3,
      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: TacticalColors.panel,
      contentTextStyle: const TextStyle(color: TacticalColors.textPrimary, fontSize: 12),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: const BorderSide(color: TacticalColors.border),
      ),
      behavior: SnackBarBehavior.floating,
    ),
  );
}

class StatusVisual {
  const StatusVisual({
    required this.color,
    required this.label,
  });

  final Color color;
  final String label;
}

StatusVisual statusVisualFor({
  required String? state,
  bool isStraggler = false,
  bool isOffline = false,
}) {
  if (isOffline) {
    return const StatusVisual(color: TacticalColors.red, label: 'OFFLINE');
  }
  if (isStraggler) {
    return const StatusVisual(color: TacticalColors.red, label: 'STRAGGLER');
  }
  switch (state) {
    case 'ARRIVED':
      return const StatusVisual(color: TacticalColors.emerald, label: 'ARRIVED');
    case 'INSIDE_ISOCHRONE':
      return const StatusVisual(color: TacticalColors.cyan, label: 'INSIDE_ISOCHRONE');
    case 'EN_ROUTE':
      return const StatusVisual(color: TacticalColors.amber, label: 'EN_ROUTE');
    case 'ACKNOWLEDGED':
      return const StatusVisual(color: TacticalColors.sky, label: 'ACKNOWLEDGED');
    default:
      return StatusVisual(color: TacticalColors.slate, label: state ?? 'STANDBY');
  }
}

String formatEta(double? seconds) {
  if (seconds == null || seconds.isNaN) return '--';
  final s = seconds < 0 ? 0 : seconds.round();
  final m = s ~/ 60;
  final rem = s % 60;
  return '${m}m ${rem.toString().padLeft(2, '0')}s';
}

String formatDistance(double? meters) {
  if (meters == null || !meters.isFinite) return '--';
  if (meters < 1000) return '${meters.round()}m';
  return '${(meters / 1000).toStringAsFixed(2)}km';
}
