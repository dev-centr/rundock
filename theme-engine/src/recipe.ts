import {
  type Hsl,
  clamp,
  contrastRatio,
  firstPassing,
  fmt,
  inkFor,
  parseHex,
  parseHsl,
  wrapHue,
} from "./color";
import { TOKEN_KEYS, type ThemeMode, type ThemeTokens } from "./tokens";

export type SoloPattern = "neutral" | "tinted" | "monochrome" | "analogous" | "complementary" | "split" | "triadic";
export type DuoPattern = "ground-accent" | "split-roles" | "trade" | "duotone";
/** Patterns that repaint a hand-tuned theme from its own tokens, rather than building a new palette. */
export type DerivedPattern = "tint" | "accent" | "pastel-trio";
export type ThemePattern = SoloPattern | DuoPattern | DerivedPattern;

export interface PatternOption<T extends string> {
  id: T;
  name: string;
  blurb: string;
}

export const SOLO_PATTERNS: PatternOption<SoloPattern>[] = [
  { id: "neutral", name: "Neutral", blurb: "Neutral gray surfaces with your color as the accent." },
  { id: "tinted", name: "Tinted", blurb: "Surfaces softly tinted with your chosen color." },
  { id: "monochrome", name: "Monochrome", blurb: "Single hue carried from background through accent." },
  { id: "analogous", name: "Analogous", blurb: "Background and accents pulled from neighboring hues." },
  { id: "complementary", name: "Complementary", blurb: "Background paired with the opposite hue on the wheel." },
  { id: "split", name: "Split complementary", blurb: "Two neighboring accents opposite your base hue." },
  { id: "triadic", name: "Triadic", blurb: "Three hues spaced evenly around the color wheel." },
];

export const DUO_PATTERNS: PatternOption<DuoPattern>[] = [
  { id: "ground-accent", name: "Ground and accent", blurb: "First color sets the background; second sets the accent." },
  { id: "split-roles", name: "Split roles", blurb: "First color shapes surfaces and text; second highlights buttons and links." },
  { id: "trade", name: "Trade places", blurb: "Assigns one role in light mode and swaps them in dark mode." },
  { id: "duotone", name: "Duotone", blurb: "Keeps both hues prominent across background and accents." },
];

interface Roles {
  groundH: number;
  groundS: number;
  accentH: number;
  accentS: number;
  toolbar2H: number;
  toolbar3H: number;
  linkH: number;
  kindFolderH: number;
  kindGuiH: number;
  kindRunH: number;
  /** Monochrome keeps status in the same hue. Every other pattern keeps the material status hues. */
  monochrome: boolean;
}

function grayRoles(): Roles {
  return {
    groundH: 0,
    groundS: 0,
    accentH: 0,
    accentS: 0,
    toolbar2H: 0,
    toolbar3H: 0,
    linkH: 0,
    kindFolderH: 0,
    kindGuiH: 0,
    kindRunH: 0,
    monochrome: true,
  };
}

