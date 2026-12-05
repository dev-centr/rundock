import { contrastRatio, isHslTriplet, parseHsl } from "./color";

export type ThemeMode = "light" | "dark";

export const TOKEN_KEYS = [
  "surface0",
  "surface1",
  "surface2",
  "surface3",
  "borderSubtle",
  "borderStrong",
  "toolbar1",
  "toolbar1Border",
  "toolbar2",
  "toolbar2Border",
  "toolbar2Accent",
  "toolbar3",
  "toolbar3Border",
  "toolbar3Accent",
  "textPrimary",
  "textMuted",
  "copper",
  "copperInk",
  "link",
  "linkHover",
  "shadowColor",
  "statusRunning",
  "statusPaused",
  "statusStopped",
  "statusPush",
  "statusError",
  "kindServer",
  "kindFolder",
  "kindGui",
  "kindRun",
  "terminal",
  "terminalForeground",
  "terminalMuted",
  "destructiveForeground",
] as const;

export type TokenKey = (typeof TOKEN_KEYS)[number];
export type ThemeTokens = Record<TokenKey, string>;

/** Source custom properties. Aliases in app.css (`--background`, `--primary`, …) follow these. */
export const TOKEN_CSS: Record<TokenKey, string> = {
  surface0: "--surface-0",
  surface1: "--surface-1",
  surface2: "--surface-2",
  surface3: "--surface-3",
  borderSubtle: "--border-subtle",
  borderStrong: "--border-strong",
  toolbar1: "--toolbar-1",
  toolbar1Border: "--toolbar-1-border",
  toolbar2: "--toolbar-2",
  toolbar2Border: "--toolbar-2-border",
  toolbar2Accent: "--toolbar-2-accent",
  toolbar3: "--toolbar-3",
  toolbar3Border: "--toolbar-3-border",
  toolbar3Accent: "--toolbar-3-accent",
  textPrimary: "--text-primary",
  textMuted: "--text-muted",
  copper: "--copper",
  copperInk: "--copper-ink",
  link: "--link",
  linkHover: "--link-hover",
  shadowColor: "--shadow-color",
  statusRunning: "--status-running",
  statusPaused: "--status-paused",
  statusStopped: "--status-stopped",
  statusPush: "--status-push",
  statusError: "--status-error",
  kindServer: "--kind-server",
  kindFolder: "--kind-folder",
  kindGui: "--kind-gui",
  kindRun: "--kind-run",
  terminal: "--terminal",
  terminalForeground: "--terminal-foreground",
  terminalMuted: "--terminal-muted",
  destructiveForeground: "--destructive-foreground",
};

export const SOURCE_CSS_VARS = TOKEN_KEYS.map((key) => TOKEN_CSS[key]);

export interface ThemeFile {
  rundockTheme: 1;
  name: string;
  modes: { light: ThemeTokens; dark: ThemeTokens };
}

export interface ThemePack {
  id: string;
  name: string;
  blurb: string;
  builtin: boolean;
  modes: { light: ThemeTokens; dark: ThemeTokens };
}

/** Dusk light, copied from the :root block in app.css. */
const DUSK_LIGHT: ThemeTokens = {
  surface0: "40 33% 95%",
  surface1: "40 40% 98.5%",
  surface2: "38 24% 91%",
  surface3: "36 20% 86%",
  borderSubtle: "35 18% 84%",
  borderStrong: "32 12% 54%",
  toolbar1: "36 25% 89.5%",
  toolbar1Border: "33 18% 79%",
  toolbar2: "165 21% 90.5%",
  toolbar2Border: "165 18% 78%",
  toolbar2Accent: "168 55% 24%",
  toolbar3: "214 25% 91.5%",
  toolbar3Border: "214 20% 80%",
  toolbar3Accent: "212 44% 32%",
  textPrimary: "28 18% 14%",
  textMuted: "30 10% 36%",
  copper: "18 62% 38%",
  copperInk: "40 40% 98.5%",
  link: "16 62% 33%",
  linkHover: "14 64% 26%",
  shadowColor: "28 30% 20%",
  statusRunning: "168 62% 24%",
  statusPaused: "212 40% 36%",
  statusStopped: "30 8% 38%",
  statusPush: "34 92% 28%",
  statusError: "4 64% 39%",
  kindServer: "18 62% 38%",
  kindFolder: "168 45% 26%",
  kindGui: "336 38% 40%",
  kindRun: "72 38% 27%",
  terminal: "38 24% 91%",
  terminalForeground: "28 18% 14%",
  terminalMuted: "30 10% 36%",
  destructiveForeground: "40 40% 98.5%",
};

