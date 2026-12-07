import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Days that count as 100% health (web HEALTH_FULL_DAYS).
const kHealthFullDays = 365;

/// Health REMAINING (100% = just serviced) — same as web
/// `frontend/src/components/VehicleHealthIndicators.tsx` +
/// `frontend/src/lib/vehicleHealthRemaining.ts`:
///  * indicator with Fixed KM / Fixed Days → 100% until a service date is
///    recorded, then 100 − interval used (days or km, whichever is further);
///  * no interval → the vehicle's shared % (`healthPercentDisplay`), else the
///    −1%/day decay from `healthPercentBaselineAt`, else the stored value.
int computeVehicleHealthPercent(
  Map<String, dynamic>? indicator,
  num? vehicleMileage, {
  DateTime? baselineAt,
  num? sharedPercent,
}) {
  if (indicator == null || indicator.isEmpty) return 0;

  double numOf(dynamic v) => v is num ? v.toDouble() : 0.0;
  final fixedKm = numOf(indicator['fixedKm']);
  final fixedDays = numOf(indicator['fixedDays']);
  final hasInterval = fixedKm > 0 || fixedDays > 0;

  if (!hasInterval) {
    if (sharedPercent != null) {
      return sharedPercent.round().clamp(0, 100);
    }
    if (baselineAt != null) return dailyDecayPercentFromBaseline(baselineAt);
    return numOf(indicator['value']).round().clamp(0, 100);
  }

  // Days rule: % = remaining days / 365 × 100 (web parity).
  final lastServiceDateRaw = indicator['lastServiceDate'];
  final parsed = lastServiceDateRaw == null
      ? null
      : DateTime.tryParse(lastServiceDateRaw.toString());
  var diffDays = 0;
  if (parsed != null) {
    final local = parsed.toLocal();
    final lastDateMidnight = DateTime(local.year, local.month, local.day);
    final now = DateTime.now();
    final nowMidnight = DateTime(now.year, now.month, now.day);
    diffDays = nowMidnight.difference(lastDateMidnight).inDays.abs();
  }

  final percents = <double>[];
  if (fixedDays > 0) {
    percents.add(
      math.min(
        100.0,
        math.max(0.0, fixedDays - diffDays) / kHealthFullDays * 100.0,
      ),
    );
  }
  if (fixedKm > 0) {
    final diffKm = parsed == null
        ? 0.0
        : math.max(
            0.0,
            (vehicleMileage ?? 0).toDouble() -
                numOf(indicator['lastServiceKm']),
          );
    percents.add(100.0 - math.min(100.0, (diffKm / fixedKm) * 100.0));
  }
  return percents.reduce(math.min).round().clamp(0, 100);
}

/// Same calendar day as baseline → 100%; each following calendar day −1%.
int dailyDecayPercentFromBaseline(DateTime baselineAt) {
  final b = baselineAt.toLocal();
  final bMid = DateTime(b.year, b.month, b.day);
  final now = DateTime.now();
  final nMid = DateTime(now.year, now.month, now.day);
  final elapsed = math.max(0, nMid.difference(bMid).inDays);
  return math.max(0, 100 - elapsed);
}

/// Same color bands as web: ≤20% red, ≤50% orange, otherwise blue.
HealthPercentColors healthPercentColors(int percent) {
  if (percent <= 20) {
    return const HealthPercentColors(
      text: Color(0xFFDC2626),
      barStart: Color(0xFFDC2626),
      barEnd: Color(0xFFF87171),
    );
  }
  if (percent <= 50) {
    return const HealthPercentColors(
      text: Color(0xFFEA580C),
      barStart: Color(0xFFEA580C),
      barEnd: Color(0xFFFB923C),
    );
  }
  return const HealthPercentColors(
    text: Color(0xFF2563EB),
    barStart: Color(0xFF2563EB),
    barEnd: Color(0xFF60A5FA),
  );
}

class HealthPercentColors {
  final Color text;
  final Color barStart;
  final Color barEnd;

  const HealthPercentColors({
    required this.text,
    required this.barStart,
    required this.barEnd,
  });
}
