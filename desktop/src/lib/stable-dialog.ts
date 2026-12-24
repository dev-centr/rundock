/** Pure sizing math for keeping modal dialogs at the height of their tallest option. */

export interface OptionHeightSnapshot {
  /** Coupled regions sharing a scope switch together (e.g. a single tab value driving multiple slots). */
  scope: string;
  /** Currently active option key for this region. */
  activeKey: string;
  /** Measured pre-transform outer block height (px) per option key. */
  heights: Record<string, number>;
  /** Set false when this region sits in a horizontal track and does not add to dialog height. */
  vertical?: boolean;
}

/**
 * Computes the unconstrained target outer height of a dialog across all registered
 * option-switching regions.
 *
 * For each scope, we evaluate the total height delta of every option key `k` across
 * all regions coupled to that scope (`sum_r (h[r][k] - h[r][activeKey_r])`), take
 * the maximum non-negative delta for that scope, and sum independent scopes onto
 * `currentNaturalHeight`.
 */
export function computeStableDialogTarget(
  currentNaturalHeight: number,
  regions: Iterable<OptionHeightSnapshot>,
): number | null {
  if (!Number.isFinite(currentNaturalHeight) || currentNaturalHeight <= 0) {
    return null;
  }

  const byScope = new Map<string, OptionHeightSnapshot[]>();
  let qualifying = 0;

  for (const region of regions) {
    if (region.vertical === false) continue;
    const keys = Object.keys(region.heights);
    if (keys.length < 2) continue;
    qualifying++;
    const list = byScope.get(region.scope);
    if (list) list.push(region);
    else byScope.set(region.scope, [region]);
  }

  if (qualifying === 0) return null;

  let totalMaxDelta = 0;

  for (const scopeRegions of byScope.values()) {
    const unionKeys = new Set<string>();
    for (const r of scopeRegions) {
      for (const k of Object.keys(r.heights)) unionKeys.add(k);
    }

    let scopeMaxDelta = 0;
    for (const key of unionKeys) {
      let delta = 0;
      for (const r of scopeRegions) {
        const activeH = r.heights[r.activeKey] ?? 0;
        const optionH = r.heights[key] ?? activeH;
        delta += optionH - activeH;
      }
      if (delta > scopeMaxDelta) scopeMaxDelta = delta;
    }

    totalMaxDelta += scopeMaxDelta;
  }

  return Math.ceil(currentNaturalHeight + totalMaxDelta);
}

/**
 * Clamps a target dialog min-height against the dialog's maximum height in pixels.
 * Necessary because CSS `min-height` overrides `max-height`.
 */
export function clampDialogMinHeight(
  targetHeight: number | null,
  maxHeightPx: number | null,
): number | null {
  if (targetHeight == null || !Number.isFinite(targetHeight) || targetHeight <= 0) {
    return null;
  }
  const rounded = Math.ceil(targetHeight);
  if (maxHeightPx != null && Number.isFinite(maxHeightPx) && maxHeightPx > 0) {
    return Math.min(rounded, Math.floor(maxHeightPx));
  }
  return rounded;
}
