import { For, Show, createSignal } from "solid-js";
import { CONVERT_TARGETS, convertTheme, type ConvertTarget } from "@devcentr/theme-engine";
import { Button } from "~/components/ui/button";
import { openThemeFile, saveThemeFile } from "../api";
import {
  type ThemeMode,
  darkThemeId,
  deleteCustomTheme,
  documentFor,
  importThemeText,
  lightThemeId,
  selectTheme,
  serializeTheme,
  themeEntries,
  themeTokens,
} from "../lib/theme";
import { cn } from "~/lib/utils";
import GlassStyleControl from "./GlassStyleControl";
import ThemeEditor from "./ThemeEditor";
import ThemeTune from "./ThemeTune";

const CONVERT_EXT: Record<ConvertTarget, string> = {
  css: "css",
  scss: "scss",
  "solid-ui": "css",
  xaml: "xaml",
  dui: "d",
  android: "xml",
  swift: "swift",
  dtcg: "json",
};

function Swatch(props: { id: string }) {
  const tokens = () => themeTokens(props.id);
  const chip = (hsl: string) => <span class="h-8 w-3.5" style={{ background: `hsl(${hsl})` }} />;
  return (
    <Show when={tokens()}>
      {(paint) => (
        <span class="flex shrink-0 overflow-hidden rounded-md border border-border-subtle" aria-hidden="true">
          {chip(paint().surface0)}
          {chip(paint().surface2)}
          {chip(paint().copper)}
          {chip(paint().toolbar2)}
          {chip(paint().toolbar3)}
          {chip(paint().statusRunning)}
          {chip(paint().statusError)}
          {chip(paint().textPrimary)}
        </span>
      )}
    </Show>
  );
}

function ThemeColumn(props: {
  scheme: ThemeMode;
  heading: string;
  selectedId: string;
  onEdit: (id: string) => void;
  onError: (message: string) => void;
  onNotice: (message: string | null) => void;
  pendingDelete: string | null;
  setPendingDelete: (id: string | null) => void;
}) {
  const entries = () => themeEntries().filter((entry) => entry.scheme === props.scheme);

  const onExport = async (id: string) => {
    try {
      const file = documentFor(id);
      const path = await saveThemeFile(`${file.name}.json5`, serializeTheme(file));
      if (path) props.onNotice(`Exported ${file.name}.`);
    } catch (e) {
      props.onError(String(e));
    }
  };

  return (
    <div class="flex min-w-0 flex-col gap-3">
      <h2 class="text-sm font-semibold">{props.heading}</h2>
      <div class="flex flex-col gap-2" role="listbox" aria-label={props.heading}>
        <For each={entries()}>
          {(entry) => (
            <div class="flex items-center gap-2">
              <button
                type="button"
                role="option"
                aria-selected={props.selectedId === entry.id}
                class={cn(
                  "flex h-20 min-w-0 flex-1 items-center gap-3 overflow-hidden rounded-lg border px-3 text-left",
                  props.selectedId === entry.id
                    ? "border-border-strong bg-surface-2"
                    : "border-border-subtle bg-surface-1 hover:bg-surface-2",
                )}
                onClick={() => {
                  selectTheme(entry.id);
                  props.setPendingDelete(null);
                }}
              >
                <Swatch id={entry.id} />
                <span class="min-w-0">
                  <span class="block truncate text-sm font-medium">{entry.name}</span>
                  <span class="mt-0.5 line-clamp-2 text-xs leading-4 text-muted-foreground">{entry.blurb}</span>
                </span>
              </button>
              <div class="flex shrink-0 items-center gap-2">
                <Button variant="outline" size="sm" class="h-10" onClick={() => props.onEdit(entry.id)}>
                  Edit
                </Button>
                <Button variant="outline" size="sm" class="h-10" onClick={() => void onExport(entry.id)}>
                  Export
                </Button>
                <Show when={!entry.builtin}>
                  <Show
                    when={props.pendingDelete === entry.id}
                    fallback={
                      <Button variant="delete" size="sm" class="h-10" onClick={() => props.setPendingDelete(entry.id)}>
                        Delete
                      </Button>
                    }
                  >
                    <Button
                      variant="delete-confirm"
                      size="sm"
                      class="h-10"
                      onClick={() => {
                        deleteCustomTheme(entry.id);
                        props.setPendingDelete(null);
                      }}
                    >
                      Delete {entry.name}
                    </Button>
                    <Button variant="outline" size="sm" class="h-10" onClick={() => props.setPendingDelete(null)}>
                      Cancel
                    </Button>
                  </Show>
                </Show>
              </div>
            </div>
          )}
        </For>
      </div>
    </div>
  );
}