function soloRoles(pattern: SoloPattern, seed: Hsl): Roles {
  if (seed.s < 8) return grayRoles();
  const h = seed.h;
  const accentS = clamp(seed.s, 42, 78);
  const base = {
    accentH: h,
    accentS,
    linkH: h,
    kindFolderH: wrapHue(h + 150),
    kindGuiH: wrapHue(h + 210),
    kindRunH: wrapHue(h + 80),
    monochrome: false,
  };
  switch (pattern) {
    case "neutral":
      return { ...base, groundH: 0, groundS: 0, toolbar2H: 0, toolbar3H: 0, kindFolderH: 0, kindGuiH: 0, kindRunH: 0 };
    case "tinted":
      return { ...base, groundH: h, groundS: 16, toolbar2H: wrapHue(h + 150), toolbar3H: wrapHue(h + 210) };
    case "monochrome":
      return {
        ...base,
        groundH: h,
        groundS: 18,
        toolbar2H: h,
        toolbar3H: h,
        kindFolderH: h,
        kindGuiH: h,
        kindRunH: h,
        monochrome: true,
      };
    case "analogous":
      return {
        ...base,
        groundH: wrapHue(h - 28),
        groundS: 14,
        toolbar2H: wrapHue(h - 24),
        toolbar3H: wrapHue(h + 24),
        kindFolderH: wrapHue(h - 24),
        kindGuiH: wrapHue(h + 24),
        kindRunH: wrapHue(h + 12),
      };
    case "complementary":
      return {
        ...base,
        groundH: wrapHue(h + 180),
        groundS: 12,
        toolbar2H: wrapHue(h + 180),
        toolbar3H: h,
        kindFolderH: wrapHue(h + 180),
        kindGuiH: wrapHue(h + 150),
        kindRunH: wrapHue(h + 40),
      };
    case "split":
      return {
        ...base,
        groundH: h,
        groundS: 10,
        toolbar2H: wrapHue(h + 150),
        toolbar3H: wrapHue(h + 210),
        kindFolderH: wrapHue(h + 150),
        kindGuiH: wrapHue(h + 210),
        kindRunH: h,
      };
    case "triadic":
      return {
        ...base,
        groundH: h,
        groundS: 10,
        toolbar2H: wrapHue(h + 120),
        toolbar3H: wrapHue(h + 240),
        kindFolderH: wrapHue(h + 120),
        kindGuiH: wrapHue(h + 240),
        kindRunH: wrapHue(h + 40),
      };
  }
}

function duoRoles(pattern: DuoPattern, a: Hsl, b: Hsl, mode: ThemeMode): Roles {
  if (a.s < 8 && b.s < 8) return grayRoles();
  const swap = pattern === "trade" && mode === "dark";
  const ground = swap ? b : a;
  const accent = swap ? a : b;
  const accentS = accent.s < 8 ? 0 : clamp(accent.s, 42, 78);
  const groundS = ground.s < 8 ? 0 : clamp(ground.s * (pattern === "split-roles" ? 0.28 : 0.4), 8, 22);
  if (pattern === "duotone") {
    const gS = a.s < 8 ? 0 : clamp(a.s * 0.4, 10, 24);
    const aS = b.s < 8 ? (a.s < 8 ? 0 : clamp(a.s, 42, 78)) : clamp(b.s, 42, 78);
    return {
      groundH: a.h,
      groundS: gS,
      accentH: b.h,
      accentS: aS,
      toolbar2H: a.h,
      toolbar3H: b.h,
      linkH: b.h,
      kindFolderH: a.h,
      kindGuiH: b.h,
      kindRunH: b.h,
      monochrome: false,
    };
  }
  return {
    groundH: ground.h,
    groundS,
    accentH: accent.h,
    accentS,
    toolbar2H: pattern === "split-roles" ? ground.h : ground.h,
    toolbar3H: accent.h,
    linkH: accent.h,
    kindFolderH: ground.h,
    kindGuiH: accent.h,
    kindRunH: accent.h,
    monochrome: false,
  };
}

function accentPair(mode: ThemeMode, h: number, s: number, surface: Hsl): { fill: Hsl; ink: Hsl } {
  let fill: Hsl =
    s < 5
      ? { h, s: 0, l: mode === "light" ? 9 : 98 }
      : firstPassing(
          { h, s: clamp(s, 28, 78), l: mode === "light" ? 38 : 66 },
          [surface],
          3,
          mode === "light" ? "darker" : "lighter",
        );
  let ink = inkFor(fill);
  for (let i = 0; i < 24 && contrastRatio(ink, fill) < 4.5; i++) {
    const next = fill.l + (mode === "light" ? -3 : 3);
    if (next < 4 || next > 97) break;
    fill = { ...fill, l: next };
    ink = inkFor(fill);
  }
  return { fill, ink };
}

function textOn(start: Hsl, backgrounds: Hsl[], toward: "darker" | "lighter"): Hsl {
  const strong = firstPassing(start, backgrounds, 7, toward);
  if (backgrounds.every((bg) => contrastRatio(strong, bg) >= 7)) return strong;
  return firstPassing(start, backgrounds, 4.5, toward);
}

