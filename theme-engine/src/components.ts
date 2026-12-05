import type { ThemeTokens } from "./tokens";

/**
 * A component specification. It names the parts of a control and which theme
 * token paints each part. It does not name a framework, a stylesheet, or a
 * component kit. solid-ui, dui, and a React kit each bind their own names to
 * these parts.
 */
export interface ComponentPart {
  id: string;
  token: keyof ThemeTokens;
  purpose: string;
}

export interface ComponentSpec {
  id: string;
  purpose: string;
  parts: ComponentPart[];
}

export const COMPONENT_SPECS: ComponentSpec[] = [
  {
    id: "window",
    purpose: "The application ground.",
    parts: [
      { id: "fill", token: "surface0", purpose: "The ground behind everything." },
      { id: "label", token: "textPrimary", purpose: "Primary text." },
      { id: "secondaryLabel", token: "textMuted", purpose: "Secondary text." },
      { id: "tertiaryLabel", token: "textMuted", purpose: "A quieter label. The same token until a theme adds a third text step." },
      { id: "quaternaryLabel", token: "textMuted", purpose: "The quietest label." },
    ],
  },
  {
    id: "card",
    purpose: "A grouped surface that sits on the ground.",
    parts: [
      { id: "fill", token: "surface1", purpose: "The card face." },
      { id: "label", token: "textPrimary", purpose: "Text on the card." },
      { id: "border", token: "borderSubtle", purpose: "The card edge." },
    ],
  },
  {
    id: "popover",
    purpose: "A floating surface.",
    parts: [
      { id: "fill", token: "surface1", purpose: "The popover face." },
      { id: "label", token: "textPrimary", purpose: "Text on the popover." },
    ],
  },
  {
    id: "button",
    purpose: "The main action control.",
    parts: [
      { id: "fill", token: "copper", purpose: "The button face." },
      { id: "label", token: "copperInk", purpose: "Text on the button." },
      { id: "pressed", token: "linkHover", purpose: "The face while pressed." },
      { id: "focus", token: "copper", purpose: "The focus ring." },
    ],
  },
  {
    id: "field",
    purpose: "A text field.",
    parts: [
      { id: "fill", token: "surface1", purpose: "The field face." },
      { id: "border", token: "borderStrong", purpose: "The field outline." },
      { id: "focus", token: "copper", purpose: "The focus ring." },
    ],
  },
  {
    id: "search",
    purpose: "A search field.",
    parts: [
      { id: "fill", token: "surface1", purpose: "The search field face." },
    ],
  },
  {
    id: "selection",
    purpose: "A selected or hovered row.",
    parts: [
      { id: "fill", token: "surface3", purpose: "The selected face." },
      { id: "label", token: "textPrimary", purpose: "Text on the selection." },
      { id: "hover", token: "surface2", purpose: "The face while hovered." },
      { id: "pressed", token: "surface3", purpose: "The face while pressed." },
    ],
  },
  {
    id: "checkbox",
    purpose: "A checkbox.",
    parts: [
      { id: "stroke", token: "borderStrong", purpose: "The box outline." },
      { id: "fill", token: "copper", purpose: "The box when checked." },
    ],
  },
  {
    id: "switch",
    purpose: "A switch.",
    parts: [
      { id: "trackOff", token: "surface3", purpose: "The track when off." },
      { id: "trackOn", token: "copper", purpose: "The track when on." },
      { id: "thumb", token: "copperInk", purpose: "The thumb." },
    ],
  },
  {
    id: "link",
    purpose: "A text link.",
    parts: [
      { id: "label", token: "link", purpose: "The link." },
      { id: "hover", token: "linkHover", purpose: "The link while hovered." },
    ],
  },
  {
    id: "separator",
    purpose: "A divider.",
    parts: [
      { id: "line", token: "borderSubtle", purpose: "The line." },
    ],
  },
  {
    id: "destructive",
    purpose: "An action that removes or fails.",
    parts: [
      { id: "fill", token: "statusError", purpose: "The destructive face." },
      { id: "label", token: "destructiveForeground", purpose: "Text on that face." },
    ],
  },
  {
    id: "status",
    purpose: "Named states. These stay semantic so a failure still reads as one.",
    parts: [
      { id: "running", token: "statusRunning", purpose: "Running." },
      { id: "paused", token: "statusPaused", purpose: "Paused." },
      { id: "stopped", token: "statusStopped", purpose: "Stopped." },
      { id: "push", token: "statusPush", purpose: "Waiting or starting." },
      { id: "error", token: "statusError", purpose: "Failed." },
    ],
  },
  {
    id: "surface",
    purpose: "Inset, disabled, and shadow treatments.",
    parts: [
      { id: "inset", token: "surface2", purpose: "An inset or muted well." },
      { id: "raised", token: "surface1", purpose: "A control sitting on the ground." },
      { id: "disabled", token: "surface2", purpose: "A disabled control." },
      { id: "disabledLabel", token: "textMuted", purpose: "Text on a disabled control." },
      { id: "shadow", token: "shadowColor", purpose: "A shadow or backdrop." },
    ],
  },
  {
    id: "toolbar",
    purpose: "Stacked toolbars. Each level has its own ground, edge, and accent.",
    parts: [
      { id: "level1", token: "toolbar1", purpose: "The first toolbar." },
      { id: "level1Border", token: "toolbar1Border", purpose: "The first toolbar edge." },
      { id: "level2", token: "toolbar2", purpose: "The second toolbar." },
      { id: "level2Border", token: "toolbar2Border", purpose: "The second toolbar edge." },
      { id: "level2Accent", token: "toolbar2Accent", purpose: "Text on the second toolbar." },
      { id: "level3", token: "toolbar3", purpose: "The third toolbar." },
      { id: "level3Border", token: "toolbar3Border", purpose: "The third toolbar edge." },
      { id: "level3Accent", token: "toolbar3Accent", purpose: "Text on the third toolbar." },
    ],
  },
  {
    id: "terminal",
    purpose: "A live output panel.",
    parts: [
      { id: "fill", token: "terminal", purpose: "The panel." },
      { id: "label", token: "terminalForeground", purpose: "Output text." },
      { id: "muted", token: "terminalMuted", purpose: "Quiet output text." },
    ],
  },
  {
    id: "kind",
    purpose: "Marks that distinguish a kind of run.",
    parts: [
      { id: "server", token: "kindServer", purpose: "A server." },
      { id: "folder", token: "kindFolder", purpose: "A folder." },
      { id: "gui", token: "kindGui", purpose: "A windowed app." },
      { id: "run", token: "kindRun", purpose: "A command." },
    ],
  },
];

export function componentById(id: string): ComponentSpec | undefined {
  return COMPONENT_SPECS.find((component) => component.id === id);
}

export function partToken(componentId: string, partId: string): keyof ThemeTokens {
  const part = componentById(componentId)?.parts.find((item) => item.id === partId);
  if (!part) throw new Error(`No component part ${componentId}.${partId}.`);
  return part.token;
}

/** The component specification, in the theme-engine file format. Kits read this. They do not replace it. */
export function serializeComponentSpecs(): string {
  return [
    "// theme-engine component specification. Parts point at theme tokens.",
    "// A kit (solid-ui, dui, a React kit) binds its own names to these parts.",
    JSON.stringify({ themeEngine: 1, kind: "components", components: COMPONENT_SPECS }, null, 2),
    "",
  ].join("\n");
}
