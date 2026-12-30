export type RetentionMode = "transient" | "stopped" | "archived" | "full";

export interface RetentionSettings {
  retainStopped: boolean;
  retainArchived: boolean;
  autoCheckUpdates?: boolean;
  mode?: RetentionMode;
  settingsPath?: string;
  prunedStopped?: number;
  prunedArchived?: number;
}

export const DEFAULT_RETENTION: RetentionSettings = {
  retainStopped: false,
  retainArchived: false,
  mode: "transient",
};

export function retentionModeOf(s: Pick<RetentionSettings, "retainStopped" | "retainArchived">): RetentionMode {
  if (s.retainStopped && s.retainArchived) return "full";
  if (s.retainStopped) return "stopped";
  if (s.retainArchived) return "archived";
  return "transient";
}

export function retentionModeLabel(mode: RetentionMode): string {
  switch (mode) {
    case "full":
      return "Stopped & archived";
    case "stopped":
      return "Stopped only";
    case "archived":
      return "Archived only";
    case "transient":
    default:
      return "Transient";
  }
}

export function retentionPatchForPreset(preset: "transient" | "stopped" | "full"): {
  retainStopped: boolean;
  retainArchived: boolean;
} {
  switch (preset) {
    case "full":
      return { retainStopped: true, retainArchived: true };
    case "stopped":
      return { retainStopped: true, retainArchived: false };
    case "transient":
    default:
      return { retainStopped: false, retainArchived: false };
  }
}

export function showStoppedSection(opts: {
  retainStopped: boolean;
  stoppedCount: number;
  hasQuery: boolean;
  justEnabled: boolean;
  ready: boolean;
}): boolean {
  if (opts.hasQuery) return opts.stoppedCount > 0;
  if (!opts.ready) return opts.stoppedCount > 0;
  if (!opts.retainStopped) return true;
  return opts.stoppedCount > 0 || opts.justEnabled;
}

export function showArchivedSection(opts: {
  retainArchived: boolean;
  archivedCount: number;
  showArchived: boolean;
  hasQuery: boolean;
  justEnabled: boolean;
  ready: boolean;
}): boolean {
  if (opts.hasQuery) return opts.archivedCount > 0;
  if (!opts.ready) return opts.archivedCount > 0 || opts.showArchived;
  if (!opts.retainArchived) return true;
  return opts.archivedCount > 0 || opts.showArchived || opts.justEnabled;
}
