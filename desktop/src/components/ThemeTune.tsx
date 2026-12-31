import { For, Show, createEffect, createSignal, type JSX } from "solid-js";
import {
  TOKEN_GROUPS,
  hslToHex,
  parseHex,
  parseHsl,
  solidUiPreviewVars,
  type ThemeMode,
} from "@devcentr/theme-engine";
import { Button } from "~/components/ui/button";
import { Dialog, DialogContent, DialogDescription, DialogHeader, DialogTitle } from "~/components/ui/dialog";
import { TextField, TextFieldInput, TextFieldLabel } from "~/components/ui/text-field";
import { Tooltip, TooltipContent, TooltipTrigger } from "~/components/ui/tooltip";
import {
  hasInputOverride,
  hasTokenEdits,
  resetTheme,
  setThemeColors,
  setTokenValue,
  themeEntries,
  themeInputColors,
  themeTokens,
} from "../lib/theme";

function Preview(props: { id: string; scheme: ThemeMode }) {
  const style = (): JSX.CSSProperties => {
    const paint = themeTokens(props.id);
    if (!paint) return {};
    return { ...solidUiPreviewVars(paint), "color-scheme": props.scheme };
  };
  return (
    <div style={style()} class="border-y border-border bg-background text-foreground">
      <div class="grid gap-3 p-4 sm:grid-cols-[minmax(0,1fr)_11rem] sm:items-stretch">
        <div class="rounded-md border border-border bg-card p-3 shadow-tile">
          <div class="text-sm font-semibold">Card title</div>
          <p class="mt-0.5 text-xs text-muted-foreground">Secondary text on a panel.</p>
          <a href="#theme-preview" class="mt-1 inline-block text-xs" onClick={(e) => e.preventDefault()}>
            A link
          </a>
          <div class="mt-3 flex flex-wrap gap-2">
            <span class="inline-flex h-9 items-center rounded-md bg-primary px-3 text-sm font-medium text-primary-foreground">Primary</span>
            <span class="inline-flex h-9 items-center rounded-md bg-status-running/15 px-3 text-sm font-medium text-status-running">Running</span>
            <span class="inline-flex h-9 items-center rounded-md bg-status-error/15 px-3 text-sm font-medium text-status-error">Failed</span>
          </div>
        </div>
        <div class="flex flex-col justify-center gap-2 text-xs">
          <div class="rounded-md border border-toolbar-2-border bg-toolbar-2 px-2 py-1.5 font-medium text-toolbar-2-accent">Toolbar</div>
          <div class="rounded-md border border-toolbar-3-border bg-toolbar-3 px-2 py-1.5 font-medium text-toolbar-3-accent">Another toolbar</div>
        </div>
      </div>
    </div>
  );
}

