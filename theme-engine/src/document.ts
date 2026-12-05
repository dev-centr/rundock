import { parseHex } from "./color";
import { DUO_PATTERNS, SOLO_PATTERNS, paintScheme, type DuoPattern, type SoloPattern } from "./recipe";
import { TOKEN_KEYS, type ThemeMode, type ThemeTokens } from "./tokens";

/** A theme file is one scheme. Light and dark are chosen separately. */
export interface ThemeDocument {
  themeEngine: 1;
  name: string;
  scheme: ThemeMode;
  blurb?: string;
  /**
   * How the paint is derived. Absent on a fixed theme (OLED, Paper, Dusk, Day).
   * A solo pattern uses one color. A duo pattern uses two.
   */
  recipe?: {
    pattern: SoloPattern | DuoPattern;
    colors: string[];
  };
  /**
   * The recipe colors the hand-tuned `tokens` were painted for.
   * When the live colors still match these, the hand-tuned tokens are used.
   * When they differ, the recipe is applied.
   */
  authoredColors?: string[];
  tokens: ThemeTokens;
}

export function isSoloPattern(pattern: string): pattern is SoloPattern {
  return (SOLO_PATTERNS as { id: string }[]).some((item) => item.id === pattern);
}

export function isDuoPattern(pattern: string): pattern is DuoPattern {
  return (DUO_PATTERNS as { id: string }[]).some((item) => item.id === pattern);
}

export function inputCount(doc: ThemeDocument): 0 | 1 | 2 {
  if (!doc.recipe) return 0;
  return isDuoPattern(doc.recipe.pattern) ? 2 : 1;
}

export function inputLabels(doc: ThemeDocument): string[] {
  const count = inputCount(doc);
  if (count === 1) return ["Main color"];
  if (count === 2) return ["Ground", "Accent"];
  return [];
}

function sameColors(a: string[] | undefined, b: string[] | undefined): boolean {
  if (!a || !b || a.length !== b.length) return false;
  return a.every((color, index) => color.toLowerCase() === b[index].toLowerCase());
}

/**
 * Tokens to paint. A fixed theme returns its tokens. A derived theme returns
 * its hand-tuned tokens while the colors match what it was authored with, and
 * a freshly derived palette when they do not.
 */
export function resolveTheme(doc: ThemeDocument, colors?: string[]): ThemeTokens {
  const live = (colors ?? doc.recipe?.colors)?.map((color) => color.toLowerCase());
  if (doc.recipe && live && live.length) {
    const authored = (doc.authoredColors ?? doc.recipe.colors).map((color) => color.toLowerCase());
    if (!sameColors(live, authored)) {
      const painted = paintScheme(doc.scheme, doc.recipe.pattern, live);
      if (painted) return painted;
    }
  }
  return doc.tokens;
}

/** A document whose stored tokens match the colors, so a file stands alone. */
export function withColors(doc: ThemeDocument, colors: string[]): ThemeDocument {
  if (!doc.recipe) return doc;
  const next = colors.map((color) => color.toLowerCase());
  const painted = paintScheme(doc.scheme, doc.recipe.pattern, next);
  if (!painted) return doc;
  return {
    ...doc,
    recipe: { pattern: doc.recipe.pattern, colors: next },
    authoredColors: next,
    tokens: painted,
  };
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value != null && !Array.isArray(value);
}

function tokensOf(value: unknown): ThemeTokens | null {
  if (!isRecord(value)) return null;
  const tokens = {} as ThemeTokens;
  for (const key of TOKEN_KEYS) {
    const item = value[key];
    if (typeof item !== "string" || !item.trim()) return null;
    tokens[key] = item.trim();
  }
  return tokens;
}

function recipeOf(value: unknown): ThemeDocument["recipe"] | undefined {
  if (!isRecord(value)) return undefined;
  const pattern = value.pattern;
  const colors = value.colors;
  if (typeof pattern !== "string") return undefined;
  if (!isSoloPattern(pattern) && !isDuoPattern(pattern)) return undefined;
  if (!Array.isArray(colors)) return undefined;
  const hexes = colors.filter((item): item is string => typeof item === "string" && parseHex(item) != null);
  const need = isDuoPattern(pattern) ? 2 : 1;
  if (hexes.length < need) return undefined;
  return { pattern, colors: hexes.slice(0, need).map((color) => color.toLowerCase()) };
}

/** Accept a theme-engine file. A pair file (`rundockTheme` with `modes`) becomes two documents. */
export function parseThemeDocuments(text: string): ThemeDocument[] {
  const stripped = text
    .replace(/\/\*[\s\S]*?\*\//g, "")
    .replace(/(^|[^:])\/\/.*$/gm, "$1")
    .replace(/,\s*([}\]])/g, "$1");
  let value: unknown;
  try {
    value = JSON.parse(stripped);
  } catch {
    return [];
  }
  if (!isRecord(value) || typeof value.name !== "string") return [];
  const name = value.name.trim() || "Untitled";
  const blurb = typeof value.blurb === "string" ? value.blurb : undefined;
  if (value.themeEngine === 1 && (value.scheme === "light" || value.scheme === "dark")) {
    const tokens = tokensOf(value.tokens);
    if (!tokens) return [];
    const recipe = recipeOf(value.recipe);
    const authored = Array.isArray(value.authoredColors)
      ? value.authoredColors.filter((item): item is string => typeof item === "string")
      : undefined;
    return [{
      themeEngine: 1,
      name,
      scheme: value.scheme,
      blurb,
      recipe,
      authoredColors: authored?.map((color) => color.toLowerCase()),
      tokens,
    }];
  }
  if (value.rundockTheme === 1 && isRecord(value.modes)) {
    const out: ThemeDocument[] = [];
    for (const scheme of ["light", "dark"] as const) {
      const tokens = tokensOf(value.modes[scheme]);
      if (!tokens) continue;
      out.push({ themeEngine: 1, name, scheme, blurb, tokens });
    }
    return out;
  }
  return [];
}

export function parseThemeDocument(text: string): ThemeDocument | null {
  return parseThemeDocuments(text)[0] ?? null;
}

export function serializeTheme(doc: ThemeDocument): string {
  const body: Record<string, unknown> = {
    themeEngine: 1,
    name: doc.name,
    scheme: doc.scheme,
  };
  if (doc.blurb) body.blurb = doc.blurb;
  if (doc.recipe) body.recipe = doc.recipe;
  if (doc.authoredColors) body.authoredColors = doc.authoredColors;
  body.tokens = doc.tokens;
  return [
    "// theme-engine theme. One scheme. JSON plus comments and trailing commas.",
    JSON.stringify(body, null, 2),
    "",
  ].join("\n");
}

export function uniqueThemeId(name: string, scheme: ThemeMode, taken: readonly string[]): string {
  const base = name.toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-|-$/g, "").slice(0, 40) || "theme";
  const stamped = `${base}-${scheme}`;
  let id = stamped;
  let n = 2;
  while (taken.includes(id)) id = `${stamped}-${n++}`;
  return id;
}
