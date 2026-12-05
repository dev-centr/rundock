import { For, Show, createEffect, createSignal } from "solid-js";
import { Button } from "~/components/ui/button";
import { TextField, TextFieldInput, TextFieldLabel } from "~/components/ui/text-field";
import { openThemeFile, saveThemeFile } from "../api";
import { parseHex } from "../lib/color";
import {
  activePrimaryHex,
  activeTheme,
  activeThemeId,
  clearPrimary,
  deleteCustomTheme,
  documentFor,
  hasPrimaryOverride,
  importThemeText,
  selectTheme,
  setPrimary,
  themePacks,
} from "../lib/theme";
import { type ThemeTokens, serializeTheme } from "../lib/theme-packs";
import { cn } from "~/lib/utils";
import ThemeEditor from "./ThemeEditor";

function Swatch(props: { light: ThemeTokens; dark: ThemeTokens }) {
  const chip = (hsl: string) => <span class="h-8 w-3.5" style={{ background: `hsl(${hsl})` }} />;
  return (
    <span class="flex shrink-0 overflow-hidden rounded-md border border-border-subtle" aria-hidden="true">
      {chip(props.light.surface0)}
      {chip(props.light.copper)}
      {chip(props.dark.surface0)}
      {chip(props.dark.copper)}
    </span>
  );
}

export default function ThemePage(props: { onError: (message: string) => void }) {
  const [editorOpen, setEditorOpen] = createSignal(false);
  const [pendingDelete, setPendingDelete] = createSignal<string | null>(null);
  const [notice, setNotice] = createSignal<string | null>(null);
  const [hexText, setHexText] = createSignal(activePrimaryHex());

  createEffect(() => setHexText(activePrimaryHex()));

  const syncHex = () => setHexText(activePrimaryHex());

  const applyHex = (value: string) => {
    setHexText(value);
    if (parseHex(value)) setPrimary(value);
  };

  const onExport = async (id: string) => {
    try {
      const file = documentFor(id);
      const path = await saveThemeFile(`${file.name}.json5`, serializeTheme(file));
      if (path) setNotice(`Exported ${file.name}.`);
    } catch (e) {
      props.onError(String(e));
    }
  };

  const onImport = async () => {
    try {
      const text = await openThemeFile();
      if (!text) return;
      const id = importThemeText(text);
      selectTheme(id);
      syncHex();
      setNotice("Imported.");
    } catch (e) {
      props.onError(String(e));
    }
  };

  return (
    <section class="mx-auto flex max-w-3xl flex-col gap-6">
      <header>
        <h1 class="font-display text-2xl font-semibold tracking-tight">Themes</h1>
        <p class="mt-1 max-w-2xl text-sm text-muted-foreground">
          Each theme is a named pair: a light half and a dark half. The switch at the bottom right chooses which half is on screen.
        </p>
      </header>

      <div class="flex flex-col gap-2" role="listbox" aria-label="Themes">
        <For each={themePacks()}>
          {(pack) => (
            <div class="flex flex-wrap items-stretch gap-2">
              <button
                type="button"
                role="option"
                aria-selected={activeThemeId() === pack.id}
                class={cn(
                  "flex min-h-10 min-w-[16rem] flex-1 items-center gap-3 rounded-lg border px-3 py-2 text-left",
                  activeThemeId() === pack.id
                    ? "border-border-strong bg-surface-2"
                    : "border-border-subtle bg-surface-1 hover:bg-surface-2",
                )}
                onClick={() => {
                  selectTheme(pack.id);
                  syncHex();
                  setPendingDelete(null);
                }}
              >
                <Swatch light={pack.modes.light} dark={pack.modes.dark} />
                <span class="min-w-0">
                  <span class="block text-sm font-medium">{pack.name}</span>
                  <span class="block text-xs text-muted-foreground">{pack.blurb}</span>
                </span>
              </button>
              <Button variant="outline" size="sm" class="h-10" onClick={() => void onExport(pack.id)}>
                Export
              </Button>
              <Show when={!pack.builtin}>
                <Show
                  when={pendingDelete() === pack.id}
                  fallback={
                    <Button variant="delete" size="sm" class="h-10" onClick={() => setPendingDelete(pack.id)}>
                      Delete
                    </Button>
                  }
                >
                  <Button
                    variant="delete-confirm"
                    size="sm"
                    class="h-10"
                    onClick={() => {
                      deleteCustomTheme(pack.id);
                      setPendingDelete(null);
                      syncHex();
                    }}
                  >
                    Delete {pack.name}
                  </Button>
                  <Button variant="outline" size="sm" class="h-10" onClick={() => setPendingDelete(null)}>
                    Cancel
                  </Button>
                </Show>
              </Show>
            </div>
          )}
        </For>
      </div>

      <div class="rounded-lg border border-border-subtle bg-surface-1 p-4 shadow-tile">
        <h2 class="text-sm font-semibold">Primary color</h2>
        <p class="mt-1 max-w-xl text-xs text-muted-foreground">
          Changes the accent of {activeTheme().name}. Surfaces stay as they are. The color shifts when text on the button would be hard to read.
        </p>
        <div class="mt-3 flex flex-wrap items-end gap-3">
          <label class="flex flex-col gap-1.5 text-sm font-medium">
            Primary
            <input
              type="color"
              class="h-10 w-14 cursor-pointer rounded-md border border-input bg-surface-1 p-1"
              value={parseHex(activePrimaryHex()) ? activePrimaryHex() : "#000000"}
              onInput={(e) => applyHex(e.currentTarget.value)}
            />
          </label>
          <TextField
            class="w-36"
            value={hexText()}
            onChange={(value) => {
              setHexText(value);
              if (parseHex(value)) setPrimary(value);
            }}
          >
            <TextFieldLabel class="sr-only">Primary color hex</TextFieldLabel>
            <TextFieldInput spellcheck={false} class="font-mono" autocomplete="off" />
          </TextField>
          <Button
            variant="outline"
            size="sm"
            class="h-10"
            aria-disabled={!hasPrimaryOverride()}
            title={hasPrimaryOverride() ? undefined : `${activeTheme().name} is already using its own primary`}
            onClick={() => {
              if (!hasPrimaryOverride()) {
                setNotice(`${activeTheme().name} is already using its own primary.`);
                return;
              }
              clearPrimary();
              syncHex();
              setNotice(null);
            }}
          >
            Use the theme primary
          </Button>
        </div>
      </div>

      <div class="flex flex-wrap gap-2">
        <Button onClick={() => setEditorOpen(true)}>New theme</Button>
        <Button variant="outline" onClick={() => void onImport()}>
          Import
        </Button>
      </div>

      <Show when={notice()}>
        <p role="status" class="text-sm text-muted-foreground">
          {notice()}
        </p>
      </Show>

      <ThemeEditor
        open={editorOpen()}
        onOpenChange={(open) => {
          setEditorOpen(open);
          if (!open) syncHex();
        }}
        onError={props.onError}
      />
    </section>
  );
}
