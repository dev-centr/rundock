import { hslToHex, hslToRgb, parseHsl } from "./color";
import { ALIAS_CSS, TOKEN_CSS, TOKEN_KEYS, type ThemeTokens } from "./tokens";
import type { ThemeDocument } from "./document";
import { resolveTheme } from "./document";

export type ConvertTarget = "css" | "scss" | "xaml" | "dui" | "android" | "swift" | "dtcg";

export const CONVERT_TARGETS: { id: ConvertTarget; label: string }[] = [
  { id: "css", label: "CSS custom properties" },
  { id: "scss", label: "SCSS variables" },
  { id: "xaml", label: "XAML resource dictionary" },
  { id: "dui", label: "dui ThemeColors (D)" },
  { id: "android", label: "Android colors.xml" },
  { id: "swift", label: "SwiftUI Color" },
  { id: "dtcg", label: "W3C design tokens" },
];

function slug(name: string): string {
  return name.toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-|-$/g, "") || "theme";
}

function pascal(name: string): string {
  const parts = name.replace(/[^a-zA-Z0-9]+/g, " ").trim().split(/\s+/);
  const body = parts.map((part) => part.charAt(0).toUpperCase() + part.slice(1).toLowerCase()).join("");
  return body || "Theme";
}

function camel(name: string): string {
  const value = pascal(name);
  return value.charAt(0).toLowerCase() + value.slice(1);
}

function hexOf(triplet: string): string {
  return hslToHex(parseHsl(triplet));
}

function rgbOf(triplet: string): [number, number, number] {
  return hslToRgb(parseHsl(triplet));
}

/** CSS custom properties for one scheme. Light paints `:root`. Dark paints `.dark`. */
export function toCss(doc: ThemeDocument, colors?: string[]): string {
  const tokens = resolveTheme(doc, colors);
  const selector = doc.scheme === "dark" ? ".dark" : ":root";
  const lines = [`${selector} {`];
  for (const key of TOKEN_KEYS) lines.push(`  ${TOKEN_CSS[key]}: ${tokens[key]};`);
  for (const [alias, key] of Object.entries(ALIAS_CSS)) lines.push(`  ${alias}: ${tokens[key]};`);
  lines.push("}", "");
  return lines.join("\n");
}

export function toScss(doc: ThemeDocument, colors?: string[]): string {
  const tokens = resolveTheme(doc, colors);
  const prefix = slug(doc.name);
  const lines = [`// ${doc.name} (${doc.scheme})`];
  for (const key of TOKEN_KEYS) {
    lines.push(`$${prefix}-${TOKEN_CSS[key].slice(2)}: hsl(${tokens[key]});`);
  }
  lines.push("");
  return lines.join("\n");
}

export function toXaml(doc: ThemeDocument, colors?: string[]): string {
  const tokens = resolveTheme(doc, colors);
  const prefix = pascal(doc.name) + (doc.scheme === "dark" ? "Dark" : "Light");
  const lines = [
    `<ResourceDictionary xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"`,
    `                    xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml">`,
  ];
  for (const key of TOKEN_KEYS) {
    const name = prefix + key.charAt(0).toUpperCase() + key.slice(1);
    lines.push(`  <Color x:Key="${name}">${hexOf(tokens[key])}</Color>`);
    lines.push(`  <SolidColorBrush x:Key="${name}Brush" Color="{StaticResource ${name}}"/>`);
  }
  lines.push("</ResourceDictionary>", "");
  return lines.join("\n");
}

/**
 * dui paints with `ThemeColors` (`ColorRgba`), not a stylesheet.
 * dew is the display list underneath; it has no theme file of its own.
 */
