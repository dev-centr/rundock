// Light and dark are chosen separately. A theme file is one scheme.
// The OS color scheme picks which slot is on screen until the header toggle
// sets a manual override. When the OS theme changes, that override is cleared.
// Keep the boot path in sync with public/theme-boot.js.
import { createSignal } from "solid-js";
import {
  DEFAULT_DARK_ID,
  DEFAULT_LIGHT_ID,
  PRESETS,
  cssSourceVars,
  fmt,
  hslToHex,
  inputCount,
  isHslTriplet,
  inputLabels,
  parseHex,
  parseThemeDocuments,
  presetById,
  recolorPrimary,
  resolveTheme,
  serializeTheme,
  uniqueThemeId,
  withColors,
  type PresetTheme,
  type ThemeDocument,
  type ThemeMode,
  type ThemeTokens,
  TOKEN_CSS,
  TOKEN_KEYS,
} from "@devcentr/theme-engine";

export type { ThemeDocument, ThemeMode, ThemeTokens };
export { serializeTheme, inputLabels };

const KEY = "rundock-theme-settings";
const LEGACY_KEY = "rundock-theme";
const SOURCE_CSS_VARS = Object.values(TOKEN_CSS);

export interface StoredTheme extends ThemeDocument {
  id: string;
}

interface ModeChoice {
  theme: ThemeMode;
  system: ThemeMode;
}

interface Settings {
  v: 2;
  lightId: string;
  darkId: string;
  mode: ModeChoice | null;
  custom: StoredTheme[];
  /** Replacement input colors for a theme that has a recipe. */
  inputs: Record<string, string[]>;
  /** Hand edits of individual tokens, layered on the derived paint. */
  tokenEdits: Record<string, Partial<ThemeTokens>>;
  /** Resolved source custom properties for theme-boot.js. */
  applied: { light: Record<string, string>; dark: Record<string, string> };
}

const media = window.matchMedia("(prefers-color-scheme: dark)");
const systemTheme = (): ThemeMode => (media.matches ? "dark" : "light");

function asMode(value: unknown): ThemeMode | null {
  return value === "light" || value === "dark" ? value : null;
}

function hexes(value: unknown): string[] {
  if (!Array.isArray(value)) return [];
  return value
    .filter((item): item is string => typeof item === "string" && parseHex(item) != null)
    .map((item) => hslToHex(parseHex(item)!));
}

function stripId(theme: StoredTheme | PresetTheme): ThemeDocument {
  const { id: _id, ...doc } = theme;
  return doc;
}

function sanitizeCustom(value: unknown): StoredTheme[] {
  if (!Array.isArray(value)) return [];
  const taken = new Set(PRESETS.map((theme) => theme.id));
  const out: StoredTheme[] = [];
  for (const item of value) {
    if (!item || typeof item !== "object") continue;
    const rec = item as Record<string, unknown>;
    const doc = parseThemeDocuments(JSON.stringify(rec))[0];
    if (!doc) continue;
    let id = typeof rec.id === "string" && rec.id ? rec.id : uniqueThemeId(doc.name, doc.scheme, [...taken]);
    if (taken.has(id)) id = uniqueThemeId(doc.name, doc.scheme, [...taken]);
    taken.add(id);
    out.push({ ...doc, id });
  }
  return out;
}

function sanitizeInputs(value: unknown): Record<string, string[]> {
  if (!value || typeof value !== "object") return {};
  const out: Record<string, string[]> = {};
  for (const [id, colors] of Object.entries(value as Record<string, unknown>)) {
    const parsed = hexes(colors);
    if (parsed.length) out[id] = parsed;
  }
  return out;
}