function roleSat(groundS: number, hue: number, groundH: number, mode: ThemeMode): number {
  if (groundS < 1) return 0;
  if (Math.abs(wrapHue(hue) - wrapHue(groundH)) < 1) return mode === "light" ? clamp(groundS, 0, 24) : clamp(groundS * 0.7, 0, 16);
  return mode === "light" ? 20 : 14;
}

function buildTokens(mode: ThemeMode, roles: Roles): ThemeTokens {
  const light = mode === "light";
  const h = roles.groundH;
  const s = light ? roles.groundS : roles.groundS * 0.6;
  const toward = light ? "darker" : "lighter";
  const surface0: Hsl = { h, s, l: light ? 96 : 8 };
  const surface1: Hsl = { h, s: light ? Math.min(s + 2, 36) : s, l: light ? 99 : 11.5 };
  const surface2: Hsl = { h, s, l: light ? 91.5 : 16 };
  const surface3: Hsl = { h, s: Math.max(s - 2, 0), l: light ? 86.5 : 20 };
  const panels = [surface0, surface1, surface2];
  const textPrimary = textOn({ h, s: Math.min(s, 20), l: light ? 28 : 82 }, panels, toward);
  const textMuted = firstPassing({ h, s: Math.min(s, 12), l: light ? 58 : 55 }, panels, 4.5, toward);
  const borderSubtle: Hsl = { h, s: Math.max(s - 4, 0), l: light ? 83 : 22 };
  const borderStrong = firstPassing({ h, s: Math.max(s - 6, 0), l: light ? 68 : 32 }, [surface0, surface1], 3, toward);
  const { fill, ink } = accentPair(mode, roles.accentH, roles.accentS, surface1);
  const link = firstPassing(
    { h: roles.linkH, s: roles.accentS < 5 ? 0 : Math.max(roles.accentS, 40), l: light ? 46 : 64 },
    panels,
    4.5,
    toward,
  );
  const linkHover = firstPassing({ ...link, l: light ? link.l - 6 : link.l + 6 }, panels, 4.5, toward);
  const kind = (hue: number, sat: number) =>
    firstPassing({ h: hue, s: sat, l: light ? 34 : 70 }, [surface0, surface1], 4.5, toward);
  const status = (hue: number, sat: number) => firstPassing({ h: hue, s: sat, l: light ? 40 : 62 }, panels, 4.6, toward);
  const stopped = status(h, Math.min(s, 8));
  const running = roles.monochrome ? status(roles.accentH, roles.accentS < 5 ? 0 : 28) : status(164, 52);
  const paused = roles.monochrome ? status(roles.accentH, roles.accentS < 5 ? 0 : 14) : status(212, 40);
  const push = roles.monochrome ? status(roles.accentH, roles.accentS < 5 ? 0 : 36) : status(36, 84);
  const error = roles.monochrome ? status(roles.accentH, roles.accentS < 5 ? 0 : 42) : status(4, 64);

  const bar = (hue: number, l: number): Hsl => ({ h: hue, s: roleSat(roles.groundS, hue, h, mode), l });
  const toolbar1 = bar(h, light ? 89.5 : 14.5);
  const toolbar2 = bar(roles.toolbar2H, light ? 90.5 : 13.5);
  const toolbar3 = bar(roles.toolbar3H, light ? 91.5 : 14);
  const barEdge = (barColor: Hsl, delta: number): Hsl => ({
    ...barColor,
    l: clamp(barColor.l + (light ? -delta : delta), 0, 100),
  });
  const barAccent = (hue: number, barColor: Hsl) =>
    firstPassing(
      { h: hue, s: roles.groundS < 1 && roles.accentS < 5 ? 0 : light ? 46 : 42, l: light ? 36 : 68 },
      [barColor],
      4.5,
      toward,
    );

  const terminal: Hsl = light ? { ...surface2 } : { h, s: s * 0.8, l: Math.max(0, surface0.l - 2) };
  const terminalForeground = textOn({ ...textPrimary }, [terminal], toward);
  const terminalMuted = firstPassing({ ...textMuted }, [terminal], 4.5, toward);

  const t = (c: Hsl) => fmt(c);
  return {
    surface0: t(surface0),
    surface1: t(surface1),
    surface2: t(surface2),
    surface3: t(surface3),
    borderSubtle: t(borderSubtle),
    borderStrong: t(borderStrong),
    toolbar1: t(toolbar1),
    toolbar1Border: t(barEdge(toolbar1, 8)),
    toolbar2: t(toolbar2),
    toolbar2Border: t(barEdge(toolbar2, 8)),
    toolbar2Accent: t(barAccent(roles.toolbar2H, toolbar2)),
    toolbar3: t(toolbar3),
    toolbar3Border: t(barEdge(toolbar3, 8)),
    toolbar3Accent: t(barAccent(roles.toolbar3H, toolbar3)),
    textPrimary: t(textPrimary),
    textMuted: t(textMuted),
    copper: t(fill),
    copperInk: t(ink),
    link: t(link),
    linkHover: t(linkHover),
    shadowColor: t({ h, s: light ? 18 : 30, l: light ? 20 : 2 }),
    statusRunning: t(running),
    statusPaused: t(paused),
    statusStopped: t(stopped),
    statusPush: t(push),
    statusError: t(error),
    kindServer: t(kind(roles.accentH, roles.accentS < 5 ? 0 : roles.accentS)),
    kindFolder: t(kind(roles.kindFolderH, roles.groundS < 1 ? 0 : 40)),
    kindGui: t(kind(roles.kindGuiH, roles.groundS < 1 ? 0 : 38)),
    kindRun: t(kind(roles.kindRunH, roles.groundS < 1 ? 0 : 36)),
    terminal: t(terminal),
    terminalForeground: t(terminalForeground),
    terminalMuted: t(terminalMuted),
    destructiveForeground: t(inkFor(error)),
  };
}

