// Named themes, each with a light half and a dark half. The OS color scheme
// picks the half until the header toggle sets a manual override. When the OS
// theme changes, that override is cleared. There is no "System" option.
// Keep the boot path in sync with public/theme-boot.js.
import { createSignal } from "solid-js";
import { hslToHex, parseHex, parseHsl } from "./color";
import { recolorPrimary } from "./theme-generate";
import {
  BUILTIN_PACKS,
  DUSK_PACK,
  SOURCE_CSS_VARS,
  type ThemeFile,
  type ThemeMode,
  type ThemePack,
  type ThemeTokens,
  cssSourceVars,
  parseThemeDocument,
  serializeTheme,
  uniqueThemeId,
} from "./theme-packs";

export type { ThemeFile, ThemeMode, ThemePack };
export { serializeTheme };

const KEY = "rundock-theme-settings";
const LEGACY_KEY = "rundock-theme";

interface ModeChoice {
  theme: ThemeMode;
  system: ThemeMode;
}

interface Settings {
  v: 1;
  activeId: string;
  mode: ModeChoice | null;
  custom: ThemePack[];
  primary: Record<string, string>;
  /** Resolved source custom properties for theme-boot.js. Null means the Dusk CSS owns the paint. */
  applied: { light: Record<string, string>; dark: Record<string, string> } | null;
}

const media = window.matchMedia("(prefers-color-scheme: dark)");
const systemTheme = (): ThemeMode => (media.matches ? "dark" : "light");

function packById(custom: ThemePack[], id: string): ThemePack | null {
  return BUILTIN_PACKS.find((p) => p.id === id) ?? custom.find((p) => p.id === id) ?? null;
}

function asMode(value: unknown): ThemeMode | null {
  return value === "light" || value === "dark" ? value : null;
}

function sanitizeCustom(value: unknown): ThemePack[] {
  if (!Array.isArray(value)) return [];
  const out: ThemePack[] = [];
  const taken = new Set(BUILTIN_PACKS.map((p) => p.id));
  for (const item of value) {
    if (!item || typeof item !== "object") continue;
    const rec = item as Record<string, unknown>;
    try {
      const file = parseThemeDocument(
        JSON.stringify({ rundockTheme: 1, name: rec.name, modes: rec.modes }),
      );
      const id = typeof rec.id === "string" && rec.id && !taken.has(rec.id) ? rec.id : uniqueThemeId(file.name, taken);
      if (taken.has(id)) continue;
      taken.add(id);
      out.push({
        id,
        name: file.name,
        blurb: typeof rec.blurb === "string" && rec.blurb ? rec.blurb : "Saved on this computer.",
        builtin: false,
        modes: file.modes,
      });
    } catch {
      /* drop a damaged saved theme */
    }
  }
  return out;
}

function sanitizePrimary(value: unknown): Record<string, string> {
  if (!value || typeof value !== "object") return {};
  const out: Record<string, string> = {};
  for (const [id, hex] of Object.entries(value as Record<string, unknown>)) {
    if (typeof hex !== "string") continue;
    const parsed = parseHex(hex);
    if (parsed) out[id] = hslToHex(parsed);
  }
  return out;
}

function readLegacyMode(): ModeChoice | null {
  try {
    const saved = JSON.parse(localStorage.getItem(LEGACY_KEY) ?? "null") as { theme?: unknown; system?: unknown } | null;
    const theme = asMode(saved?.theme);
    const system = asMode(saved?.system);
    if (theme && system) return { theme, system };
  } catch {
    /* ignore */
  }
  return null;
}

function load(): Settings {
  const blank: Settings = { v: 1, activeId: "dusk", mode: null, custom: [], primary: {}, applied: null };
  try {
    const raw = JSON.parse(localStorage.getItem(KEY) ?? "null") as Record<string, unknown> | null;
    if (raw && raw.v === 1) {
      const custom = sanitizeCustom(raw.custom);
      const active = packById(custom, typeof raw.activeId === "string" ? raw.activeId : "")?.id ?? "dusk";
      const modeTheme = asMode((raw.mode as ModeChoice | null)?.theme);
      const modeSystem = asMode((raw.mode as ModeChoice | null)?.system);
      return {
        v: 1,
        activeId: active,
        mode: modeTheme && modeSystem ? { theme: modeTheme, system: modeSystem } : null,
        custom,
        primary: sanitizePrimary(raw.primary),
        applied: null,
      };
    }
  } catch {
    /* fall through */
  }
  blank.mode = readLegacyMode();
  return blank;
}

const [system, setSystem] = createSignal<ThemeMode>(systemTheme());
const [settings, setSettings] = createSignal<Settings>(load());

function currentMode(s: Settings = settings(), sys: ThemeMode = system()): ThemeMode {
  if (s.mode && s.mode.system === sys) return s.mode.theme;
  return sys;
}

export const theme = (): ThemeMode => currentMode();
export const isOverridden = () => {
  const choice = settings().mode;
  return choice !== null && choice.system === system();
};

export function themePacks(): ThemePack[] {
  return [...BUILTIN_PACKS, ...settings().custom];
}

export function activeThemeId(): string {
  return packById(settings().custom, settings().activeId)?.id ?? "dusk";
}

export function activeTheme(): ThemePack {
  return packById(settings().custom, settings().activeId) ?? DUSK_PACK;
}

