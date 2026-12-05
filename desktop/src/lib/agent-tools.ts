import { parseHex } from "./color";
import { activeThemeId, clearPrimary, selectTheme, setPrimary, theme, themePacks } from "./theme";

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
    description: "List Rundock theme names and which theme and light or dark half are active.",
    inputSchema: { type: "object", properties: {} },
    execute: () =>
      JSON.stringify({
        active: activeThemeId(),
        mode: theme(),
        themes: themePacks().map((pack) => ({ id: pack.id, name: pack.name, builtin: pack.builtin })),
      }),
  });

  mc.registerTool({
    name: "apply_theme",
    description: "Switch the Rundock desktop to a saved theme by id.",
    inputSchema: { type: "object", properties: { id: { type: "string" } }, required: ["id"] },
    execute: ({ id }) => JSON.stringify({ ok: selectTheme(String(id ?? "")), active: activeThemeId() }),
  });

  mc.registerTool({
    name: "set_theme_primary",
    description: "Set the active theme's primary color from a hex value. Pass an empty hex to restore the theme's own primary.",
    inputSchema: { type: "object", properties: { hex: { type: "string" } }, required: ["hex"] },
    execute: ({ hex }) => {
      const value = String(hex ?? "").trim();
      if (!value) {
        clearPrimary();
        return JSON.stringify({ ok: true, primary: null });
      }
      if (!parseHex(value)) return JSON.stringify({ ok: false, error: "Pass a hex color such as #336699." });
      setPrimary(value);
      return JSON.stringify({ ok: true, primary: value });
    },
  });
}