export interface GeneratedModes {
  light: ThemeTokens;
  dark: ThemeTokens;
}

export function generateSolo(pattern: SoloPattern, hex: string): GeneratedModes | null {
  const seed = parseHex(hex);
  if (!seed) return null;
  const roles = soloRoles(pattern, seed);
  return { light: buildTokens("light", roles), dark: buildTokens("dark", roles) };
}

export function generateDuo(pattern: DuoPattern, groundHex: string, accentHex: string): GeneratedModes | null {
  const a = parseHex(groundHex);
  const b = parseHex(accentHex);
  if (!a || !b) return null;
  return {
    light: buildTokens("light", duoRoles(pattern, a, b, "light")),
    dark: buildTokens("dark", duoRoles(pattern, a, b, "dark")),
  };
}

/** Paint one scheme from a pattern and its input colors. Solo patterns use the first color. Duo patterns use two. */
export function paintScheme(scheme: ThemeMode, pattern: SoloPattern | DuoPattern, colors: string[]): ThemeTokens | null {
  if ((SOLO_PATTERNS as { id: string }[]).some((item) => item.id === pattern)) {
    const both = colors[0] ? generateSolo(pattern as SoloPattern, colors[0]) : null;
    return both ? both[scheme] : null;
  }
  const both = colors[0] && colors[1] ? generateDuo(pattern as DuoPattern, colors[0], colors[1]) : null;
  return both ? both[scheme] : null;
}

export function patternInputCount(pattern: SoloPattern | DuoPattern): 1 | 2 {
  return (DUO_PATTERNS as { id: string }[]).some((item) => item.id === pattern) ? 2 : 1;
}

const STATUS_KEYS = ["statusRunning", "statusPaused", "statusStopped", "statusPush", "statusError"] as const satisfies readonly (keyof ThemeTokens)[];
const MINT_KEYS = ["toolbar2", "toolbar2Border", "toolbar2Accent", "kindFolder"] as const satisfies readonly (keyof ThemeTokens)[];
const BLUSH_KEYS = ["toolbar3", "toolbar3Border", "toolbar3Accent", "kindGui"] as const satisfies readonly (keyof ThemeTokens)[];

