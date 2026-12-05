import { For, Show, createEffect, createSignal } from "solid-js";
import { CONVERT_TARGETS, convertTheme, type ConvertTarget } from "@devcentr/theme-engine";
import { Button } from "~/components/ui/button";
import { TextField, TextFieldInput, TextFieldLabel } from "~/components/ui/text-field";
import { openThemeFile, saveThemeFile } from "../api";
import { parseHex } from "@devcentr/theme-engine";
import {
  type ThemeEntry,
  type ThemeMode,
  clearThemeColors,
  darkThemeId,
  deleteCustomTheme,
  documentFor,
  hasInputOverride,
  importThemeText,
  lightThemeId,
  selectTheme,
  serializeTheme,
  setThemeColors,
  themeEntries,
  themeInputColors,
  themeTokens,
} from "../lib/theme";
import { cn } from "~/lib/utils";
import ThemeEditor from "./ThemeEditor";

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
          {chip(paint().copper)}
          {chip(paint().surface2)}
          {chip(paint().textPrimary)}
        </span>
      )}
    </Show>
  );
}

function ColorInputs(props: { entry: ThemeEntry; onNotice: (message: string | null) => void }) {
  const colors = () => themeInputColors(props.entry.id);
  const [drafts, setDrafts] = createSignal<string[]>([]);
  createEffect(() => setDrafts(colors()));

  const write = (index: number, value: string) => {
    const next = colors().slice();
    next[index] = value;
    setDrafts(next);
    if (next.every((color) => parseHex(color))) setThemeColors(props.entry.id, next);
  };

  return (
    <div class="rounded-lg border border-border-subtle bg-surface-1 p-4 shadow-tile">
      <h2 class="text-sm font-semibold">
        {props.entry.inputs === 1 ? "Main color" : "Input colors"}
      </h2>
      <p class="mt-1 text-xs text-muted-foreground">
        {props.entry.name} derives its palette from {props.entry.inputs === 1 ? "this color" : "these colors"}. Changing {props.entry.inputs === 1 ? "it" : "them"} rebuilds this theme.
      </p>
      <div class="mt-3 flex flex-wrap items-end gap-3">
        <For each={props.entry.labels}>
          {(label, index) => (
            <>
              <label class="flex flex-col gap-1.5 text-sm font-medium">
                {label}
                <input
                  type="color"
                  class="h-10 w-14 cursor-pointer rounded-md border border-input bg-surface-1 p-1"
                  value={parseHex(colors()[index()] ?? "") ? colors()[index()] : "#000000"}
                  onInput={(e) => write(index(), e.currentTarget.value)}
                />
              </label>
              <TextField class="w-36" value={drafts()[index()] ?? ""} onChange={(value) => write(index(), value)}>
                <TextFieldLabel class="sr-only">{label} hex</TextFieldLabel>
                <TextFieldInput spellcheck={false} class="font-mono" autocomplete="off" />
              </TextField>
            </>
          )}
        </For>
        <Button
          variant="outline"
          size="sm"
          class="h-10"
          aria-disabled={!hasInputOverride(props.entry.id)}
          title={hasInputOverride(props.entry.id) ? undefined : `${props.entry.name} is already using its own colors`}
          onClick={() => {
            if (!hasInputOverride(props.entry.id)) {
              props.onNotice(`${props.entry.name} is already using its own colors.`);
              return;
            }
            clearThemeColors(props.entry.id);
            props.onNotice(null);
          }}
        >
          Use the theme colors
        </Button>
      </div>
    </div>
  );
}

function ThemeColumn(props: {
  scheme: ThemeMode;
  heading: string;
  selectedId: string;
  onError: (message: string) => void;
  onNotice: (message: string | null) => void;
  pendingDelete: string | null;
  setPendingDelete: (id: string | null) => void;
}) {
  const entries = () => themeEntries().filter((entry) => entry.scheme === props.scheme);
  const selected = () => entries().find((entry) => entry.id === props.selectedId) ?? null;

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
            <div class="flex flex-wrap items-stretch gap-2">
              <button
                type="button"
                role="option"
                aria-selected={props.selectedId === entry.id}
                class={cn(
                  "flex min-h-10 min-w-[12rem] flex-1 items-center gap-3 rounded-lg border px-3 py-2 text-left",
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
                  <span class="block text-sm font-medium">{entry.name}</span>
                  <span class="block text-xs text-muted-foreground">{entry.blurb}</span>
                </span>
              </button>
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
          )}
        </For>
      </div>
      <Show when={selected()?.inputs}>
        <ColorInputs entry={selected()!} onNotice={props.onNotice} />
      </Show>
    </div>
  );
}

export default function ThemePage(props: { onError: (message: string) => void }) {
  const [editorOpen, setEditorOpen] = createSignal(false);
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
      <header>
        <h1 class="font-display text-2xl font-semibold tracking-tight">Themes</h1>
        <p class="mt-1 max-w-3xl text-sm text-muted-foreground">
          Pick a light theme and a dark theme. They do not have to be a pair. The switch at the bottom right chooses which one is on screen.
          A theme that is built from a color shows that color here, and changing it rebuilds the palette.
        </p>
      </header>

      <div class="grid gap-6 lg:grid-cols-2">
        <ThemeColumn
          scheme="light"
          heading="Light"
          selectedId={lightThemeId()}
          onError={props.onError}
          onNotice={setNotice}
          pendingDelete={pendingDelete()}
          setPendingDelete={setPendingDelete}
        />
        <ThemeColumn
          scheme="dark"
          heading="Dark"
          selectedId={darkThemeId()}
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
    </section>
  );
}
