import { parseHex } from "@devcentr/theme-engine";
import {
  clearThemeColors,
  darkThemeId,
  lightThemeId,
  selectTheme,
  setThemeColors,
  theme,
  themeEntries,
  themeInputColors,
} from "./theme";

interface WebMcpTool {
  name: string;
  description: string;
  inputSchema: Record<string, unknown>;
  execute: (args: Record<string, unknown>) => Promise<string> | string;
}

/** Feature-detected WebMCP tools for the theme page. No-op when the browser has no model context. */
export function registerThemeTools() {
  const mc = (document as Document & { modelContext?: { registerTool: (tool: WebMcpTool) => void } }).modelContext;
  if (!mc) return;

  mc.registerTool({
    name: "list_themes",
    description: "List Rundock themes. Light and dark are selected separately.",
    inputSchema: { type: "object", properties: {} },
    execute: () =>
      JSON.stringify({
        lightId: lightThemeId(),
        darkId: darkThemeId(),
        mode: theme(),
        themes: themeEntries().map((entry) => ({
          id: entry.id,
          name: entry.name,
          scheme: entry.scheme,
          builtin: entry.builtin,
          inputs: entry.inputs,
        })),
      }),
  });

  mc.registerTool({
    name: "apply_theme",
    description: "Select a theme for the slot that matches its scheme. A light theme sets the light slot. A dark theme sets the dark slot.",
    inputSchema: { type: "object", properties: { id: { type: "string" } }, required: ["id"] },
    execute: ({ id }) =>
      JSON.stringify({
        ok: selectTheme(String(id ?? "")),
        lightId: lightThemeId(),
        darkId: darkThemeId(),
      }),
  });

  mc.registerTool({
    name: "set_theme_inputs",
    description: "Set the input colors of a theme that derives its palette. Pass one hex color, or two, matching that theme. Pass an empty list to restore the theme's own colors. A fixed theme has no inputs.",
    inputSchema: {
      type: "object",
      properties: {
        id: { type: "string" },
        colors: { type: "array", items: { type: "string" } },
      },
      required: ["id", "colors"],
    },
    execute: ({ id, colors }) => {
      const themeId = String(id ?? "");
      const list = Array.isArray(colors) ? colors.map((color) => String(color)) : [];
      if (!list.length || list.every((color) => !color.trim())) {
        clearThemeColors(themeId);
        return JSON.stringify({ ok: true, colors: themeInputColors(themeId) });
      }
      if (list.some((color) => !parseHex(color))) {
        return JSON.stringify({ ok: false, error: "Pass hex colors such as #336699." });
      }
      const ok = setThemeColors(themeId, list);
      return JSON.stringify({ ok, colors: themeInputColors(themeId) });
    },
  });
}
