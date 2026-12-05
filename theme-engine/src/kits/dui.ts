import { partToken } from "../components";
import type { ThemeTokens } from "../tokens";

/**
 * dui paints with `ThemeColors`. dew is the display list under it and has no
 * theme file. Each field is one component part from the specification.
 */
export interface DuiField {
  field: string;
  component: string;
  part: string;
}

export const DUI_FIELDS: DuiField[] = [
  { field: "windowBackground", component: "window", part: "fill" },
  { field: "controlBackground", component: "surface", part: "raised" },
  { field: "groupedBackground", component: "surface", part: "inset" },
  { field: "sidebarBackground", component: "surface", part: "inset" },
  { field: "toolbarBackground", component: "toolbar", part: "level1" },
  { field: "label", component: "window", part: "label" },
  { field: "secondaryLabel", component: "window", part: "secondaryLabel" },
  { field: "tertiaryLabel", component: "window", part: "tertiaryLabel" },
  { field: "quaternaryLabel", component: "window", part: "quaternaryLabel" },
  { field: "separator", component: "separator", part: "line" },
  { field: "accent", component: "button", part: "fill" },
  { field: "accentPressed", component: "button", part: "pressed" },
  { field: "onAccent", component: "button", part: "label" },
  { field: "controlBorder", component: "field", part: "border" },
  { field: "focusRing", component: "button", part: "focus" },
  { field: "destructive", component: "destructive", part: "fill" },
  { field: "onDestructive", component: "destructive", part: "label" },
  { field: "textFieldBackground", component: "field", part: "fill" },
  { field: "searchFieldBackground", component: "search", part: "fill" },
  { field: "selectedContentBackground", component: "selection", part: "fill" },
  { field: "selectedText", component: "selection", part: "label" },
  { field: "checkboxStroke", component: "checkbox", part: "stroke" },
  { field: "checkboxFill", component: "checkbox", part: "fill" },
  { field: "switchTrackOff", component: "switch", part: "trackOff" },
  { field: "switchTrackOn", component: "switch", part: "trackOn" },
  { field: "switchThumb", component: "switch", part: "thumb" },
  { field: "cardBackground", component: "card", part: "fill" },
  { field: "cardBorder", component: "card", part: "border" },
  { field: "popoverBackground", component: "popover", part: "fill" },
  { field: "mutedBackground", component: "surface", part: "inset" },
  { field: "hoverBackground", component: "selection", part: "hover" },
  { field: "pressedBackground", component: "selection", part: "pressed" },
  { field: "disabledBackground", component: "surface", part: "disabled" },
  { field: "disabledLabel", component: "surface", part: "disabledLabel" },
  { field: "success", component: "status", part: "running" },
  { field: "warning", component: "status", part: "push" },
  { field: "backdrop", component: "surface", part: "shadow" },
];

export function duiToken(field: DuiField): keyof ThemeTokens {
  return partToken(field.component, field.part);
}
