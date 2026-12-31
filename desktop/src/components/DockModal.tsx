import { For, Show, createSignal, type JSX } from "solid-js";
import { open as pickFolder } from "@tauri-apps/plugin-dialog";
import { Button } from "~/components/ui/button";
import { Checkbox } from "~/components/ui/checkbox";
import {
  Dialog,
  DialogBody,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
  StableHeightSlot,
  StableOptionPanel,
  StableOptionPanels,
} from "~/components/ui/dialog";
import { Tabs, TabsList, TabsTrigger } from "~/components/ui/tabs";
import { TextField, TextFieldDescription, TextFieldInput, TextFieldLabel } from "~/components/ui/text-field";
import { Tip } from "~/components/ui/tooltip";
import { Card, Kind, ensureCard, splitCommand } from "../api";
import { retainArchived } from "../store";

const kinds: { kind: Kind; label: string; hint: string }[] = [
  { kind: "server", label: "Server", hint: "A dev server: pnpm dev, dub run, flutter run…" },
  { kind: "folder-server", label: "Folder", hint: "Serve a built folder (Antora, static output) with live reload." },
  { kind: "gui", label: "GUI app", hint: "A desktop app session you want to keep around." },
  { kind: "cli-run", label: "CLI run", hint: "A one-shot command or a silent multi-step test/benchmark battery." },
];

interface DraftStep {
  id: number;
  label: string;
  command: string;
  cwd: string;
}

function isSingleColumnGrid(el: HTMLElement | undefined): boolean {
  if (!el) return false;
  const cols = getComputedStyle(el).gridTemplateColumns.trim();
  if (!cols || cols === "none") return true;
  return cols.split(/\s+/).length <= 1;
}

function FolderField(props: {
  label: string;
  value: string;
  onChange: (v: string) => void;
  placeholder: string;
  description?: string;
  descriptionSlot?: JSX.Element;
}) {
  const browse = async () => {
    const picked = await pickFolder({ directory: true, multiple: false });
    if (typeof picked === "string") props.onChange(picked);
  };
  return (
    <TextField value={props.value} onChange={props.onChange} class="gap-0">
      <div class="flex flex-col gap-1.5">
        <TextFieldLabel>{props.label}</TextFieldLabel>
        <div class="flex gap-2">
          <TextFieldInput class="font-mono text-sm" placeholder={props.placeholder} spellcheck={false} />
          <Button type="button" variant="outline" onClick={browse}>
            Browse…
          </Button>
        </div>
      </div>
      <Show when={props.description}>
        <TextFieldDescription class="pt-1.5">{props.description}</TextFieldDescription>
      </Show>
      {props.descriptionSlot}
    </TextField>
  );
}

