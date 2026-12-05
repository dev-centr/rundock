import { hslToHex, parseHsl } from "./color";
import type { ThemeDocument } from "./document";
import type { ThemePattern } from "./recipe";
import type { ThemeTokens } from "./tokens";

/**
 * Leather light. The warm parchment and copper that used to be called Dusk.
 * Hand-tuned. The recipe is ground plus accent, so a new pair of colors
 * re-derives the paint and these exact values return when the colors match.
 */
const LEATHER_LIGHT: ThemeTokens = {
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

/** Leather dark. Walnut and copper. */
const LEATHER_DARK: ThemeTokens = {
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

/** Paper. White grayscale. Pair it with OLED, or with anything else. */
const PAPER: ThemeTokens = {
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

/** OLED. True black. Grayscale chrome. Status hues stay so a failure still reads as one. */
const OLED: ThemeTokens = {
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

/**
 * Day. A light theme that sits just off white, in a cool neutral.
 * Saturation stays low enough that it does not read as a tinted color.
 */
const DAY: ThemeTokens = {
  surface0: "220 8% 96%",
  surface1: "220 10% 99%",
  surface2: "220 8% 92%",
  surface3: "220 7% 87%",
  borderSubtle: "220 6% 84%",
  borderStrong: "220 5% 42%",
  toolbar1: "220 8% 93%",
  toolbar1Border: "220 6% 82%",
  toolbar2: "220 7% 92.5%",
  toolbar2Border: "220 6% 81%",
  toolbar2Accent: "220 8% 24%",
  toolbar3: "220 7% 92.5%",
  toolbar3Border: "220 6% 81%",
  toolbar3Accent: "220 8% 24%",
  textPrimary: "220 10% 12%",
  textMuted: "220 6% 32%",
  copper: "220 10% 18%",
  copperInk: "220 8% 97%",
  link: "220 10% 28%",
  linkHover: "220 8% 18%",
  shadowColor: "220 8% 18%",
  statusRunning: "164 62% 24%",
  statusPaused: "220 9% 34%",
  statusStopped: "220 4% 36%",
  statusPush: "36 90% 28%",
  statusError: "2 72% 40%",
  kindServer: "220 8% 22%",
  kindFolder: "220 6% 30%",
  kindGui: "220 6% 34%",
  kindRun: "220 6% 26%",
  terminal: "220 8% 93%",
  terminalForeground: "220 10% 12%",
  terminalMuted: "220 6% 32%",
  destructiveForeground: "220 8% 97%",
};

/**
 * Dusk. A dark theme that is lifted off pure black and stays near neutral.
 * Hue sits around 220 and saturation stays under 10%, so it is not brown and
 * it is not a colored theme.
 */
const DUSK: ThemeTokens = {
  surface0: "220 6% 10%",
  surface1: "220 5% 13.5%",
  surface2: "220 5% 17%",
  surface3: "220 4% 21%",
  borderSubtle: "220 4% 23%",
  borderStrong: "220 4% 48%",
  toolbar1: "220 5% 14%",
  toolbar1Border: "220 4% 24%",
  toolbar2: "220 5% 14%",
  toolbar2Border: "220 4% 24%",
  toolbar2Accent: "220 6% 82%",
  toolbar3: "220 5% 14%",
  toolbar3Border: "220 4% 24%",
  toolbar3Accent: "220 6% 80%",
  textPrimary: "220 8% 94%",
  textMuted: "220 5% 72%",
  copper: "220 6% 90%",
  copperInk: "220 8% 10%",
  link: "220 8% 86%",
  linkHover: "220 8% 94%",
  shadowColor: "220 10% 2%",
  statusRunning: "152 42% 64%",
  statusPaused: "220 12% 76%",
  statusStopped: "220 4% 70%",
  statusPush: "38 72% 64%",
  statusError: "2 74% 72%",
  kindServer: "220 6% 86%",
  kindFolder: "220 4% 74%",
  kindGui: "220 4% 80%",
  kindRun: "220 4% 70%",
  terminal: "220 6% 7%",
  terminalForeground: "220 6% 90%",
  terminalMuted: "220 4% 66%",
  destructiveForeground: "220 8% 10%",
};

/**
 * Pastels. Soft tinted grounds (lilac, mint, blush) with deeper accents so
 * text still clears. Fixed palette: the mix of hues is the theme.
 */
const PASTELS_LIGHT: ThemeTokens = {
  surface0: "268 42% 96%",
  surface1: "270 48% 99%",
  surface2: "250 34% 92%",
  surface3: "250 28% 86%",
  borderSubtle: "260 20% 82%",
  borderStrong: "262 16% 42%",
  toolbar1: "268 32% 93%",
  toolbar1Border: "268 20% 80%",
  toolbar2: "168 38% 90%",
  toolbar2Border: "168 22% 76%",
  toolbar2Accent: "168 48% 24%",
  toolbar3: "340 42% 93%",
  toolbar3Border: "340 24% 80%",
  toolbar3Accent: "340 46% 32%",
  textPrimary: "262 24% 16%",
  textMuted: "262 12% 32%",
  copper: "262 46% 40%",
  copperInk: "270 40% 98%",
  link: "262 50% 34%",
  linkHover: "262 54% 26%",
  shadowColor: "262 24% 28%",
  statusRunning: "164 52% 26%",
  statusPaused: "220 36% 36%",
  statusStopped: "262 8% 38%",
  statusPush: "36 82% 30%",
  statusError: "350 58% 38%",
  kindServer: "262 42% 36%",
  kindFolder: "168 42% 26%",
  kindGui: "330 42% 36%",
  kindRun: "200 40% 30%",
  terminal: "260 28% 94%",
  terminalForeground: "262 24% 16%",
  terminalMuted: "262 12% 34%",
  destructiveForeground: "270 40% 98%",
};

/** Pastels dark. The same lilac, mint, and blush, lifted only enough to stay soft. */
const PASTELS_DARK: ThemeTokens = {
  surface0: "262 22% 13%",
  surface1: "262 18% 17%",
  surface2: "262 16% 21%",
  surface3: "262 14% 26%",
  borderSubtle: "262 12% 28%",
  borderStrong: "262 10% 50%",
  toolbar1: "262 16% 18%",
  toolbar1Border: "262 12% 28%",
  toolbar2: "168 18% 17%",
  toolbar2Border: "168 14% 28%",
  toolbar2Accent: "168 42% 70%",
  toolbar3: "332 18% 18%",
  toolbar3Border: "332 14% 30%",
  toolbar3Accent: "332 42% 76%",
  textPrimary: "270 32% 94%",
  textMuted: "262 14% 74%",
  copper: "268 52% 76%",
  copperInk: "262 28% 14%",
  link: "268 58% 80%",
  linkHover: "268 64% 88%",
  shadowColor: "262 30% 6%",
  statusRunning: "158 40% 66%",
  statusPaused: "220 28% 76%",
  statusStopped: "262 8% 70%",
  statusPush: "36 70% 66%",
  statusError: "350 62% 74%",
  kindServer: "268 40% 78%",
  kindFolder: "168 36% 68%",
  kindGui: "330 40% 76%",
  kindRun: "200 36% 72%",
  terminal: "262 20% 9%",
  terminalForeground: "270 24% 90%",
  terminalMuted: "262 12% 68%",
  destructiveForeground: "262 24% 12%",
};

function hexOf(triplet: string): string {
  return hslToHex(parseHsl(triplet));
}

function tuned(
  id: string,
  name: string,
  scheme: "light" | "dark",
  blurb: string,
  tokens: ThemeTokens,
  pattern: ThemePattern,
  colors: string[],
  labels: string[],
): ThemeDocument & { id: string } {
  return {
    id,
    themeEngine: 1,
    name,
    scheme,
    blurb,
    tokens,
    recipe: { pattern, colors, labels },
    authoredColors: colors,
  };
}

function leather(id: string, scheme: "light" | "dark", blurb: string, tokens: ThemeTokens): ThemeDocument & { id: string } {
  const colors = [hexOf(tokens.surface0), hexOf(tokens.copper)];
  return {
    id,
    themeEngine: 1,
    name: "Leather",
    scheme,
    blurb,
    recipe: { pattern: "ground-accent", colors, labels: ["Ground", "Accent"] },
    authoredColors: colors,
    tokens,
  };
}

export interface PresetTheme extends ThemeDocument {
  id: string;
}

export const PRESETS: PresetTheme[] = [
  leather("leather-light", "light", "Parchment and copper. Warm, like leather.", LEATHER_LIGHT),
  leather("leather-dark", "dark", "Walnut and copper. Warm, like leather.", LEATHER_DARK),
  tuned("paper", "Paper", "light", "White. The accent can change. The ground stays white.", PAPER, "accent", [hexOf(PAPER.copper)], ["Accent"]),
  tuned("oled", "OLED", "dark", "True black. The accent can change. The ground stays black.", OLED, "accent", [hexOf(OLED.copper)], ["Accent"]),
  tuned("day", "Day", "light", "A cool near-neutral paper. A tint shifts its hue without making it a colored theme.", DAY, "tint", [hexOf(DAY.surface0)], ["Tint"]),
  tuned("dusk", "Dusk", "dark", "A cool near-neutral charcoal. A tint shifts its hue. It is not brown.", DUSK, "tint", [hexOf(DUSK.surface0)], ["Tint"]),
  tuned(
    "pastels-light",
    "Pastels",
    "light",
    "Lilac, mint, and blush. Soft grounds, deeper accents.",
    PASTELS_LIGHT,
    "pastel-trio",
    [hexOf(PASTELS_LIGHT.surface0), hexOf(PASTELS_LIGHT.toolbar2), hexOf(PASTELS_LIGHT.toolbar3)],
    ["Lilac", "Mint", "Blush"],
  ),
  tuned(
    "pastels-dark",
    "Pastels",
    "dark",
    "The same lilac, mint, and blush, on a soft dark ground.",
    PASTELS_DARK,
    "pastel-trio",
    [hexOf(PASTELS_DARK.surface0), hexOf(PASTELS_DARK.toolbar2), hexOf(PASTELS_DARK.toolbar3)],
    ["Lilac", "Mint", "Blush"],
  ),
];

export function presetById(id: string): PresetTheme | undefined {
  return PRESETS.find((theme) => theme.id === id);
}

export const DEFAULT_LIGHT_ID = "leather-light";
export const DEFAULT_DARK_ID = "leather-dark";