/** Older pair files become two fixed themes. A saved accent is baked into the tokens. */
function migratePair(rec: Record<string, unknown>, accent: string | undefined, taken: Set<string>): StoredTheme[] {
  const modes = rec.modes as Record<string, unknown> | undefined;
  if (!modes) return [];
  const docs = parseThemeDocuments(JSON.stringify({ rundockTheme: 1, name: rec.name, modes }));
  const out: StoredTheme[] = [];
  for (const doc of docs) {
    const tokens = accent ? recolorPrimary(doc.tokens, accent, doc.scheme) : doc.tokens;
    let id = `${typeof rec.id === "string" ? rec.id : "theme"}-${doc.scheme}`;
    if (taken.has(id)) id = uniqueThemeId(String(rec.name ?? "theme"), doc.scheme, [...taken]);
    taken.add(id);
    out.push({
      ...doc,
      id,
      tokens,
      blurb: typeof rec.blurb === "string" && rec.blurb ? rec.blurb : "Saved on this computer.",
      recipe: undefined,
      authoredColors: undefined,
    });
  }
  return out;
}

function migrateV1(raw: Record<string, unknown>): Settings {
  const accents: Record<string, string> = {};
  if (raw.primary && typeof raw.primary === "object") {
    for (const [id, hex] of Object.entries(raw.primary as Record<string, unknown>)) {
      if (typeof hex === "string" && parseHex(hex)) accents[id] = hslToHex(parseHex(hex)!);
    }
  }
  const taken = new Set(PRESETS.map((theme) => theme.id));
  const custom: StoredTheme[] = [];
  if (Array.isArray(raw.custom)) {
    for (const item of raw.custom) {
      if (!item || typeof item !== "object") continue;
      const rec = item as Record<string, unknown>;
      const id = typeof rec.id === "string" ? rec.id : "";
      custom.push(...migratePair(rec, accents[id], taken));
    }
  }
  const active = typeof raw.activeId === "string" ? raw.activeId : "dusk";
  let lightId = DEFAULT_LIGHT_ID;
  let darkId = DEFAULT_DARK_ID;
  const inputs: Record<string, string[]> = {};
  if (active === "oled") {
    lightId = "paper";
    darkId = "oled";
  } else if (active !== "dusk" && active !== "") {
    const light = custom.find((theme) => theme.id === `${active}-light`);
    const dark = custom.find((theme) => theme.id === `${active}-dark`);
    if (light) lightId = light.id;
    if (dark) darkId = dark.id;
  } else if (accents.dusk) {
    const light = presetById(DEFAULT_LIGHT_ID);
    const dark = presetById(DEFAULT_DARK_ID);
    if (light?.recipe) inputs[light.id] = [light.recipe.colors[0], accents.dusk];
    if (dark?.recipe) inputs[dark.id] = [dark.recipe.colors[0], accents.dusk];
  }
  const modeTheme = asMode((raw.mode as ModeChoice | null)?.theme);
  const modeSystem = asMode((raw.mode as ModeChoice | null)?.system);
  return {
    v: 2,
    lightId,
    darkId,
    mode: modeTheme && modeSystem ? { theme: modeTheme, system: modeSystem } : null,
    custom,
    inputs,
    tokenEdits: {},
    applied: { light: {}, dark: {} },
  };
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
  const blank = (): Settings => ({
    v: 2,
    lightId: DEFAULT_LIGHT_ID,
    darkId: DEFAULT_DARK_ID,
    mode: readLegacyMode(),
    custom: [],
    inputs: {},
    tokenEdits: {},
    applied: { light: {}, dark: {} },
  });
  try {
    const raw = JSON.parse(localStorage.getItem(KEY) ?? "null") as Record<string, unknown> | null;
    if (!raw) return blank();
    if (raw.v === 1) return migrateV1(raw);
    if (raw.v !== 2) return blank();
    const custom = sanitizeCustom(raw.custom);
    const known = new Set([...PRESETS.map((theme) => theme.id), ...custom.map((theme) => theme.id)]);
    const lightId = typeof raw.lightId === "string" && known.has(raw.lightId) ? raw.lightId : DEFAULT_LIGHT_ID;
    const darkId = typeof raw.darkId === "string" && known.has(raw.darkId) ? raw.darkId : DEFAULT_DARK_ID;
    const modeTheme = asMode((raw.mode as ModeChoice | null)?.theme);
    const modeSystem = asMode((raw.mode as ModeChoice | null)?.system);
    return {
      v: 2,
      lightId: byId({ custom, lightId, darkId } as Settings, lightId)?.scheme === "light" ? lightId : DEFAULT_LIGHT_ID,
      darkId: byId({ custom, lightId, darkId } as Settings, darkId)?.scheme === "dark" ? darkId : DEFAULT_DARK_ID,
      mode: modeTheme && modeSystem ? { theme: modeTheme, system: modeSystem } : null,
      custom,
      inputs: sanitizeInputs(raw.inputs),
      tokenEdits: sanitizeTokenEdits(raw.tokenEdits),
      applied: { light: {}, dark: {} },
    };
  } catch {
    return blank();
  }
}

