import { partToken } from "../components";
import { cssSourceVars, type ThemeTokens } from "../tokens";

/**
 * solid-ui is a component kit: Kobalte controls styled like shadcn, reading
 * `--background`, `--primary`, and the rest. Solid itself has no theme file.
 * A Solid app that does not use solid-ui takes the engine's own CSS tokens
 * instead of this map.
 */
export interface SolidUiAlias {
  variable: string;
  component: string;
  part: string;
}

export const SOLID_UI_ALIASES: SolidUiAlias[] = [
  { variable: "--background", component: "window", part: "fill" },
  { variable: "--foreground", component: "window", part: "label" },
  { variable: "--card", component: "card", part: "fill" },
  { variable: "--card-foreground", component: "card", part: "label" },
  { variable: "--popover", component: "popover", part: "fill" },
  { variable: "--popover-foreground", component: "popover", part: "label" },
  { variable: "--primary", component: "button", part: "fill" },
  { variable: "--primary-foreground", component: "button", part: "label" },
  { variable: "--secondary", component: "surface", part: "inset" },
  { variable: "--secondary-foreground", component: "window", part: "label" },
  { variable: "--muted", component: "surface", part: "inset" },
  { variable: "--muted-foreground", component: "window", part: "secondaryLabel" },
  { variable: "--accent", component: "surface", part: "inset" },
  { variable: "--accent-foreground", component: "window", part: "label" },
  { variable: "--destructive", component: "destructive", part: "fill" },
  { variable: "--destructive-foreground", component: "destructive", part: "label" },
  { variable: "--border", component: "separator", part: "line" },
  { variable: "--input", component: "field", part: "border" },
  { variable: "--ring", component: "button", part: "focus" },
];

/**
 * Triplets for a nested preview that uses solid-ui classes (`bg-primary`, `text-foreground`).
 * Engine token names are included too, because the preview also uses those classes.
 * Aliases are triplets, not var() references, so they resolve inside the preview.
 */
export function solidUiPreviewVars(tokens: ThemeTokens): Record<string, string> {
  const vars = cssSourceVars(tokens);
  for (const alias of SOLID_UI_ALIASES) vars[alias.variable] = tokens[partToken(alias.component, alias.part)];
  return vars;
}
