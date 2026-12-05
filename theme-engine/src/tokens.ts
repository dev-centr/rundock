import { contrastRatio, parseHsl } from "./color";

/**
 * Semantic color tokens. Values are HSL triplets (`H S% L%`) so a stylesheet
 * can write `hsl(var(--surface-0) / <alpha>)`.
 *
 * The names are the engine's vocabulary. A converter maps them onto CSS
 * custom properties, XAML resources, dui ThemeColors, and the other targets.
 */
export type ThemeMode = "light" | "dark";

export interface ThemeTokens {
  surface0: string;
  surface1: string;
  surface2: string;
  surface3: string;
  borderSubtle: string;
  borderStrong: string;
  toolbar1: string;
  toolbar1Border: string;
  toolbar2: string;
  toolbar2Border: string;
  toolbar2Accent: string;
  toolbar3: string;
  toolbar3Border: string;
  toolbar3Accent: string;
  textPrimary: string;
  textMuted: string;
  copper: string;
  copperInk: string;
  link: string;
  linkHover: string;
  shadowColor: string;
  statusRunning: string;
  statusPaused: string;
  statusStopped: string;
  statusPush: string;
  statusError: string;
  kindServer: string;
  kindFolder: string;
  kindGui: string;
  kindRun: string;
  terminal: string;
  terminalForeground: string;
  terminalMuted: string;
  destructiveForeground: string;
}

export const TOKEN_KEYS = [
  "surface0", "surface1", "surface2", "surface3",
  "borderSubtle", "borderStrong",
  "toolbar1", "toolbar1Border", "toolbar2", "toolbar2Border", "toolbar2Accent",
  "toolbar3", "toolbar3Border", "toolbar3Accent",
  "textPrimary", "textMuted", "copper", "copperInk", "link", "linkHover", "shadowColor",
  "statusRunning", "statusPaused", "statusStopped", "statusPush", "statusError",
  "kindServer", "kindFolder", "kindGui", "kindRun",
  "terminal", "terminalForeground", "terminalMuted", "destructiveForeground",
] as const satisfies readonly (keyof ThemeTokens)[];

/** CSS custom property for each token. These are the engine's own names, not a component kit's. */
export const TOKEN_CSS: Record<keyof ThemeTokens, string> = {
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

/** Every token, grouped for an editor. A theme uses all of these, not a four-color swatch. */
export const TOKEN_GROUPS: { label: string; items: { key: keyof ThemeTokens; label: string }[] }[] = [
  {
    label: "Surfaces",
    items: [
      { key: "surface0", label: "Ground" },
      { key: "surface1", label: "Panel" },
      { key: "surface2", label: "Inset" },
      { key: "surface3", label: "Pressed" },
      { key: "borderSubtle", label: "Hairline" },
      { key: "borderStrong", label: "Outline" },
      { key: "shadowColor", label: "Shadow" },
    ],
  },
  {
    label: "Text and accent",
    items: [
      { key: "textPrimary", label: "Text" },
      { key: "textMuted", label: "Muted text" },
      { key: "copper", label: "Accent" },
      { key: "copperInk", label: "Accent text" },
      { key: "link", label: "Link" },
      { key: "linkHover", label: "Link hover" },
    ],
  },
  {
    label: "Toolbars",
    items: [
      { key: "toolbar1", label: "Toolbar 1" },
      { key: "toolbar1Border", label: "Toolbar 1 edge" },
      { key: "toolbar2", label: "Toolbar 2" },
      { key: "toolbar2Border", label: "Toolbar 2 edge" },
      { key: "toolbar2Accent", label: "Toolbar 2 text" },
      { key: "toolbar3", label: "Toolbar 3" },
      { key: "toolbar3Border", label: "Toolbar 3 edge" },
      { key: "toolbar3Accent", label: "Toolbar 3 text" },
    ],
  },
  {
    label: "Status",
    items: [
      { key: "statusRunning", label: "Running" },
      { key: "statusPaused", label: "Paused" },
      { key: "statusStopped", label: "Stopped" },
      { key: "statusPush", label: "Waiting" },
      { key: "statusError", label: "Failed" },
      { key: "destructiveForeground", label: "Failed text" },
    ],
  },
  {
    label: "Kinds",
    items: [
      { key: "kindServer", label: "Server" },
      { key: "kindFolder", label: "Folder" },
      { key: "kindGui", label: "Window" },
      { key: "kindRun", label: "Command" },
    ],
  },
  {
    label: "Output",
    items: [
      { key: "terminal", label: "Output ground" },
      { key: "terminalForeground", label: "Output text" },
      { key: "terminalMuted", label: "Output muted" },
    ],
  },
];

export function cssSourceVars(tokens: ThemeTokens): Record<string, string> {
  const out: Record<string, string> = {};
  for (const key of TOKEN_KEYS) out[TOKEN_CSS[key]] = tokens[key];
  return out;
}

export interface ContrastIssue {
  pair: string;
  ratio: number;
  minimum: number;
}

function pair(tokens: ThemeTokens, ink: keyof ThemeTokens, surface: keyof ThemeTokens, minimum: number): ContrastIssue | null {
  const ratio = contrastRatio(parseHsl(tokens[ink]), parseHsl(tokens[surface]));
  return ratio + 0.01 < minimum ? { pair: `${ink} on ${surface}`, ratio, minimum } : null;
}

/** Text at 4.5:1, control edges at 3:1. Status hues stay semantic, so they are checked too. */
export function contrastIssues(tokens: ThemeTokens): ContrastIssue[] {
  const checks: (ContrastIssue | null)[] = [
    pair(tokens, "textPrimary", "surface0", 4.5),
    pair(tokens, "textPrimary", "surface1", 4.5),
    pair(tokens, "textPrimary", "surface2", 4.5),
    pair(tokens, "textMuted", "surface0", 4.5),
    pair(tokens, "textMuted", "surface1", 4.5),
    pair(tokens, "textMuted", "surface2", 4.5),
    pair(tokens, "borderStrong", "surface0", 3),
    pair(tokens, "copperInk", "copper", 4.5),
    pair(tokens, "link", "surface0", 4.5),
    pair(tokens, "statusRunning", "surface0", 4.5),
    pair(tokens, "statusPaused", "surface0", 4.5),
    pair(tokens, "statusStopped", "surface0", 4.5),
    pair(tokens, "statusPush", "surface0", 4.5),
    pair(tokens, "statusError", "surface0", 4.5),
    pair(tokens, "kindServer", "surface0", 4.5),
    pair(tokens, "kindFolder", "surface0", 4.5),
    pair(tokens, "kindGui", "surface0", 4.5),
    pair(tokens, "kindRun", "surface0", 4.5),
    pair(tokens, "toolbar2Accent", "toolbar2", 4.5),
    pair(tokens, "toolbar3Accent", "toolbar3", 4.5),
    pair(tokens, "terminalForeground", "terminal", 4.5),
    pair(tokens, "destructiveForeground", "statusError", 4.5),
  ];
  return checks.filter((item): item is ContrastIssue => item != null);
}
