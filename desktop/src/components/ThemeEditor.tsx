import { For, Show, createMemo, createSignal, type JSX } from "solid-js";
import { Button } from "~/components/ui/button";
import {
  Dialog,
  DialogBody,
  DialogContent,
  DialogDescription,
  DialogHeader,
  DialogTitle,
  StableOptionPanel,
  StableOptionPanels,
} from "~/components/ui/dialog";
import { TextField, TextFieldInput, TextFieldLabel } from "~/components/ui/text-field";
import { openUrl, publishThemeDiscussion, saveThemeFile } from "../api";
import {
  DUO_PATTERNS,
  SOLO_PATTERNS,
  hslToHex,
  parseHex,
  solidUiPreviewVars,
  serializeTheme,
  type DuoPattern,
  type SoloPattern,
  type ThemeDocument,
  type ThemeTokens,
  generateDuo,
  generateSolo,
} from "@devcentr/theme-engine";
import { discussionBody, saveCustomTheme } from "../lib/theme";
import { cn } from "~/lib/utils";

function Swatch(props: { tokens: ThemeTokens }) {
  const chip = (hsl: string) => <span class="h-8 w-3.5" style={{ background: `hsl(${hsl})` }} />;
  return (
    <span class="flex shrink-0 overflow-hidden rounded-md border border-border-subtle" aria-hidden="true">
      {chip(props.tokens.surface0)}
      {chip(props.tokens.copper)}
      {chip(props.tokens.surface2)}
      {chip(props.tokens.textPrimary)}
    </span>
  );
}

function ModePreview(props: { label: string; tokens: ThemeTokens; scheme: "light" | "dark" }) {
  const style = () => ({ ...solidUiPreviewVars(props.tokens), "color-scheme": props.scheme }) as JSX.CSSProperties;
  return (
    <div style={style()} class="min-w-0 flex-1">
      <div class="rounded-lg border border-border bg-background p-3 text-foreground">
        <div class="text-xs font-medium text-muted-foreground">{props.label}</div>
        <div class="mt-2 rounded-md border border-border bg-card p-3 shadow-tile">
          <div class="text-sm font-semibold">Card title</div>
          <p class="mt-0.5 text-xs text-muted-foreground">Secondary text on a panel.</p>
          <a href="#theme-preview" class="mt-1 inline-block text-xs" onClick={(e) => e.preventDefault()}>
            A link
          </a>
          <div class="mt-3 flex flex-wrap gap-2">
            <span class="inline-flex h-9 items-center rounded-md bg-primary px-3 text-sm font-medium text-primary-foreground">Primary</span>
            <span class="inline-flex h-9 items-center rounded-md bg-status-running/15 px-3 text-sm font-medium text-status-running">Running</span>
          </div>
        </div>
      </div>
    </div>
  );
}