/** Dusk dark, copied from the .dark block in app.css. */
const DUSK_DARK: ThemeTokens = {
  surface0: "25 12% 8%",
  surface1: "26 11% 11.5%",
  surface2: "26 10% 16%",
  surface3: "27 9% 20%",
  borderSubtle: "27 9% 21%",
  borderStrong: "28 8% 44%",
  toolbar1: "26 12% 14.5%",
  toolbar1Border: "27 10% 24%",
  toolbar2: "168 15% 13.5%",
  toolbar2Border: "168 16% 24%",
  toolbar2Accent: "163 48% 64%",
  toolbar3: "214 16% 14%",
  toolbar3Border: "214 16% 25%",
  toolbar3Accent: "210 54% 74%",
  textPrimary: "38 25% 90%",
  textMuted: "34 10% 66%",
  copper: "22 72% 60%",
  copperInk: "25 30% 9%",
  link: "24 82% 70%",
  linkHover: "26 90% 80%",
  shadowColor: "20 40% 2%",
  statusRunning: "163 48% 58%",
  statusPaused: "210 52% 74%",
  statusStopped: "34 8% 64%",
  statusPush: "40 88% 60%",
  statusError: "6 78% 70%",
  kindServer: "22 72% 62%",
  kindFolder: "163 40% 58%",
  kindGui: "336 48% 74%",
  kindRun: "72 36% 62%",
  terminal: "24 14% 6%",
  terminalForeground: "38 25% 86%",
  terminalMuted: "34 10% 58%",
  destructiveForeground: "25 30% 9%",
};

/**
 * OLED grayscale. Dark is true black with lifted panels, in the spirit of the
 * shadcn zinc default without the blue cast. Light is the white complement.
 * Status hues stay so running and failed still read as those states.
 */
const OLED_LIGHT: ThemeTokens = {
  surface0: "0 0% 100%",
  surface1: "0 0% 100%",
  surface2: "0 0% 96%",
  surface3: "0 0% 92%",
  borderSubtle: "0 0% 90%",
  borderStrong: "0 0% 45%",
  toolbar1: "0 0% 96%",
  toolbar1Border: "0 0% 88%",
  toolbar2: "0 0% 95%",
  toolbar2Border: "0 0% 86%",
  toolbar2Accent: "0 0% 22%",
  toolbar3: "0 0% 95%",
  toolbar3Border: "0 0% 86%",
  toolbar3Accent: "0 0% 22%",
  textPrimary: "0 0% 9%",
  textMuted: "0 0% 32%",
  copper: "0 0% 9%",
  copperInk: "0 0% 98%",
  link: "0 0% 24%",
  linkHover: "0 0% 12%",
  shadowColor: "0 0% 20%",
  statusRunning: "164 62% 24%",
  statusPaused: "220 9% 36%",
  statusStopped: "0 0% 36%",
  statusPush: "36 90% 28%",
  statusError: "2 72% 40%",
  kindServer: "0 0% 18%",
  kindFolder: "0 0% 28%",
  kindGui: "0 0% 32%",
  kindRun: "0 0% 24%",
  terminal: "0 0% 96%",
  terminalForeground: "0 0% 9%",
  terminalMuted: "0 0% 32%",
  destructiveForeground: "0 0% 98%",
};