export default function ThemePage(props: { onError: (message: string) => void }) {
  const [editorOpen, setEditorOpen] = createSignal(false);
  const [editingId, setEditingId] = createSignal<string | null>(null);
  const [pendingDelete, setPendingDelete] = createSignal<string | null>(null);
  const [notice, setNotice] = createSignal<string | null>(null);
  const [format, setFormat] = createSignal<ConvertTarget>("css");

  const onImport = async () => {
    try {
      const text = await openThemeFile();
      if (!text) return;
      importThemeText(text);
      setNotice("Imported.");
    } catch (e) {
      props.onError(String(e));
    }
  };

  const onConvert = async (scheme: ThemeMode) => {
    try {
      const id = scheme === "light" ? lightThemeId() : darkThemeId();
      const file = documentFor(id);
      const ext = CONVERT_EXT[format()];
      const path = await saveThemeFile(`${file.name}.${ext}`, convertTheme(file, format()));
      if (path) setNotice(`Exported ${file.name} as ${format()}.`);
    } catch (e) {
      props.onError(String(e));
    }
  };

  return (
    <section class="mx-auto flex max-w-5xl flex-col gap-6">
      <header class="flex flex-wrap items-end justify-between gap-4">
        <div>
          <h1 class="font-display text-2xl font-semibold tracking-tight">Themes</h1>
          <p class="mt-1 max-w-3xl text-sm text-muted-foreground">
            Pick a light theme and a dark theme. They do not have to be a pair. Edit opens every color in that theme, including the ones derived from its inputs, with a preview that stays in view.
          </p>
        </div>
        <GlassStyleControl class="shrink-0" />
      </header>

      <div class="grid gap-6 lg:grid-cols-2">
        <ThemeColumn
          scheme="light"
          heading="Light"
          selectedId={lightThemeId()}
          onEdit={setEditingId}
          onError={props.onError}
          onNotice={setNotice}
          pendingDelete={pendingDelete()}
          setPendingDelete={setPendingDelete}
        />
        <ThemeColumn
          scheme="dark"
          heading="Dark"
          selectedId={darkThemeId()}
          onEdit={setEditingId}
          onError={props.onError}
          onNotice={setNotice}
          pendingDelete={pendingDelete()}
          setPendingDelete={setPendingDelete}
        />
      </div>

      <div class="flex flex-wrap items-end gap-2">
        <Button onClick={() => setEditorOpen(true)}>New theme</Button>
        <Button variant="outline" onClick={() => void onImport()}>
          Import
        </Button>
        <label class="flex flex-col gap-1.5 text-sm font-medium">
          Export for another app
          <select
            class="h-10 rounded-md border border-input bg-surface-1 px-2 text-sm"
            value={format()}
            onChange={(e) => setFormat(e.currentTarget.value as ConvertTarget)}
          >
            <For each={CONVERT_TARGETS}>{(target) => <option value={target.id}>{target.label}</option>}</For>
          </select>
        </label>
        <Button variant="outline" class="h-10" onClick={() => void onConvert("light")}>
          Export light
        </Button>
        <Button variant="outline" class="h-10" onClick={() => void onConvert("dark")}>
          Export dark
        </Button>
      </div>

      <Show when={notice()}>
        <p role="status" class="text-sm text-muted-foreground">
          {notice()}
        </p>
      </Show>

      <ThemeEditor open={editorOpen()} onOpenChange={setEditorOpen} onError={props.onError} />
      <ThemeTune id={editingId()} onOpenChange={(open) => { if (!open) setEditingId(null); }} />
    </section>
  );
}
