import assert from "node:assert/strict";
import { clampDialogMinHeight, computeStableDialogTarget } from "../src/lib/stable-dialog.ts";

// 1. Three tabs fitting within maxHeight produce an invariant target across all active tabs.
{
  const heights = { prompt: 320, cli: 260, manual: 210 };
  const chrome = 180;
  const maxH = 720;
  const targets = (["prompt", "cli", "manual"] as const).map((activeKey) => {
    const currentNatural = chrome + heights[activeKey];
    const target = computeStableDialogTarget(currentNatural, [
      { scope: "tabs", activeKey, heights },
    ]);
    return clampDialogMinHeight(target, maxH);
  });
  assert.deepEqual(targets, [500, 500, 500]);
}

// 2. Overflow tab (1200px) + short tab (420px) clamped to 720px; both clamp identically.
{
  const heights = { long: 1020, short: 240 };
  const chrome = 180;
  const maxH = 720;
  const onLong = clampDialogMinHeight(
    computeStableDialogTarget(chrome + heights.long, [{ scope: "t", activeKey: "long", heights }]),
    maxH,
  );
  const onShort = clampDialogMinHeight(
    computeStableDialogTarget(chrome + heights.short, [{ scope: "t", activeKey: "short", heights }]),
    maxH,
  );
  assert.equal(onLong, 720);
  assert.equal(onShort, 720);
}

// 3. Coupled multi-region switcher (DockModal pattern): takes max_k(R1(k) + R2(k)), never max(R1) + max(R2).
{
  const mainHeights = { server: 80, "folder-server": 110, gui: 60, "cli-run": 130 };
  const descHeights = { server: 0, "folder-server": 22, gui: 0, "cli-run": 0 };
  const chrome = 300;
  // Totals: server=380, folder-server=432, gui=360, cli-run=430.
  // Naive sum of independent maxes would be 300 + 130 + 22 = 452 (wrong!).
  for (const activeKey of ["server", "folder-server", "gui", "cli-run"] as const) {
    const currentNatural = chrome + mainHeights[activeKey] + descHeights[activeKey];
    const target = computeStableDialogTarget(currentNatural, [
      { scope: "kind", activeKey, heights: mainHeights },
      { scope: "kind", activeKey, heights: descHeights },
    ]);
    assert.equal(target, 432, `coupled target for activeKey=${activeKey}`);
  }
}

// 4. Independent scopes sum their non-negative max deltas.
{
  const r1 = { scope: "a", activeKey: "x", heights: { x: 100, y: 150 } };
  const r2 = { scope: "b", activeKey: "p", heights: { p: 40, q: 90 } };
  assert.equal(computeStableDialogTarget(400, [r1, r2]), 500);
}

// 5. Horizontal region (vertical: false) is ignored; stacked region (vertical: true) is included.
{
  const main = { scope: "kind", activeKey: "gui", heights: { server: 80, gui: 60 } };
  const portHorizontal = { scope: "kind", activeKey: "gui", heights: { server: 72, gui: 0 }, vertical: false };
  const portStacked = { scope: "kind", activeKey: "gui", heights: { server: 72, gui: 0 }, vertical: true };
  assert.equal(computeStableDialogTarget(360, [main, portHorizontal]), 380);
  assert.equal(computeStableDialogTarget(360, [main, portStacked]), 452);
}

// 6. Decision-flow growth and shrink: no ratchet.
{
  const baseHeights = { server: 80, "cli-run": 90 };
  const expandedHeights = { server: 80, "cli-run": 420 };
  const chrome = 300;
  const maxH = 600;

  const initial = clampDialogMinHeight(
    computeStableDialogTarget(chrome + baseHeights.server, [
      { scope: "kind", activeKey: "server", heights: baseHeights },
    ]),
    maxH,
  );
  const expanded = clampDialogMinHeight(
    computeStableDialogTarget(chrome + expandedHeights["cli-run"], [
      { scope: "kind", activeKey: "cli-run", heights: expandedHeights },
    ]),
    maxH,
  );
  const expandedOnSibling = clampDialogMinHeight(
    computeStableDialogTarget(chrome + expandedHeights.server, [
      { scope: "kind", activeKey: "server", heights: expandedHeights },
    ]),
    maxH,
  );
  const reverted = clampDialogMinHeight(
    computeStableDialogTarget(chrome + baseHeights["cli-run"], [
      { scope: "kind", activeKey: "cli-run", heights: baseHeights },
    ]),
    maxH,
  );

  assert.equal(initial, 390);
  assert.equal(expanded, 600);
  assert.equal(expandedOnSibling, 600);
  assert.equal(reverted, 390);
}

// 7. Single-option or empty regions return null (no forced min-height).
{
  assert.equal(computeStableDialogTarget(400, []), null);
  assert.equal(computeStableDialogTarget(400, [{ scope: "only", activeKey: "a", heights: { a: 100 } }]), null);
  assert.equal(clampDialogMinHeight(null, 720), null);
  assert.equal(clampDialogMinHeight(0, 720), null);
}

console.log("stable dialog math ok");