function byId(s: Pick<Settings, "custom">, id: string): StoredTheme | PresetTheme | null {
  return presetById(id) ?? s.custom.find((theme) => theme.id === id) ?? null;
}

function sanitizeTokenEdits(value: unknown): Record<string, Partial<ThemeTokens>> {
  if (!value || typeof value !== "object") return {};
  const out: Record<string, Partial<ThemeTokens>> = {};
  for (const [id, edits] of Object.entries(value as Record<string, unknown>)) {
    if (!edits || typeof edits !== "object") continue;
    const partial: Partial<ThemeTokens> = {};
    for (const [key, raw] of Object.entries(edits as Record<string, unknown>)) {
      if (!(TOKEN_KEYS as readonly string[]).includes(key) || typeof raw !== "string") continue;
      if (isHslTriplet(raw)) partial[key as keyof ThemeTokens] = raw.trim();
    }
    if (Object.keys(partial).length) out[id] = partial;
  }
  return out;
}

function withEdits(tokens: ThemeTokens, edits: Partial<ThemeTokens> | undefined): ThemeTokens {
  return edits ? { ...tokens, ...edits } : tokens;
}

function liveColors(theme: StoredTheme | PresetTheme, inputs: Record<string, string[]>): string[] | undefined {
  const count = inputCount(theme);
  const over = inputs[theme.id];
  if (!count || !over || over.length < count) return undefined;
  return over.slice(0, count);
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

export interface ThemeEntry {
  id: string;
  name: string;
  scheme: ThemeMode;
  blurb: string;
  builtin: boolean;
  inputs: number;
  labels: string[];
}

function toEntry(theme: StoredTheme | PresetTheme, builtin: boolean): ThemeEntry {
  return {
    id: theme.id,
    name: theme.name,
    scheme: theme.scheme,
    blurb: theme.blurb ?? "",
    builtin,
    inputs: inputCount(theme),
    labels: inputLabels(theme),
  };
}

export function themeEntries(): ThemeEntry[] {
  const custom = settings().custom;
  return [...PRESETS.map((theme) => toEntry(theme, true)), ...custom.map((theme) => toEntry(theme, false))];
}

export function lightThemeId(): string {
  return settings().lightId;
}

export function darkThemeId(): string {
  return settings().darkId;
}

export function themeTokens(id: string): ThemeTokens | null {
  const s = settings();
  const themeDoc = byId(s, id);
  if (!themeDoc) return null;
  return withEdits(resolveTheme(themeDoc, liveColors(themeDoc, s.inputs)), s.tokenEdits[id]);
}

export function themeInputColors(id: string): string[] {
  const s = settings();
  const themeDoc = byId(s, id);
  if (!themeDoc || !themeDoc.recipe) return [];
  return liveColors(themeDoc, s.inputs) ?? themeDoc.recipe.colors;
}

export function hasInputOverride(id: string): boolean {
  return Boolean(settings().inputs[id]);
}

export function hasTokenEdits(id: string): boolean {
  return Boolean(settings().tokenEdits[id] && Object.keys(settings().tokenEdits[id]).length);
}

function paint(s: Settings, id: string): ThemeTokens {
  const themeDoc = byId(s, id) ?? presetById(id.endsWith("dark") ? DEFAULT_DARK_ID : DEFAULT_LIGHT_ID)!;
  return withEdits(resolveTheme(themeDoc, liveColors(themeDoc, s.inputs)), s.tokenEdits[id]);
}

function applyAppearance(mode: ThemeMode, tokens: ThemeTokens) {
  const root = document.documentElement;
  root.classList.add("theme-switching");
  root.classList.toggle("dark", mode === "dark");
  root.style.colorScheme = mode;
  const map = cssSourceVars(tokens);
  for (const name of SOURCE_CSS_VARS) root.style.setProperty(name, map[name]);
  // Flush computed styles while transitions are suppressed so all elements switch in one frame.
  void root.offsetHeight;
  requestAnimationFrame(() => root.classList.remove("theme-switching"));
}

function commit(next: Settings) {
  const lightTheme = byId(next, next.lightId);
  const darkTheme = byId(next, next.darkId);
  const lightId = lightTheme?.scheme === "light" ? lightTheme.id : DEFAULT_LIGHT_ID;
  const darkId = darkTheme?.scheme === "dark" ? darkTheme.id : DEFAULT_DARK_ID;
  const stored: Settings = {
    v: 2,
    lightId,
    darkId,
    mode: next.mode,
    custom: next.custom,
    inputs: next.inputs,
    tokenEdits: next.tokenEdits,
    applied: {
      light: cssSourceVars(paint({ ...next, lightId, darkId }, lightId)),
      dark: cssSourceVars(paint({ ...next, lightId, darkId }, darkId)),
    },
  };
  localStorage.setItem(KEY, JSON.stringify(stored));
  localStorage.removeItem(LEGACY_KEY);
  setSettings(stored);
  const mode = currentMode(stored, system());
  applyAppearance(mode, mode === "dark" ? paint(stored, darkId) : paint(stored, lightId));
}

export function toggleTheme() {
  const s = settings();
  const sys = system();
  const next: ThemeMode = currentMode(s, sys) === "dark" ? "light" : "dark";
  commit({ ...s, mode: next === sys ? null : { theme: next, system: sys } });
}

export function selectTheme(id: string): boolean {
  const s = settings();
  const themeDoc = byId(s, id);
  if (!themeDoc) return false;
  if (themeDoc.scheme === "light") commit({ ...s, lightId: id });
  else commit({ ...s, darkId: id });
  return true;
}

export function setThemeColors(id: string, colors: string[]): boolean {
  const s = settings();
  const themeDoc = byId(s, id);
  if (!themeDoc || !themeDoc.recipe) return false;
  const need = inputCount(themeDoc);
  const parsed = colors.slice(0, need).map((color) => parseHex(color));
  if (parsed.length < need || parsed.some((color) => !color)) return false;
  const hexesNext = parsed.map((color) => hslToHex(color!));
  const authored = (themeDoc.authoredColors ?? themeDoc.recipe.colors).map((color) => color.toLowerCase());
  const matches = hexesNext.every((color, index) => color.toLowerCase() === authored[index]);
  const inputs = { ...s.inputs };
  const tokenEdits = { ...s.tokenEdits };
  delete tokenEdits[id];
  if (matches) delete inputs[id];
  else inputs[id] = hexesNext;
  commit({ ...s, inputs, tokenEdits });
  return true;
}

export function setTokenValue(id: string, key: keyof ThemeTokens, value: string): boolean {
  const s = settings();
  const themeDoc = byId(s, id);
  if (!themeDoc) return false;
  const parsed = parseHex(value);
  const triplet = parsed ? fmt(parsed) : isHslTriplet(value) ? value.trim() : null;
  if (!triplet) return false;
  const base = resolveTheme(themeDoc, liveColors(themeDoc, s.inputs));
  const edits = { ...(s.tokenEdits[id] ?? {}) };
  if (base[key] === triplet) delete edits[key];
  else edits[key] = triplet;
  const tokenEdits = { ...s.tokenEdits };
  if (Object.keys(edits).length) tokenEdits[id] = edits;
  else delete tokenEdits[id];
  commit({ ...s, tokenEdits });
  return true;
}

export function resetTheme(id: string) {
  const s = settings();
  const inputs = { ...s.inputs };
  const tokenEdits = { ...s.tokenEdits };
  delete inputs[id];
  delete tokenEdits[id];
  commit({ ...s, inputs, tokenEdits });
}

export function clearThemeColors(id: string) {
  resetTheme(id);
}

function displayName(name: string, scheme: ThemeMode): string {
  const trimmed = name.trim().slice(0, 80) || "Custom";
  const clash = PRESETS.some((theme) => theme.scheme === scheme && theme.name.toLowerCase() === trimmed.toLowerCase());
  return clash ? `${trimmed} custom`.slice(0, 80) : trimmed;
}

export function saveCustomTheme(doc: ThemeDocument): string {
  const s = settings();
  const name = displayName(doc.name, doc.scheme);
  const existing = s.custom.find((theme) => theme.scheme === doc.scheme && theme.name.toLowerCase() === name.toLowerCase());
  const taken = [...PRESETS.map((theme) => theme.id), ...s.custom.map((theme) => theme.id)];
  const id = existing?.id ?? uniqueThemeId(name, doc.scheme, taken);
  const stored: StoredTheme = { ...doc, id, name, blurb: doc.blurb || "Saved on this computer." };
  const custom = existing ? s.custom.map((theme) => (theme.id === id ? stored : theme)) : [...s.custom, stored];
  const inputs = { ...s.inputs };
  const tokenEdits = { ...s.tokenEdits };
  delete inputs[id];
  delete tokenEdits[id];
  commit({
    ...s,
    custom,
    inputs,
    tokenEdits,
    lightId: doc.scheme === "light" ? id : s.lightId,
    darkId: doc.scheme === "dark" ? id : s.darkId,
  });
  return id;
}

export function deleteCustomTheme(id: string) {
  const s = settings();
  if (!s.custom.some((theme) => theme.id === id)) return;
  const inputs = { ...s.inputs };
  const tokenEdits = { ...s.tokenEdits };
  delete inputs[id];
  delete tokenEdits[id];
  commit({
    ...s,
    custom: s.custom.filter((theme) => theme.id !== id),
    inputs,
    tokenEdits,
    lightId: s.lightId === id ? DEFAULT_LIGHT_ID : s.lightId,
    darkId: s.darkId === id ? DEFAULT_DARK_ID : s.darkId,
  });
}

export function importThemeText(text: string): string[] {
  const docs = parseThemeDocuments(text);
  if (!docs.length) throw new Error("That file is not a theme.");
  return docs.map((doc) => saveCustomTheme(doc));
}

export function documentFor(id: string): ThemeDocument {
  const s = settings();
  const themeDoc = byId(s, id);
  if (!themeDoc) throw new Error("That theme is not on this computer.");
  const colors = liveColors(themeDoc, s.inputs);
  let doc = stripId(themeDoc);
  if (themeDoc.recipe && colors) {
    const authored = (themeDoc.authoredColors ?? themeDoc.recipe.colors).map((color) => color.toLowerCase());
    if (colors.some((color, index) => color.toLowerCase() !== authored[index])) doc = withColors(doc, colors);
  }
  const edits = s.tokenEdits[id];
  if (edits) doc = { ...doc, tokens: { ...doc.tokens, ...edits } };
  return doc;
}

export function discussionBody(doc: ThemeDocument): string {
  const half = doc.scheme === "dark" ? "dark" : "light";
  return [
    `Rundock theme **${doc.name}** (${half}).`,
    "",
    "The block below is one theme file. It is a single scheme.",
    "Light and dark are chosen separately. In the Rundock desktop app, open Themes and choose Import.",
    "",
    "```json5",
    serializeTheme(doc),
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
