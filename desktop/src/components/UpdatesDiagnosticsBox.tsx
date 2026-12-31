import { invoke } from "@tauri-apps/api/core";
import { createTauriAppEssentialsClient } from "@devcentr/app-essentials/tauri";
import type { AppEssentialsBridge, UpdatesDiagnosticsSnapshot } from "@devcentr/app-essentials";
import { mountUpdatesDiagnosticsPanel } from "@devcentr/configui-web/dom";
import { applyUpdate, updateSettings, type UpdateStatus } from "../api";
import { refreshUpdateStatus, triggerUpdateCheck } from "../store";

function mergeUpdate(
  base: UpdatesDiagnosticsSnapshot,
  upd: UpdateStatus | null,
): UpdatesDiagnosticsSnapshot {
  if (!upd) return base;
  return {
    ...base,
    currentVersion: upd.currentVersion || base.currentVersion,
    installChannel: (upd.installChannel || base.installChannel) as UpdatesDiagnosticsSnapshot["installChannel"],
    updatePolicy: (upd.updatePolicy || upd.policy || base.updatePolicy) as UpdatesDiagnosticsSnapshot["updatePolicy"],
    updateStatus: (upd.updateStatus || base.updateStatus) as UpdatesDiagnosticsSnapshot["updateStatus"],
    statusMessage: upd.statusMessage || upd.message || base.statusMessage,
    latestVersion: upd.latestVersion ?? base.latestVersion,
    lastCheckedAt: upd.lastCheckedAt ?? base.lastCheckedAt,
    releaseNotesUrl: upd.releaseNotesUrl ?? upd.notesUrl ?? base.releaseNotesUrl,
    managedCommand: upd.managedCommand ?? base.managedCommand,
    canApply: upd.storeManaged ? false : upd.canApply,
    autoCheckEnabled: upd.storeManaged ? false : (upd.autoCheckEnabled ?? base.autoCheckEnabled),
    storeManaged: upd.storeManaged ?? base.storeManaged,
    storefrontName: upd.storefrontName ?? base.storefrontName,
    watchFeedUrl: upd.watchFeedUrl ?? base.watchFeedUrl,
    packageManagerFeedUrl: upd.packageManagerFeedUrl ?? base.packageManagerFeedUrl,
    wingetPublishedVersion: upd.wingetPublishedVersion ?? base.wingetPublishedVersion,
    watchStatus: upd.watchStatus ?? base.watchStatus,
    lastKnownGoodRepoUrl: upd.lastKnownGoodRepoUrl ?? base.lastKnownGoodRepoUrl,
    cascadeTrace: upd.cascadeTrace ?? base.cascadeTrace,
    probeLogSummary: upd.probeLogSummary ?? base.probeLogSummary,
  };
}

/**
 * Diagnostics (logs, redacted report, debug dump) come from `app-essentials`.
 * Update check, status, auto-check toggle, and installer apply delegate to the
 * single D-engine updater (`/v1/updates`).
 */
export function UpdatesDiagnosticsBox() {
  const base = createTauriAppEssentialsClient(invoke);
  const bridge: AppEssentialsBridge = {
    ...base,
    getSnapshot: async () => {
      const [snap, upd] = await Promise.all([base.getSnapshot(), refreshUpdateStatus()]);
      return mergeUpdate(snap, upd);
    },
    checkForUpdates: async () => {
      const [snap, upd] = await Promise.all([base.getSnapshot(), triggerUpdateCheck(true)]);
      return mergeUpdate(snap, upd);
    },
    installUpdate: async () => {
      const snap = await base.getSnapshot();
      const upd = await applyUpdate();
      return mergeUpdate(snap, upd);
    },
    setAutoCheck: async (enabled) => {
      const [snap] = await Promise.all([
        base.setAutoCheck(enabled),
        updateSettings({ autoCheckUpdates: enabled }).catch(() => null),
      ]);
      const upd = await refreshUpdateStatus();
      return mergeUpdate(snap, upd ? { ...upd, autoCheckEnabled: enabled } : null);
    },
  };
  let dispose: (() => void) | undefined;

  return (
    <div
      class="w-full"
      ref={(el: HTMLDivElement) => {
        dispose?.();
        dispose = mountUpdatesDiagnosticsPanel(el, {
          bridge,
          onOpenExternal: (url) => void invoke("open_url", { url }),
        });
      }}
    />
  );
}