export default function ThemeTune(props: { id: string | null; onOpenChange: (open: boolean) => void }) {
  const entry = () => themeEntries().find((theme) => theme.id === props.id) ?? null;
  const paint = () => (props.id ? themeTokens(props.id) : null);
  const [colorDrafts, setColorDrafts] = createSignal<string[]>([]);
  const [tokenDrafts, setTokenDrafts] = createSignal<Record<string, string>>({});

  createEffect(() => {
    setColorDrafts(props.id ? themeInputColors(props.id) : []);
  });

  createEffect(() => {
    const tokens = paint();
    if (!tokens) return;
    setTokenDrafts((prev) => {
      const next = { ...prev };
      for (const group of TOKEN_GROUPS) {
        for (const item of group.items) {
          const hex = hslToHex(parseHsl(tokens[item.key]));
          const current = prev[item.key];
          if (!current || parseHex(current)) next[item.key] = hex;
        }
      }
      return next;
    });
  });

  const writeInput = (index: number, value: string) => {
    const id = props.id;
    const theme = entry();
    if (!id || !theme) return;
    const next = themeInputColors(id).slice();
    next[index] = value;
    setColorDrafts(next);
    if (next.length === theme.inputs && next.every((color) => parseHex(color))) setThemeColors(id, next);
  };

  const writeToken = (key: (typeof TOKEN_GROUPS)[number]["items"][number]["key"], value: string) => {
    const id = props.id;
    if (!id) return;
    setTokenDrafts((prev) => ({ ...prev, [key]: value }));
    if (parseHex(value)) setTokenValue(id, key, value);
  };

  const dirty = () => (props.id ? hasInputOverride(props.id) || hasTokenEdits(props.id) : false);

  return (
    <Dialog open={props.id != null} onOpenChange={props.onOpenChange}>
      <DialogContent class="flex h-[calc(100vh-2rem)] max-w-4xl flex-col gap-0 !overflow-hidden p-0">
        <Show when={entry()}>
          {(theme) => (
            <>
              <div class="shrink-0 px-6 pb-3 pt-6">
                <DialogHeader>
                  <DialogTitle>Edit {theme().name}</DialogTitle>
                  <DialogDescription>
                    {theme().scheme === "dark" ? "Dark" : "Light"} theme. Input colors rebuild the variables. Every variable stays editable, including the ones that were derived.
                  </DialogDescription>
                </DialogHeader>
                <p class="mt-4 text-xs font-medium text-muted-foreground">Preview</p>
              </div>

              <Preview id={theme().id} scheme={theme().scheme} />

              <div class="flex min-h-0 flex-1 flex-col gap-4 overflow-y-auto px-6 py-4">
                <Show when={theme().inputs > 0}>
                  <div>
                    <h2 class="text-sm font-semibold">Input colors</h2>
                    <div class="mt-2 flex flex-wrap items-end gap-3">
                      <For each={theme().labels}>
                        {(label, index) => (
                          <div class="flex items-end gap-2">
                            <label class="flex flex-col gap-1.5 text-sm font-medium">
                              {label}
                              <input
                                type="color"
                                class="h-10 w-14 cursor-pointer rounded-md border border-input bg-surface-1 p-1"
                                value={parseHex(colorDrafts()[index()] ?? "") ? colorDrafts()[index()] : "#000000"}
                                onInput={(e) => writeInput(index(), e.currentTarget.value)}
                              />
                            </label>
                            <TextField class="w-32" value={colorDrafts()[index()] ?? ""} onChange={(value) => writeInput(index(), value)}>
                              <TextFieldLabel class="sr-only">{label} hex</TextFieldLabel>
                              <TextFieldInput spellcheck={false} class="font-mono" autocomplete="off" />
                            </TextField>
                          </div>
                        )}
                      </For>
                    </div>
                  </div>
                </Show>

                <div class="flex flex-col gap-4">
                  <For each={TOKEN_GROUPS}>
                    {(group) => (
                      <section>
                        <h2 class="text-sm font-semibold">{group.label}</h2>
                        <div class="mt-2 grid gap-3 sm:grid-cols-2">
                          <For each={group.items}>
                            {(item) => (
                              <div class="flex items-end gap-2">
                                <label class="flex min-w-0 flex-1 flex-col gap-1.5 text-sm font-medium">
                                  {item.label}
                                  <input
                                    type="color"
                                    class="h-10 w-full cursor-pointer rounded-md border border-input bg-surface-1 p-1"
                                    value={parseHex(tokenDrafts()[item.key] ?? "") ? tokenDrafts()[item.key] : "#000000"}
                                    onInput={(e) => writeToken(item.key, e.currentTarget.value)}
                                  />
                                </label>
                                <TextField class="w-28" value={tokenDrafts()[item.key] ?? ""} onChange={(value) => writeToken(item.key, value)}>
                                  <TextFieldLabel class="sr-only">{item.label} hex</TextFieldLabel>
                                  <TextFieldInput spellcheck={false} class="font-mono" autocomplete="off" />
                                </TextField>
                              </div>
                            )}
                          </For>
                        </div>
                      </section>
                    )}
                  </For>
                </div>

                <Tooltip disabled={dirty()}>
                  <TooltipTrigger
                    as={Button}
                    variant="outline"
                    aria-disabled={!dirty()}
                    onClick={() => {
                      if (!props.id || !dirty()) return;
                      resetTheme(props.id);
                    }}
                  >
                    Use the theme colors
                  </TooltipTrigger>
                  <TooltipContent>{`${theme().name} is already using its own colors`}</TooltipContent>
                </Tooltip>
              </div>
            </>
          )}
        </Show>
      </DialogContent>
    </Dialog>
  );
}
