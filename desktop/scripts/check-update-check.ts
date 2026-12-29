import {
  UPDATE_POLL_INTERVAL_MS,
  UPDATE_REVEAL_COOLDOWN_MS,
  UPDATE_TOAST_TARGET,
  buildUpdateToastPayload,
  shouldNotifyUpdateToast,
  shouldRunUpdateCheck,
} from "../src/lib/update-check.ts";

function assert(cond: unknown, msg: string): asserts cond {
  if (!cond) throw new Error(msg);
}

assert(UPDATE_POLL_INTERVAL_MS === 30 * 60 * 1000, "poll interval should be 30 minutes");
assert(UPDATE_REVEAL_COOLDOWN_MS === 5 * 60 * 1000, "reveal cooldown should be 5 minutes");

// shouldRunUpdateCheck
assert(shouldRunUpdateCheck(0, 1000, UPDATE_REVEAL_COOLDOWN_MS), "initial check always runs");
assert(!shouldRunUpdateCheck(1000, 1000 + UPDATE_REVEAL_COOLDOWN_MS - 1, UPDATE_REVEAL_COOLDOWN_MS), "skips inside cooldown");
assert(shouldRunUpdateCheck(1000, 1000 + UPDATE_REVEAL_COOLDOWN_MS, UPDATE_REVEAL_COOLDOWN_MS), "runs at cooldown boundary");

// shouldNotifyUpdateToast
assert(!shouldNotifyUpdateToast(null, null), "null status does not notify");
assert(!shouldNotifyUpdateToast({ updateAvailable: false, latestVersion: "0.1.32" }, null), "up-to-date does not notify");
assert(!shouldNotifyUpdateToast({ updateAvailable: true, latestVersion: "" }, null), "missing version does not notify");
assert(shouldNotifyUpdateToast({ updateAvailable: true, latestVersion: "0.1.32" }, null), "new version notifies");
assert(!shouldNotifyUpdateToast({ updateAvailable: true, latestVersion: "0.1.32" }, "0.1.32"), "same version does not re-notify");
assert(shouldNotifyUpdateToast({ updateAvailable: true, latestVersion: "0.1.33" }, "0.1.32"), "newer version notifies again");

// buildUpdateToastPayload
const pApply = buildUpdateToastPayload({ latestVersion: "0.1.32", canApply: true, message: "Update 0.1.32 is available." });
assert(pApply.id === "update:0.1.32", "toast id matches version");
assert(pApply.title === "Rundock 0.1.32 is available", "toast title matches version");
assert(pApply.body === "Click to review and install the update", "canApply toast body");
assert(pApply.cardKey === UPDATE_TOAST_TARGET, "toast targets update banner");
assert(pApply.badge === "Update", "toast badge");

const pManual = buildUpdateToastPayload({ latestVersion: "0.1.32", canApply: false, message: "Upgrade via winget." });
assert(pManual.body === "Upgrade via winget.", "non-direct toast uses status message");

console.log("update-check checks passed");
