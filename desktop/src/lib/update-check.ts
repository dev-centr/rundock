import type { ToastPayload } from "../api";

export const UPDATE_POLL_INTERVAL_MS = 30 * 60 * 1000;
export const UPDATE_REVEAL_COOLDOWN_MS = 5 * 60 * 1000;
export const UPDATE_TOAST_TARGET = "__update__";

export function shouldRunUpdateCheck(lastCheckedAtMs: number, nowMs: number, minIntervalMs: number): boolean {
  if (lastCheckedAtMs <= 0) return true;
  return nowMs - lastCheckedAtMs >= minIntervalMs;
}

export function shouldNotifyUpdateToast(
  status: { updateAvailable?: boolean; latestVersion?: string | null } | null | undefined,
  lastNotifiedVersion: string | null,
): boolean {
  if (!status?.updateAvailable) return false;
  const ver = (status.latestVersion ?? "").trim();
  if (!ver) return false;
  return ver !== lastNotifiedVersion;
}

export function buildUpdateToastPayload(status: {
  latestVersion?: string | null;
  canApply?: boolean;
  message: string;
}): ToastPayload {
  const ver = (status.latestVersion ?? "").trim() || "new";
  return {
    id: `update:${ver}`,
    title: `Rundock ${ver} is available`,
    body: status.canApply ? "Click to review and install the update" : status.message,
    cardKey: UPDATE_TOAST_TARGET,
    badge: "Update",
  };
}