const OLED_DARK: ThemeTokens = {
  surface0: "0 0% 0%",
  surface1: "0 0% 6.5%",
  surface2: "0 0% 10%",
  surface3: "0 0% 14%",
  borderSubtle: "0 0% 16%",
  borderStrong: "0 0% 46%",
  toolbar1: "0 0% 8%",
  toolbar1Border: "0 0% 18%",
  toolbar2: "0 0% 8%",
  toolbar2Border: "0 0% 18%",
  toolbar2Accent: "0 0% 82%",
  toolbar3: "0 0% 8%",
  toolbar3Border: "0 0% 18%",
  toolbar3Accent: "0 0% 80%",
  textPrimary: "0 0% 98%",
  textMuted: "0 0% 68%",
  copper: "0 0% 98%",
  copperInk: "0 0% 7%",
  link: "0 0% 90%",
  linkHover: "0 0% 100%",
  shadowColor: "0 0% 0%",
  statusRunning: "152 42% 64%",
  statusPaused: "220 12% 76%",
  statusStopped: "0 0% 68%",
  statusPush: "38 72% 64%",
  statusError: "2 74% 72%",
  kindServer: "0 0% 90%",
  kindFolder: "0 0% 74%",
  kindGui: "0 0% 80%",
  kindRun: "0 0% 70%",
  terminal: "0 0% 0%",
  terminalForeground: "0 0% 92%",
  terminalMuted: "0 0% 64%",
  destructiveForeground: "0 0% 8%",
};

export const BUILTIN_PACKS: ThemePack[] = [
  {
    id: "dusk",
    name: "Dusk",
    blurb: "Warm parchment and walnut, with a copper accent.",
    builtin: true,
    modes: { light: DUSK_LIGHT, dark: DUSK_DARK },
  },
  {
    id: "oled",
    name: "OLED",
    blurb: "Black and white, in the spirit of the shadcn default. Status colors stay so a failure still reads as one.",
    builtin: true,
    modes: { light: OLED_LIGHT, dark: OLED_DARK },
  },
];

export const DUSK_PACK = BUILTIN_PACKS[0];

export function cssSourceVars(tokens: ThemeTokens): Record<string, string> {
  const out: Record<string, string> = {};
  for (const key of TOKEN_KEYS) out[TOKEN_CSS[key]] = tokens[key];
  return out;
}

/** Inline custom properties for a nested preview. Aliases are triplets, not var() references. */
export function previewVars(tokens: ThemeTokens): Record<string, string> {
  return {
    ...cssSourceVars(tokens),
    "--background": tokens.surface0,
    "--foreground": tokens.textPrimary,
    "--card": tokens.surface1,
    "--card-foreground": tokens.textPrimary,
    "--popover": tokens.surface1,
    "--popover-foreground": tokens.textPrimary,
    "--primary": tokens.copper,
    "--primary-foreground": tokens.copperInk,
    "--secondary": tokens.surface2,
    "--secondary-foreground": tokens.textPrimary,
    "--muted": tokens.surface2,
    "--muted-foreground": tokens.textMuted,
    "--accent": tokens.surface2,
    "--accent-foreground": tokens.textPrimary,
    "--destructive": tokens.statusError,
    "--destructive-foreground": tokens.destructiveForeground,
    "--border": tokens.borderSubtle,
    "--input": tokens.borderStrong,
    "--ring": tokens.copper,
  };
}

export function slugThemeId(name: string): string {
  const slug = name
    .toLowerCase()
    .normalize("NFKD")
    .replace(/[^a-z0-9]+/g, "-")
    .replace(/^-|-$/g, "");
  return slug || "theme";
}

export function uniqueThemeId(name: string, taken: Set<string>): string {
  const base = slugThemeId(name);
  if (!taken.has(base)) return base;
  let n = 2;
  while (taken.has(`${base}-${n}`)) n++;
  return `${base}-${n}`;
}

function asTokens(value: unknown): ThemeTokens | null {
  if (!value || typeof value !== "object") return null;
  const rec = value as Record<string, unknown>;
  const out = {} as ThemeTokens;
  for (const key of TOKEN_KEYS) {
    const v = rec[key];
    if (typeof v !== "string" || !isHslTriplet(v)) return null;
    out[key] = v.trim();
  }
  return out;
}