/** How many input colors a pattern reads. */
export function patternSlots(pattern: string): number {
  if (pattern === "pastel-trio") return 3;
  if ((DUO_PATTERNS as { id: string }[]).some((item) => item.id === pattern)) return 2;
  if (
    pattern === "tint" ||
    pattern === "accent" ||
    (SOLO_PATTERNS as { id: string }[]).some((item) => item.id === pattern)
  ) {
    return 1;
  }
  return 0;
}

/**
 * Move the hue of the named tokens by the difference between two colors.
 * Saturation and lightness stay, so a tint does not blow out the contrast.
 * Gray tokens (no saturation) are left alone.
 */
export function shiftHues(
  tokens: ThemeTokens,
  fromHex: string | undefined,
  toHex: string,
  keys: readonly (keyof ThemeTokens)[],
): ThemeTokens | null {
  const from = fromHex ? parseHex(fromHex) : null;
  const to = parseHex(toHex);
  if (!from || !to) return null;
  const delta = wrapHue(to.h - from.h);
  if (delta === 0) return { ...tokens };
  const next = { ...tokens };
  for (const key of keys) {
    const hsl = parseHsl(tokens[key]);
    if (hsl.s < 1) continue;
    next[key] = fmt({ ...hsl, h: hsl.h + delta });
  }
  return next;
}

/** Dusk and Day: one tint. Status hues stay so a failure still reads as one. */
export function applyTint(tokens: ThemeTokens, fromHex: string | undefined, toHex: string): ThemeTokens | null {
  const keys = TOKEN_KEYS.filter((key) => !(STATUS_KEYS as readonly string[]).includes(key));
  return shiftHues(tokens, fromHex, toHex, keys);
}

/**
 * Pastels: lilac (the ground and the accent), mint, and blush.
 * Each input shifts only its own family.
 */
export function applyPastelTrio(
  tokens: ThemeTokens,
  from: readonly string[],
  to: readonly string[],
): ThemeTokens | null {
  const mint = new Set<string>(MINT_KEYS);
  const blush = new Set<string>(BLUSH_KEYS);
  const status = new Set<string>(STATUS_KEYS);
  const groundKeys = TOKEN_KEYS.filter((key) => !mint.has(key) && !blush.has(key) && !status.has(key));
  const ground = shiftHues(tokens, from[0], to[0], groundKeys);
  const mintPaint = shiftHues(tokens, from[1], to[1], MINT_KEYS);
  const blushPaint = shiftHues(tokens, from[2], to[2], BLUSH_KEYS);
  if (!ground || !mintPaint || !blushPaint) return null;
  const next = { ...ground };
  for (const key of MINT_KEYS) next[key] = mintPaint[key];
  for (const key of BLUSH_KEYS) next[key] = blushPaint[key];
  return next;
}

/** Recolor the accent of an existing theme. Surfaces stay. Lightness moves until the button text clears 4.5:1. */
export function recolorPrimary(tokens: ThemeTokens, hex: string, mode: ThemeMode): ThemeTokens {
  const seed = parseHex(hex);
  if (!seed) return tokens;
  const s0 = parseHsl(tokens.surface0);
  const s1 = parseHsl(tokens.surface1);
  const s2 = parseHsl(tokens.surface2);
  const sat = seed.s < 8 ? 0 : clamp(seed.s, 35, 80);
  const { fill, ink } = accentPair(mode, seed.h, sat, s1);
  const toward = mode === "light" ? "darker" : "lighter";
  const link = firstPassing(
    { h: seed.h, s: sat === 0 ? 0 : Math.max(sat, 40), l: mode === "light" ? 46 : 64 },
    [s0, s1, s2],
    4.5,
    toward,
  );
  const linkHover = firstPassing({ ...link, l: mode === "light" ? link.l - 6 : link.l + 6 }, [s0, s1, s2], 4.5, toward);
  const kindServer = firstPassing({ ...fill }, [s0, s1], 4.5, toward);
  return {
    ...tokens,
    copper: fmt(fill),
    copperInk: fmt(ink),
    link: fmt(link),
    linkHover: fmt(linkHover),
    kindServer: fmt(kindServer),
  };
}
