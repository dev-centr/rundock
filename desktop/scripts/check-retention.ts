import {
  DEFAULT_RETENTION,
  retentionModeLabel,
  retentionModeOf,
  retentionPatchForPreset,
  showArchivedSection,
  showStoppedSection,
} from "../src/lib/retention.ts";

function assert(cond: unknown, msg: string): asserts cond {
  if (!cond) throw new Error(msg);
}

assert(!DEFAULT_RETENTION.retainStopped && !DEFAULT_RETENTION.retainArchived, "defaults must be transient");
assert(DEFAULT_RETENTION.mode === "transient", "default mode must be transient");

assert(retentionModeOf({ retainStopped: false, retainArchived: false }) === "transient", "mode transient");
assert(retentionModeOf({ retainStopped: true, retainArchived: false }) === "stopped", "mode stopped");
assert(retentionModeOf({ retainStopped: false, retainArchived: true }) === "archived", "mode archived");
assert(retentionModeOf({ retainStopped: true, retainArchived: true }) === "full", "mode full");

assert(retentionModeLabel("transient") === "Transient", "label transient");
assert(retentionModeLabel("stopped") === "Stopped only", "label stopped");
assert(retentionModeLabel("archived") === "Archived only", "label archived");
assert(retentionModeLabel("full") === "Stopped & archived", "label full");

const pTrans = retentionPatchForPreset("transient");
assert(!pTrans.retainStopped && !pTrans.retainArchived, "preset transient");
const pStop = retentionPatchForPreset("stopped");
assert(pStop.retainStopped && !pStop.retainArchived, "preset stopped");
const pFull = retentionPatchForPreset("full");
assert(pFull.retainStopped && pFull.retainArchived, "preset full");

// Stopped section visibility
assert(
  showStoppedSection({ retainStopped: false, stoppedCount: 0, hasQuery: false, justEnabled: false, ready: true }),
  "stopped opt-in header shows when ready and retention off",
);
assert(
  !showStoppedSection({ retainStopped: false, stoppedCount: 0, hasQuery: true, justEnabled: false, ready: true }),
  "stopped opt-in header hides during empty search",
);
assert(
  !showStoppedSection({ retainStopped: false, stoppedCount: 0, hasQuery: false, justEnabled: false, ready: false }),
  "stopped opt-in header waits until ready",
);
assert(
  !showStoppedSection({ retainStopped: true, stoppedCount: 0, hasQuery: false, justEnabled: false, ready: true }),
  "stopped section hides when enabled and empty unless just enabled",
);
assert(
  showStoppedSection({ retainStopped: true, stoppedCount: 0, hasQuery: false, justEnabled: true, ready: true }),
  "stopped section stays visible right after enabling history",
);
assert(
  showStoppedSection({ retainStopped: true, stoppedCount: 2, hasQuery: true, justEnabled: false, ready: true }),
  "stopped section shows when cards match query",
);

// Archived section visibility
assert(
  showArchivedSection({
    retainArchived: false,
    archivedCount: 0,
    showArchived: false,
    hasQuery: false,
    justEnabled: false,
    ready: true,
  }),
  "archived opt-in header shows when ready and retention off",
);
assert(
  !showArchivedSection({
    retainArchived: false,
    archivedCount: 0,
    showArchived: false,
    hasQuery: true,
    justEnabled: false,
    ready: true,
  }),
  "archived opt-in header hides during empty search",
);
assert(
  !showArchivedSection({
    retainArchived: false,
    archivedCount: 0,
    showArchived: false,
    hasQuery: false,
    justEnabled: false,
    ready: false,
  }),
  "archived opt-in header waits until ready",
);
assert(
  showArchivedSection({
    retainArchived: true,
    archivedCount: 0,
    showArchived: false,
    hasQuery: false,
    justEnabled: true,
    ready: true,
  }),
  "archived section stays visible right after enabling history",
);
assert(
  showArchivedSection({
    retainArchived: true,
    archivedCount: 0,
    showArchived: true,
    hasQuery: false,
    justEnabled: false,
    ready: true,
  }),
  "archived section shows when explicitly expanded",
);
assert(
  !showArchivedSection({
    retainArchived: true,
    archivedCount: 0,
    showArchived: false,
    hasQuery: false,
    justEnabled: false,
    ready: true,
  }),
  "archived section hides when enabled, collapsed, and empty",
);

console.log("retention checks passed");