export default function ThemeEditor(props: {
  open: boolean;
  onOpenChange: (open: boolean) => void;
  onError: (message: string) => void;
}) {
  const [name, setName] = createSignal("Custom");
  const [duo, setDuo] = createSignal(false);
  const [base, setBase] = createSignal("#2563eb");
  const [ground, setGround] = createSignal("#243044");
  const [accent, setAccent] = createSignal("#c4622d");
  const [soloPattern, setSoloPattern] = createSignal<SoloPattern>("neutral");
  const [duoPattern, setDuoPattern] = createSignal<DuoPattern>("ground-accent");
  const [notice, setNotice] = createSignal<string | null>(null);
  const [confirmPublish, setConfirmPublish] = createSignal(false);
  const [busy, setBusy] = createSignal(false);

  const baseParsed = () => parseHex(base());
  const groundParsed = () => parseHex(ground());
  const accentParsed = () => parseHex(accent());
  const soloGraySeed = () => (baseParsed()?.s ?? 0) < 8;
  const duoGraySeed = () => (groundParsed()?.s ?? 0) < 8 && (accentParsed()?.s ?? 0) < 8;

  const soloSuggestions = createMemo(() => {
    if (!baseParsed()) return [];
    return SOLO_PATTERNS.map((pattern) => {
      const modes = generateSolo(pattern.id, base());
      return modes ? { ...pattern, modes } : null;
    }).filter((item): item is NonNullable<typeof item> => item !== null);
  });

  const duoSuggestions = createMemo(() => {
    if (!groundParsed() || !accentParsed()) return [];
    return DUO_PATTERNS.map((pattern) => {
      const modes = generateDuo(pattern.id, ground(), accent());
      return modes ? { ...pattern, modes } : null;
    }).filter((item): item is NonNullable<typeof item> => item !== null);
  });

  const selected = () => {
    if (duo()) {
      return duoSuggestions().find((item) => item.id === duoPattern()) ?? duoSuggestions()[0] ?? null;
    }
    return soloSuggestions().find((item) => item.id === soloPattern()) ?? soloSuggestions()[0] ?? null;
  };

  const docs = (): { light: ThemeDocument; dark: ThemeDocument } | null => {
    const pick = selected();
    const themeName = name().trim();
    if (!pick || !themeName) return null;
    const pattern = duo() ? duoPattern() : soloPattern();
    const colors = (duo() ? [ground(), accent()] : [base()]).map((color) => hslToHex(parseHex(color)!));
    const make = (scheme: "light" | "dark"): ThemeDocument => ({
      themeEngine: 1,
      name: themeName,
      scheme,
      recipe: { pattern, colors },
      authoredColors: colors,
      tokens: pick.modes[scheme],
    });
    return { light: make("light"), dark: make("dark") };
  };

  const requireDocs = () => {
    if (!name().trim()) {
      setNotice("Name the theme first.");
      return null;
    }
    const next = docs();
    if (!next) {
      setNotice("Enter a color first.");
      return null;
    }
    setNotice(null);
    return next;
  };

  const onSave = (which: "light" | "dark" | "both") => {
    const next = requireDocs();
    if (!next) return;
    if (which !== "dark") saveCustomTheme(next.light);
    if (which !== "light") saveCustomTheme(next.dark);
    setNotice(which === "both" ? `Saved ${name().trim()}.` : `Saved the ${which} theme.`);
    props.onOpenChange(false);
  };

  const onExport = async (scheme: "light" | "dark") => {
    const next = requireDocs();
    if (!next) return;
    const doc = next[scheme];
    setBusy(true);
    try {
      const path = await saveThemeFile(`${doc.name}-${scheme}.json5`, serializeTheme(doc));
      if (path) setNotice(`Exported the ${scheme} theme.`);
    } catch (e) {
      props.onError(String(e));
    } finally {
      setBusy(false);
    }
  };

  const onPublish = async (scheme: "light" | "dark") => {
    const next = requireDocs();
    if (!next) return;
    const doc = next[scheme];
    setBusy(true);
    try {
      saveCustomTheme(doc);
      const url = await publishThemeDiscussion(`Theme: ${doc.name} (${scheme})`, discussionBody(doc));
      setConfirmPublish(false);
      setNotice(`Published the ${scheme} theme.`);
      if (url) await openUrl(url);
    } catch (e) {
      props.onError(String(e));
    } finally {
      setBusy(false);
    }
  };

  const colorField = (label: string, value: () => string, set: (v: string) => void) => (
    <div class="flex items-end gap-2">
      <label class="flex flex-col gap-1.5 text-sm font-medium">
        {label}
        <input
          type="color"
          class="h-10 w-14 cursor-pointer rounded-md border border-input bg-surface-1 p-1"
          value={parseHex(value()) ? hslToHex(parseHex(value())!) : "#000000"}
          onInput={(e) => set(e.currentTarget.value)}
        />
      </label>
      <TextField class="w-32" value={value()} onChange={set}>
        <TextFieldLabel class="sr-only">{label} hex</TextFieldLabel>
        <TextFieldInput spellcheck={false} class="font-mono" autocomplete="off" />
      </TextField>
    </div>
  );

  return (
    <Dialog open={props.open} onOpenChange={props.onOpenChange}>
      <DialogContent class="max-w-3xl">
        <DialogHeader class="shrink-0">
          <DialogTitle>New theme</DialogTitle>
          <DialogDescription>
            Pick one color, or two. Each pattern builds a light theme and a dark theme. Save both, or save just one. They stay separate.
          </DialogDescription>
        </DialogHeader>

        <DialogBody>
          <TextField value={name()} onChange={setName}>
            <TextFieldLabel>Theme name</TextFieldLabel>
            <TextFieldInput autocomplete="off" />
          </TextField>

          <div role="group" aria-label="How many colors" class="inline-flex w-fit rounded-md border border-border-subtle p-0.5">
            <button
              type="button"
              class={cn("h-9 rounded px-3 text-sm", !duo() ? "bg-surface-3 text-foreground" : "text-muted-foreground")}
              aria-pressed={!duo()}
              onClick={() => {
                setDuo(false);
                setConfirmPublish(false);
              }}
            >
              One color
            </button>
            <button
              type="button"
              class={cn("h-9 rounded px-3 text-sm", duo() ? "bg-surface-3 text-foreground" : "text-muted-foreground")}
              aria-pressed={duo()}
              onClick={() => {
                setDuo(true);
                setConfirmPublish(false);
              }}
            >
              Two colors
            </button>
          </div>

          <StableOptionPanels scope="mode" active={duo() ? "duo" : "solo"}>
            <StableOptionPanel value="solo" class="flex flex-col gap-4">
              <div class="flex flex-wrap gap-4">
                {colorField("Base color", base, (v) => {
                  setBase(v);
                  setConfirmPublish(false);
                })}
              </div>

              <Show when={soloGraySeed()}>
                <p class="text-xs text-muted-foreground">
                  This color has almost no hue, so the patterns stay gray. Pick a stronger color to see them differ.
                </p>
              </Show>

              <div class="grid gap-2 sm:grid-cols-2" role="listbox" aria-label="Palette patterns">
                <For each={soloSuggestions()}>
                  {(item) => (
                    <button
                      type="button"
                      role="option"
                      aria-selected={soloPattern() === item.id}
                      class={cn(
                        "flex min-h-10 items-start gap-3 rounded-lg border p-3 text-left",
                        soloPattern() === item.id
                          ? "border-border-strong bg-surface-2"
                          : "border-border-subtle bg-surface-1 hover:bg-surface-2",
                      )}
                      onClick={() => {
                        setSoloPattern(item.id);
                        setConfirmPublish(false);
                      }}
                    >
                      <Swatch tokens={item.modes.light} />
                      <span class="min-w-0">
                        <span class="block text-sm font-medium">{item.name}</span>
                        <span class="block text-xs text-muted-foreground">{item.blurb}</span>
                      </span>
                    </button>
                  )}
                </For>
              </div>
            </StableOptionPanel>

            <StableOptionPanel value="duo" class="flex flex-col gap-4">
              <div class="flex flex-wrap gap-4">
                {colorField("Ground", ground, setGround)}
                {colorField("Accent", accent, setAccent)}
              </div>

              <Show when={duoGraySeed()}>
                <p class="text-xs text-muted-foreground">
                  This color has almost no hue, so the patterns stay gray. Pick a stronger color to see them differ.
                </p>
              </Show>

              <div class="grid gap-2 sm:grid-cols-2" role="listbox" aria-label="Palette patterns">
                <For each={duoSuggestions()}>
                  {(item) => (
                    <button
                      type="button"
                      role="option"
                      aria-selected={duoPattern() === item.id}
                      class={cn(
                        "flex min-h-10 items-start gap-3 rounded-lg border p-3 text-left",
                        duoPattern() === item.id
                          ? "border-border-strong bg-surface-2"
                          : "border-border-subtle bg-surface-1 hover:bg-surface-2",
                      )}
                      onClick={() => {
                        setDuoPattern(item.id);
                        setConfirmPublish(false);
                      }}
                    >
                      <Swatch tokens={item.modes.light} />
                      <span class="min-w-0">
                        <span class="block text-sm font-medium">{item.name}</span>
                        <span class="block text-xs text-muted-foreground">{item.blurb}</span>
                      </span>
                    </button>
                  )}
                </For>
              </div>
            </StableOptionPanel>
          </StableOptionPanels>

          <Show when={selected()}>
            {(pick) => (
              <div class="flex flex-col gap-2 sm:flex-row">
                <ModePreview label="Light" tokens={pick().modes.light} scheme="light" />
                <ModePreview label="Dark" tokens={pick().modes.dark} scheme="dark" />
              </div>
            )}
          </Show>

          <Show when={notice()}>
            <p role="status" class="text-sm text-muted-foreground">
              {notice()}
            </p>
          </Show>
        </DialogBody>

        <div class="shrink-0">
          <Show
            when={confirmPublish()}
            fallback={
              <div class="flex flex-wrap gap-2">
                <Button onClick={() => onSave("both")} disabled={busy()}>
                  Save both
                </Button>
                <Button variant="outline" onClick={() => onSave("light")} disabled={busy()}>
                  Save light
                </Button>
                <Button variant="outline" onClick={() => onSave("dark")} disabled={busy()}>
                  Save dark
                </Button>
                <Button variant="outline" onClick={() => void onExport("light")} disabled={busy()}>
                  Export light
                </Button>
                <Button variant="outline" onClick={() => void onExport("dark")} disabled={busy()}>
                  Export dark
                </Button>
                <Button variant="outline" onClick={() => setConfirmPublish(true)} disabled={busy()}>
                  Publish
                </Button>
              </div>
            }
          >
            <div class="rounded-lg border border-border-subtle bg-surface-2 p-3">
              <p class="text-sm">
                Publish <span class="font-medium">{name().trim() || "this theme"}</span> to the Rundock discussions on GitHub? Each post is one scheme, and the file is public.
              </p>
              <div class="mt-3 flex flex-wrap gap-2">
                <Button onClick={() => void onPublish("light")} disabled={busy()}>
                  {busy() ? "Publishing…" : "Publish light"}
                </Button>
                <Button onClick={() => void onPublish("dark")} disabled={busy()}>
                  {busy() ? "Publishing…" : "Publish dark"}
                </Button>
                <Button variant="outline" onClick={() => setConfirmPublish(false)} disabled={busy()}>
                  Cancel
                </Button>
              </div>
            </div>
          </Show>
        </div>
      </DialogContent>
    </Dialog>
  );
}