/** Accepts the JSON we write, plus // comments and trailing commas. */
export function parseThemeDocument(text: string): ThemeFile {
  const stripped = text.replace(/\/\*[\s\S]*?\*\//g, "").replace(/(^|[^:"'])\/\/.*$/gm, "$1");
  const json = stripped.replace(/,\s*([}\]])/g, "$1");
  let raw: unknown;
  try {
    raw = JSON.parse(json);
  } catch {
    throw new Error("That file is not a Rundock theme.");
  }
  if (!raw || typeof raw !== "object") throw new Error("That file is not a Rundock theme.");
  const rec = raw as Record<string, unknown>;
  if (rec.rundockTheme !== 1) throw new Error("This theme file is a different version.");
  if (typeof rec.name !== "string" || !rec.name.trim()) throw new Error("The theme file has no name.");
  const modes = rec.modes as Record<string, unknown> | undefined;
  const light = asTokens(modes?.light);
  const dark = asTokens(modes?.dark);
  if (!light || !dark) throw new Error("The theme file needs both a light half and a dark half.");
  return { rundockTheme: 1, name: rec.name.trim().slice(0, 80), modes: { light, dark } };
}

export function serializeTheme(file: ThemeFile): string {
  const body = JSON.stringify({ rundockTheme: 1, name: file.name, modes: file.modes }, null, 2);
  return `{\n  // Rundock theme file (version 1). Light and dark belong to this named theme.\n${body.slice(1)}`;
}

function pair(label: string, fg: string, bgs: string[], min: number, issues: string[]) {
  const ink = parseHsl(fg);
  for (const bg of bgs) {
    const ratio = contrastRatio(ink, parseHsl(bg));
    if (ratio + 0.02 < min) issues.push(`${label} ${ratio.toFixed(2)}:1 (needs ${min}:1)`);
  }
}

/** WCAG AA checks for the tokens a theme actually paints as text or as a control edge. */
export function contrastIssues(tokens: ThemeTokens, label: string): string[] {
  const issues: string[] = [];
  const panels = [tokens.surface0, tokens.surface1, tokens.surface2];
  const note = (name: string, fg: string, bgs: string[], min: number) => pair(`${label} ${name}`, fg, bgs, min, issues);
  note("text", tokens.textPrimary, panels, 4.5);
  note("muted", tokens.textMuted, panels, 4.5);
  note("border", tokens.borderStrong, [tokens.surface0], 3);
  note("primary ink", tokens.copperInk, [tokens.copper], 4.5);
  note("primary on panel", tokens.copper, [tokens.surface1], 3);
  note("link", tokens.link, panels, 4.5);
  note("link hover", tokens.linkHover, panels, 4.5);
  note("running", tokens.statusRunning, panels, 4.5);
  note("paused", tokens.statusPaused, panels, 4.5);
  note("stopped", tokens.statusStopped, panels, 4.5);
  note("push", tokens.statusPush, panels, 4.5);
  note("error", tokens.statusError, panels, 4.5);
  note("kind server", tokens.kindServer, [tokens.surface0, tokens.surface1], 4.5);
  note("kind folder", tokens.kindFolder, [tokens.surface0, tokens.surface1], 4.5);
  note("kind gui", tokens.kindGui, [tokens.surface0, tokens.surface1], 4.5);
  note("kind run", tokens.kindRun, [tokens.surface0, tokens.surface1], 4.5);
  note("toolbar 2", tokens.toolbar2Accent, [tokens.toolbar2], 4.5);
  note("toolbar 3", tokens.toolbar3Accent, [tokens.toolbar3], 4.5);
  note("terminal text", tokens.terminalForeground, [tokens.terminal], 4.5);
  note("terminal muted", tokens.terminalMuted, [tokens.terminal], 4.5);
  note("destructive ink", tokens.destructiveForeground, [tokens.statusError], 4.5);
  return issues;
}