export function hasPrimaryOverride(): boolean {
  return Boolean(settings().primary[activeThemeId()]);
}

export function activePrimaryHex(): string {
  const s = settings();
  const id = packById(s.custom, s.activeId)?.id ?? "dusk";
  const over = s.primary[id];
  if (over) return over;
  const pack = packById(s.custom, id) ?? DUSK_PACK;
  return hslToHex(parseHsl(pack.modes[currentMode(s)].copper));
}

function modesFor(pack: ThemePack, hex: string | undefined): { light: ThemeTokens; dark: ThemeTokens } {
  if (!hex) return pack.modes;
  return {
    light: recolorPrimary(pack.modes.light, hex, "light"),
    dark: recolorPrimary(pack.modes.dark, hex, "dark"),
  };
}

function applyAppearance(mode: ThemeMode, tokens: ThemeTokens | null) {
  const root = document.documentElement;
  root.classList.toggle("dark", mode === "dark");
  root.style.colorScheme = mode;
  const map = tokens ? cssSourceVars(tokens) : null;
  for (const name of SOURCE_CSS_VARS) {
    if (map?.[name]) root.style.setProperty(name, map[name]);
    else root.style.removeProperty(name);
  }
}

function commit(next: Settings) {
  const pack = packById(next.custom, next.activeId) ?? DUSK_PACK;
  const hex = next.primary[pack.id];
  const modes = modesFor(pack, hex);
  const plainDusk = pack.id === "dusk" && !hex;
  const stored: Settings = {
    v: 1,
    activeId: pack.id,
    mode: next.mode,
    custom: next.custom,
    primary: next.primary,
    applied: plainDusk ? null : { light: cssSourceVars(modes.light), dark: cssSourceVars(modes.dark) },
  };
  localStorage.setItem(KEY, JSON.stringify(stored));
  localStorage.removeItem(LEGACY_KEY);
  setSettings(stored);
  const mode = currentMode(stored, system());
  applyAppearance(mode, plainDusk ? null : modes[mode]);
}

export function toggleTheme() {
  const s = settings();
  const sys = system();
  const next: ThemeMode = currentMode(s, sys) === "dark" ? "light" : "dark";
  commit({ ...s, mode: next === sys ? null : { theme: next, system: sys } });
}

export function selectTheme(id: string): boolean {
  const s = settings();
  if (!packById(s.custom, id)) return false;
  commit({ ...s, activeId: id });
  return true;
}

export function setPrimary(hex: string): boolean {
  const parsed = parseHex(hex);
  if (!parsed) return false;
  const s = settings();
  const id = packById(s.custom, s.activeId)?.id ?? "dusk";
  commit({ ...s, primary: { ...s.primary, [id]: hslToHex(parsed) } });
  return true;
}

export function clearPrimary() {
  const s = settings();
  const id = packById(s.custom, s.activeId)?.id ?? "dusk";
  const primary = { ...s.primary };
  delete primary[id];
  commit({ ...s, primary });
}

function displayName(name: string): string {
  const trimmed = name.trim().slice(0, 80);
  if (!trimmed) return "Custom";
  if (BUILTIN_PACKS.some((p) => p.name.toLowerCase() === trimmed.toLowerCase())) return `${trimmed} custom`;
  return trimmed;
}

export function saveCustomTheme(file: ThemeFile): string {
  const s = settings();
  const name = displayName(file.name);
  const existing = s.custom.find((p) => p.name.toLowerCase() === name.toLowerCase());
  const taken = new Set([...BUILTIN_PACKS.map((p) => p.id), ...s.custom.map((p) => p.id)]);
  const id = existing?.id ?? uniqueThemeId(name, taken);
  const pack: ThemePack = {
    id,
    name,
    blurb: "Saved on this computer.",
    builtin: false,
    modes: file.modes,
  };
  const custom = existing ? s.custom.map((p) => (p.id === id ? pack : p)) : [...s.custom, pack];
  const primary = { ...s.primary };
  delete primary[id];
  commit({ ...s, custom, activeId: id, primary });
  return id;
}

export function deleteCustomTheme(id: string) {
  const s = settings();
  const custom = s.custom.filter((p) => p.id !== id);
  if (custom.length === s.custom.length) return;
  const primary = { ...s.primary };
  delete primary[id];
  commit({
    ...s,
    custom,
    primary,
    activeId: s.activeId === id ? "dusk" : s.activeId,
  });
}

export function importThemeText(text: string): string {
  return saveCustomTheme(parseThemeDocument(text));
}

export function documentFor(id: string): ThemeFile {
  const s = settings();
  const pack = packById(s.custom, id);
  if (!pack) throw new Error("That theme is not on this computer.");
  return { rundockTheme: 1, name: pack.name, modes: modesFor(pack, s.primary[id]) };
}

export function discussionBody(file: ThemeFile): string {
  return [
    `Rundock theme **${file.name}**.`,
    "",
    "The block below is one theme file. It holds the light half and the dark half.",
    "In the Rundock desktop app, open Themes and choose Import.",
    "",
    "```json5",
    serializeTheme(file),
    "```",
    "",
  ].join("\n");
}

let started = false;
export function initTheme() {
  commit(settings());
  if (started) return;
  started = true;
  media.addEventListener("change", () => {
    setSystem(systemTheme());
    commit({ ...settings(), mode: null });
  });
}