export default function DockModal(props: { open: boolean; onOpenChange: (o: boolean) => void; onDocked: (c: Card) => void }) {
  const [kind, setKind] = createSignal<Kind>("server");
  const [cwd, setCwd] = createSignal("");
  const [command, setCommand] = createSignal("");
  const [batteryMode, setBatteryMode] = createSignal(false);
  const [steps, setSteps] = createSignal<DraftStep[]>([
    { id: 1, label: "", command: "", cwd: "" },
    { id: 2, label: "", command: "", cwd: "" },
  ]);
  let nextStepId = 3;
  const [continueOnError, setContinueOnError] = createSignal(false);
  const [transient, setTransient] = createSignal(false);
  const [archiveOnExit, setArchiveOnExit] = createSignal(false);
  const [serveDir, setServeDir] = createSignal("");
  const [liveReload, setLiveReload] = createSignal(true);
  const [port, setPort] = createSignal("auto");
  const [project, setProject] = createSignal("");
  const [name, setName] = createSignal("");
  const [busy, setBusy] = createSignal(false);
  const [err, setErr] = createSignal<string | null>(null);
  let metaGridEl: HTMLDivElement | undefined;

  const updateStep = (id: number, patch: Partial<DraftStep>) =>
    setSteps((list) => list.map((s) => (s.id === id ? { ...s, ...patch } : s)));
  const addStep = () => setSteps((list) => [...list, { id: nextStepId++, label: "", command: "", cwd: "" }]);
  const removeStep = (id: number) =>
    setSteps((list) => (list.length > 1 ? list.filter((s) => s.id !== id) : list));

  const submit = async (e?: Event) => {
    e?.preventDefault();
    setErr(null);
    const k = kind();
    const params: Record<string, unknown> = { kind: k, terminal: "Rundock desktop" };
    const folder = k === "folder-server" ? serveDir().trim() : "";
    const dir = cwd().trim() || folder;
    if (!dir) return setErr(k === "folder-server" ? "Pick the folder to serve." : "Pick the working folder.");
    params.cwd = dir;

    if (k === "folder-server") {
      params.serveDir = folder || dir;
      params.liveReload = liveReload();
    } else if (k === "cli-run" && batteryMode()) {
      const built = steps()
        .map((s) => {
          const argv = splitCommand(s.command);
          if (!argv.length) return null;
          return {
            label: s.label.trim() || argv[0],
            command: argv,
            ...(s.cwd.trim() ? { cwd: s.cwd.trim() } : {}),
          };
        })
        .filter((x): x is NonNullable<typeof x> => x !== null);
      if (!built.length) return setErr("Add at least one step command to the battery.");
      params.steps = built;
      if (continueOnError()) params.continueOnError = true;
    } else {
      const argv = splitCommand(command());
      if (!argv.length) return setErr("Enter the command to run.");
      params.command = argv;
    }

    if (k === "cli-run") {
      if (transient()) params.transient = true;
      if (transient() && archiveOnExit() && retainArchived()) params.archiveOnExit = true;
    }
    if (k === "server" || k === "folder-server") {
      const p = port().trim();
      if (p && p !== "auto") {
        const n = Number(p);
        if (!Number.isInteger(n) || n < 1 || n > 65535) return setErr("Port must be auto or a number from 1 to 65535.");
        params.port = n;
      } else params.port = "auto";
    }
    if (project().trim()) params.project = project().trim();
    if (name().trim()) params.name = name().trim();
    setBusy(true);
    try {
      const r = await ensureCard(params);
      props.onDocked(r.card);
    } catch (e2) {
      setErr(String(e2));
    } finally {
      setBusy(false);
    }
  };

  const renderPortField = () => (
    <TextField value={port()} onChange={setPort} class="pt-3 sm:pt-0">
      <TextFieldLabel>Port</TextFieldLabel>
      <TextFieldInput class="font-mono text-sm" placeholder="auto" />
    </TextField>
  );

  return (
    <Dialog open={props.open} onOpenChange={props.onOpenChange}>
      <DialogContent maxHeight="90vh" class="max-w-2xl">
        <DialogHeader class="shrink-0">
          <DialogTitle>Dock something</DialogTitle>
          <DialogDescription>
            <StableHeightSlot items={kinds} activeKey={kind()} keyOf={(k) => k.kind} render={(k) => k.hint} />
          </DialogDescription>
        </DialogHeader>
        <form class="flex min-h-0 flex-1 flex-col gap-4" onSubmit={submit}>
          <Tabs value={kind()} onChange={(v: string) => setKind(v as Kind)} stabilizeHeight={false} class="shrink-0">
            <TabsList class="grid w-full grid-cols-4">
              <For each={kinds}>{(k) => <TabsTrigger value={k.kind}>{k.label}</TabsTrigger>}</For>
            </TabsList>
          </Tabs>

          <DialogBody>
            <StableOptionPanels scope="kind" active={kind()}>
              <StableOptionPanel value="server">
                <TextField value={command()} onChange={setCommand}>
                  <TextFieldLabel>Command</TextFieldLabel>
                  <TextFieldInput class="font-mono text-sm" spellcheck={false} placeholder="pnpm dev --port {port}" />
                  <TextFieldDescription>{"{port}"} becomes the card's port; the process also gets PORT.</TextFieldDescription>
                </TextField>
              </StableOptionPanel>

              <StableOptionPanel value="folder-server" class="flex flex-col gap-4">
                <FolderField label="Folder to serve" value={serveDir()} onChange={setServeDir} placeholder="Z:\code\site\build\site" />
                <Checkbox checked={liveReload()} onChange={setLiveReload} label="Live reload when files change" />
              </StableOptionPanel>

              <StableOptionPanel value="gui">
                <TextField value={command()} onChange={setCommand}>
                  <TextFieldLabel>Command</TextFieldLabel>
                  <TextFieldInput class="font-mono text-sm" spellcheck={false} placeholder="dub run" />
                </TextField>
              </StableOptionPanel>

              <StableOptionPanel value="cli-run" class="flex flex-col gap-4">
                <div class="flex flex-wrap items-center gap-4">
                  <Checkbox checked={batteryMode()} onChange={setBatteryMode} label="Multi-step battery" />
                  <Checkbox
                    checked={transient()}
                    onChange={(v) => {
                      setTransient(v);
                      if (!v) setArchiveOnExit(false);
                    }}
                    label="Transient (one-off)"
                  />
                  <Show when={transient() && retainArchived()}>
                    <Checkbox checked={archiveOnExit()} onChange={setArchiveOnExit} label="Archive when finished" />
                  </Show>
                </div>

                <Show
                  when={batteryMode()}
                  fallback={
                    <TextField value={command()} onChange={setCommand}>
                      <TextFieldLabel>Command</TextFieldLabel>
                      <TextFieldInput class="font-mono text-sm" spellcheck={false} placeholder="pnpm test" />
                    </TextField>
                  }
                >
                  <div class="space-y-2 rounded-md border border-border-subtle bg-surface-2/40 p-3">
                    <div class="flex items-center justify-between gap-2">
                      <span class="text-xs font-semibold uppercase tracking-wider text-muted-foreground">Battery steps</span>
                      <Button type="button" variant="outline" size="xs" onClick={addStep}>
                        + Add step
                      </Button>
                    </div>
                    <div class="space-y-2">
                      <For each={steps()}>
                        {(st, idx) => (
                          <div class="grid grid-cols-1 gap-2 rounded-md border border-border-subtle bg-surface-1 p-2 sm:grid-cols-[10rem_1fr_9rem_auto]">
                            <TextField value={st.label} onChange={(v) => updateStep(st.id, { label: v })}>
                              <TextFieldLabel class="sr-only">Step {idx() + 1} label</TextFieldLabel>
                              <TextFieldInput class="h-8 text-xs" placeholder={`Step ${idx() + 1} label`} />
                            </TextField>
                            <TextField value={st.command} onChange={(v) => updateStep(st.id, { command: v })}>
                              <TextFieldLabel class="sr-only">Step {idx() + 1} command</TextFieldLabel>
                              <TextFieldInput class="h-8 font-mono text-xs" spellcheck={false} placeholder="dub test" />
                            </TextField>
                            <TextField value={st.cwd} onChange={(v) => updateStep(st.id, { cwd: v })}>
                              <TextFieldLabel class="sr-only">Step {idx() + 1} subfolder</TextFieldLabel>
                              <TextFieldInput class="h-8 font-mono text-xs" spellcheck={false} placeholder="subfolder (opt)" />
                            </TextField>
                            <Tip text="Remove step">
                              <Button
                                type="button"
                                variant="quiet"
                                size="xs"
                                class="h-8 px-2"
                                aria-label="Remove step"
                                disabled={steps().length <= 1}
                                onClick={() => removeStep(st.id)}
                              >
                                ×
                              </Button>
                            </Tip>
                          </div>
                        )}
                      </For>
                    </div>
                    <Checkbox checked={continueOnError()} onChange={setContinueOnError} label="Continue running remaining steps if one fails" />
                  </div>
                </Show>
              </StableOptionPanel>
            </StableOptionPanels>

            <FolderField
              label={kind() === "folder-server" ? "Working folder (optional)" : "Working folder"}
              value={cwd()}
              onChange={setCwd}
              placeholder="Z:\code\github.com\org\repo"
              descriptionSlot={
                <StableOptionPanels scope="kind" active={kind()}>
                  <StableOptionPanel value="server" />
                  <StableOptionPanel value="folder-server">
                    <TextFieldDescription class="pt-1.5">Defaults to the served folder.</TextFieldDescription>
                  </StableOptionPanel>
                  <StableOptionPanel value="gui" />
                  <StableOptionPanel value="cli-run" />
                </StableOptionPanels>
              }
            />

            <div ref={(el) => (metaGridEl = el)} class="grid grid-cols-1 sm:grid-cols-3 sm:gap-3">
              <TextField value={project()} onChange={setProject} class="mb-3 sm:mb-0">
                <TextFieldLabel>Project (optional)</TextFieldLabel>
                <TextFieldInput placeholder="from the repo" />
              </TextField>
              <TextField value={name()} onChange={setName}>
                <TextFieldLabel>Name (optional)</TextFieldLabel>
                <TextFieldInput placeholder={kind() === "cli-run" && batteryMode() ? "verify" : "web"} />
              </TextField>
              <StableOptionPanels scope="kind" active={kind()} vertical={() => isSingleColumnGrid(metaGridEl)}>
                <StableOptionPanel value="server">{renderPortField()}</StableOptionPanel>
                <StableOptionPanel value="folder-server">{renderPortField()}</StableOptionPanel>
                <StableOptionPanel value="gui" />
                <StableOptionPanel value="cli-run" />
              </StableOptionPanels>
            </div>

            <p class="text-xs text-muted-foreground">
              Anything missing comes from the <code class="font-mono">rundock {"{ }"}</code> block in the repo's{" "}
              <code class="font-mono">.devcentr.sdl</code>, then from the folder itself. An identical card is reused instead of
              duplicated.
            </p>
            <Show when={err()}>
              <div role="alert" class="rounded-md border border-status-error/40 bg-status-error/10 px-3 py-2 text-sm text-status-error">
                {err()}
              </div>
            </Show>
          </DialogBody>

          <DialogFooter class="shrink-0">
            <Button type="button" variant="outline" onClick={() => props.onOpenChange(false)}>
              Cancel
            </Button>
            <Button type="submit" disabled={busy()}>
              {busy() ? "Docking…" : kind() === "cli-run" ? (batteryMode() ? "Run battery" : "Run") : "Start and dock"}
            </Button>
          </DialogFooter>
        </form>
      </DialogContent>
    </Dialog>
  );
}
