import { createSignal } from "solid-js";
import { invoke } from "@tauri-apps/api/core";
import {
  SOURCE_CSS_VARS,
  createThemeStore,
  formatThemeDiscussionBody,
  inputLabels,
  serializeTheme,
  type ThemeDocument,
  type ThemeEntry,
  type ThemeMode,
  type ThemeTokens,
} from "@devcentr/theme-engine";

export type { ThemeDocument, ThemeEntry, ThemeMode, ThemeTokens };
export { serializeTheme, inputLabels };

const store = createThemeStore({
  storageKey: "rundock-theme-settings",
  legacyKey: "rundock-theme",
  enableV1Migration: true,
});
const [version, setVersion] = createSignal(0);

let freezeTimer: number | undefined;
let freezeRaf1 = 0;
let freezeRaf2 = 0;

function freezeThemeTransitions(): void {
  if (typeof document === "undefined") return;
  const root = document.documentElement;
  root.classList.add("theme-switching");
  window.clearTimeout(freezeTimer);
  if (freezeRaf1) window.cancelAnimationFrame(freezeRaf1);
  if (freezeRaf2) window.cancelAnimationFrame(freezeRaf2);
  // Hold transitions off across two animation frames so every surface flips simultaneously.
  freezeRaf1 = window.requestAnimationFrame(() => {
    freezeRaf2 = window.requestAnimationFrame(() => {
      root.classList.remove("theme-switching");
      freezeRaf1 = 0;
      freezeRaf2 = 0;
    });
  });
  freezeTimer = window.setTimeout(() => {
    root.classList.remove("theme-switching");
  }, 120);
}

function isToastView(): boolean {
  if (typeof window === "undefined") return false;
  return new URLSearchParams(window.location.search).get("view") === "toast";
}

function syncNativeWindowBg(): void {
  if (typeof document === "undefined") return;
  const root = document.documentElement;
  if (isToastView() || root.classList.contains("toast-window")) {
    root.style.backgroundColor = "transparent";
    return;
  }
  root.style.backgroundColor = "";
  if (!("__TAURI_INTERNALS__" in window)) return;
  const raw = window.getComputedStyle(root).backgroundColor;
  const m = raw.match(/rgba?\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)/);
  if (!m) return;
  const r = Number(m[1]);
  const g = Number(m[2]);
  const b = Number(m[3]);
  void invoke("set_window_bg", { r, g, b }).catch(() => {});
}

store.subscribe(() => {
  freezeThemeTransitions();
  setVersion((n) => n + 1);
  syncNativeWindowBg();
});

export function themeVersion(): number {
  return version();
}
export function theme(): ThemeMode {
  version();
  return store.theme();
}
export function isOverridden(): boolean {
  version();
  return store.isOverridden();
}
export function themeEntries(): ThemeEntry[] {
  version();
  return store.themeEntries();
}
export function lightThemeId(): string {
  version();
  return store.lightThemeId();
}
export function darkThemeId(): string {
  version();
  return store.darkThemeId();
}
export function themeTokens(id: string): ThemeTokens | null {
  version();
  return store.themeTokens(id);
}
export function themeInputColors(id: string): string[] {
  version();
  return store.themeInputColors(id);
}
export function hasInputOverride(id: string): boolean {
  version();
  return store.hasInputOverride(id);
}
export function hasTokenEdits(id: string): boolean {
  version();
  return store.hasTokenEdits(id);
}

export const toggleTheme = () => {
  freezeThemeTransitions();
  store.toggleTheme();
};
export const selectTheme = (id: string) => {
  freezeThemeTransitions();
  store.selectTheme(id);
};
export const setThemeColors = (id: string, colors: string[]) => {
  freezeThemeTransitions();
  store.setThemeColors(id, colors);
};
export const setTokenValue = (id: string, key: keyof ThemeTokens, value: string) => {
  freezeThemeTransitions();
  store.setTokenValue(id, key, value);
};
export const resetTheme = (id: string) => {
  freezeThemeTransitions();
  store.resetTheme(id);
};
export const clearThemeColors = (id: string) => {
  freezeThemeTransitions();
  store.clearThemeColors(id);
};
export const saveCustomTheme = (doc: ThemeDocument) => {
  freezeThemeTransitions();
  return store.saveCustomTheme(doc);
};
export const deleteCustomTheme = (id: string) => store.deleteCustomTheme(id);
export const importThemeText = (text: string) => {
  freezeThemeTransitions();
  return store.importThemeText(text);
};
export const documentFor = (id: string) => store.documentFor(id);
export const discussionBody = (doc: ThemeDocument) => formatThemeDiscussionBody("Rundock desktop app", doc);
export const initTheme = () => {
  store.init();
  syncNativeWindowBg();
};

/** Re-read saved theme settings without writing back, so secondary windows stay synced. */
export function syncThemeFromStorage(): void {
  if (typeof window === "undefined" || typeof document === "undefined") return;
  const system: ThemeMode = window.matchMedia("(prefers-color-scheme: dark)").matches ? "dark" : "light";
  let mode: ThemeMode = system;
  let applied: Record<string, string> | null = null;
  try {
    const raw = window.localStorage.getItem("rundock-theme-settings");
    const saved = raw ? JSON.parse(raw) : null;
    if (saved && (saved.v === 1 || saved.v === 2)) {
      const choice = saved.mode;
      if (choice && choice.system === system && (choice.theme === "light" || choice.theme === "dark")) {
        mode = choice.theme;
      }
      if (saved.applied && saved.applied[mode]) {
        applied = saved.applied[mode];
      }
    }
  } catch {
    // ignore storage errors
  }
  const root = document.documentElement;
  root.classList.toggle("dark", mode === "dark");
  root.style.colorScheme = mode;
  if (applied) {
    for (const name of SOURCE_CSS_VARS) {
      const val = applied[name];
      if (typeof val === "string") root.style.setProperty(name, val);
    }
  }
  setVersion((n) => n + 1);
  syncNativeWindowBg();
}
