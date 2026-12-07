/** Days that count as 100% health. */
export const HEALTH_FULL_DAYS = 365;

/** Same calendar day as baseline → 100%; each following calendar day −1% (min 0). */
export function dailyDecayPercentFromBaseline(baselineAt: string | Date | null | undefined): number {
  if (!baselineAt) return 100;

  const baseline = new Date(baselineAt);
  const bMid = new Date(baseline.getFullYear(), baseline.getMonth(), baseline.getDate());
  const now = new Date();
  const nMid = new Date(now.getFullYear(), now.getMonth(), now.getDate());
  const diffDays = Math.floor((nMid.getTime() - bMid.getTime()) / (1000 * 60 * 60 * 24));
  const elapsed = Math.max(0, diffDays);
  return Math.max(0, 100 - elapsed);
}

/**
 * Per-indicator remaining % when the vehicle has no `healthPercentBaselineAt` (legacy).
 * Fixed Days: % = (Fixed Days − days since last service) / 365 × 100. Fixed KM: % of km left. Lower of the two.
 */
export function calculateRemainingHealthPercentLegacy(
  indicator:
    | {
        value?: number;
        fixedKm?: number;
        fixedDays?: number;
        lastServiceDate?: string | Date | null;
        lastServiceKm?: number;
      }
    | null
    | undefined,
  currentKm: number
): number {
  if (!indicator) return 0;

  const fixedKm = indicator.fixedKm || 0;
  const fixedDays = indicator.fixedDays || 0;

  if (fixedKm <= 0 && fixedDays <= 0) {
    return Math.round(Math.min(100, Math.max(0, indicator.value ?? 0)));
  }

  // Days rule: % = remaining days / 365 × 100 (365+ days left = 100%).
  // Remaining days = Fixed Days − days since the last service.
  let diffDays = 0;
  if (indicator.lastServiceDate) {
    const now = new Date();
    const lastDate = new Date(indicator.lastServiceDate);
    const lastDateMidnight = new Date(lastDate.getFullYear(), lastDate.getMonth(), lastDate.getDate());
    const nowMidnight = new Date(now.getFullYear(), now.getMonth(), now.getDate());
    diffDays = Math.floor(Math.abs(nowMidnight.getTime() - lastDateMidnight.getTime()) / (1000 * 60 * 60 * 24));
  }
  const percents: number[] = [];
  if (fixedDays > 0) {
    percents.push(Math.min(100, (Math.max(0, fixedDays - diffDays) / HEALTH_FULL_DAYS) * 100));
  }
  if (fixedKm > 0) {
    const diffKm = indicator.lastServiceDate ? Math.max(0, currentKm - (indicator.lastServiceKm || 0)) : 0;
    percents.push(100 - Math.min(100, (diffKm / fixedKm) * 100));
  }
  return Math.round(Math.max(0, Math.min(...percents)));
}

/** Unified display: baseline mode = same % for all indicators (−1%/day); otherwise legacy per row. */
export function calculateHealthDisplayPercent(
  indicator:
    | {
        value?: number;
        fixedKm?: number;
        fixedDays?: number;
        lastServiceDate?: string | Date | null;
        lastServiceKm?: number;
      }
    | null
    | undefined,
  currentKm: number,
  vehicleBaselineAt?: string | Date | null
): number {
  const hasInterval = indicator && ((indicator.fixedKm || 0) > 0 || (indicator.fixedDays || 0) > 0);
  if (vehicleBaselineAt && !hasInterval) {
    return dailyDecayPercentFromBaseline(vehicleBaselineAt);
  }
  return calculateRemainingHealthPercentLegacy(indicator, currentKm);
}