const DUI_FIELDS: { field: string; token: keyof ThemeTokens }[] = [
  { field: "windowBackground", token: "surface0" },
  { field: "controlBackground", token: "surface1" },
  { field: "groupedBackground", token: "surface2" },
  { field: "sidebarBackground", token: "surface2" },
  { field: "toolbarBackground", token: "toolbar1" },
  { field: "label", token: "textPrimary" },
  { field: "secondaryLabel", token: "textMuted" },
  { field: "tertiaryLabel", token: "textMuted" },
  { field: "quaternaryLabel", token: "textMuted" },
  { field: "separator", token: "borderSubtle" },
  { field: "accent", token: "copper" },
  { field: "accentPressed", token: "linkHover" },
  { field: "onAccent", token: "copperInk" },
  { field: "controlBorder", token: "borderStrong" },
  { field: "focusRing", token: "copper" },
  { field: "destructive", token: "statusError" },
  { field: "onDestructive", token: "destructiveForeground" },
  { field: "textFieldBackground", token: "surface1" },
  { field: "searchFieldBackground", token: "surface1" },
  { field: "selectedContentBackground", token: "surface3" },
  { field: "selectedText", token: "textPrimary" },
  { field: "checkboxStroke", token: "borderStrong" },
  { field: "checkboxFill", token: "copper" },
  { field: "switchTrackOff", token: "surface3" },
  { field: "switchTrackOn", token: "copper" },
  { field: "switchThumb", token: "copperInk" },
  { field: "cardBackground", token: "surface1" },
  { field: "cardBorder", token: "borderSubtle" },
  { field: "popoverBackground", token: "surface1" },
  { field: "mutedBackground", token: "surface2" },
  { field: "hoverBackground", token: "surface2" },
  { field: "pressedBackground", token: "surface3" },
  { field: "disabledBackground", token: "surface2" },
  { field: "disabledLabel", token: "textMuted" },
  { field: "success", token: "statusRunning" },
  { field: "warning", token: "statusPush" },
  { field: "backdrop", token: "shadowColor" },
];

export function toDui(doc: ThemeDocument, colors?: string[]): string {
  const tokens = resolveTheme(doc, colors);
  const fn = camel(doc.name) + (doc.scheme === "dark" ? "Dark" : "Light");
  const lines = [
    "import dew.display_list : ColorRgba;",
    "import dui.theme : ThemeColors;",
    "",
    `ThemeColors ${fn}() {`,
    "    ThemeColors theme;",
  ];
  for (const { field, token } of DUI_FIELDS) {
    const [r, g, b] = rgbOf(tokens[token]);
    lines.push(`    theme.${field} = ColorRgba.rgb(${r}, ${g}, ${b});`);
  }
  lines.push("    return theme;", "}", "");
  return lines.join("\n");
}

export function toAndroid(doc: ThemeDocument, colors?: string[]): string {
  const tokens = resolveTheme(doc, colors);
  const prefix = slug(doc.name).replace(/-/g, "_") + "_" + doc.scheme;
  const lines = ["<?xml version=\"1.0\" encoding=\"utf-8\"?>", "<resources>"];
  for (const key of TOKEN_KEYS) {
    const name = `${prefix}_${key.replace(/[A-Z]/g, (letter) => `_${letter.toLowerCase()}`)}`;
    lines.push(`    <color name="${name}">${hexOf(tokens[key])}</color>`);
  }
  lines.push("</resources>", "");
  return lines.join("\n");
}

export function toSwift(doc: ThemeDocument, colors?: string[]): string {
  const tokens = resolveTheme(doc, colors);
  const prefix = camel(doc.name) + (doc.scheme === "dark" ? "Dark" : "Light");
  const lines = ["import SwiftUI", "", "extension Color {"];
  for (const key of TOKEN_KEYS) {
    const [r, g, b] = rgbOf(tokens[key]);
    const name = prefix + key.charAt(0).toUpperCase() + key.slice(1);
    lines.push(
      `    static let ${name} = Color(red: ${(r / 255).toFixed(4)}, green: ${(g / 255).toFixed(4)}, blue: ${(b / 255).toFixed(4)})`,
    );
  }
  lines.push("}", "");
  return lines.join("\n");
}

/** W3C Design Tokens, color type, sRGB hex. */
export function toDtcg(doc: ThemeDocument, colors?: string[]): string {
  const tokens = resolveTheme(doc, colors);
  const tree: Record<string, { $type: "color"; $value: string; $description?: string }> = {};
  for (const key of TOKEN_KEYS) {
    tree[key] = { $type: "color", $value: hexOf(tokens[key]) };
  }
  return JSON.stringify({
    $description: `${doc.name} (${doc.scheme})`,
    ...tree,
  }, null, 2) + "\n";
}

export function convertTheme(doc: ThemeDocument, target: ConvertTarget, colors?: string[]): string {
  switch (target) {
    case "css": return toCss(doc, colors);
    case "scss": return toScss(doc, colors);
    case "xaml": return toXaml(doc, colors);
    case "dui": return toDui(doc, colors);
    case "android": return toAndroid(doc, colors);
    case "swift": return toSwift(doc, colors);
    case "dtcg": return toDtcg(doc, colors);
  }
}
