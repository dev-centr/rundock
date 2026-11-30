import { For, Show, createSignal } from "solid-js";
import { open as pickFolder } from "@tauri-apps/plugin-dialog";
import { Button } from "~/components/ui/button";
import { Checkbox } from "~/components/ui/checkbox";
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle } from "~/components/ui/dialog";
import { Tabs, TabsList, TabsTrigger } from "~/components/ui/tabs";
import { TextField, TextFieldDescription, TextFieldInput, TextFieldLabel } from "~/components/ui/text-field";
import { Card, Kind, ensureCard, splitCommand } from "../api";

const kinds: { kind: Kind; label: string; hint: string }[] = [
  { kind: "server", label: "Server", hint: "A dev server: pnpm dev, dub run, flutter run…" },
  { kind: "folder-server", label: "Folder", hint: "Serve a built folder (Antora, static output) with live reload." },
  { kind: "gui", label: "GUI app", hint: "A desktop app session you want to keep around." },
  { kind: "cli-run", label: "CLI run", hint: "A one-shot command: tests, a build, a script." },
];

function FolderField(props: { label: string; value: string; onChange: (v: string) => void; placeholder: string; description?: string }) {
  const browse = async () => {
    const picked = await pickFolder({ directory: true, multiple: false });
    if (typeof picked === "string") props.onChange(picked);
  };
  return (
    <TextField value={props.value} onChange={props.onChange}>
      <TextFieldLabel>{props.label}</TextFieldLabel>
      <div class="flex gap-2">
        <TextFieldInput class="font-mono text-sm" placeholder={props.placeholder} spellcheck={false} />
        <Button type="button" variant="outline" onClick={browse}>
          Browse…
        </Button>
      </div>
      <Show when={props.description}>
        <TextFieldDescription>{props.description}</TextFieldDescription>
      </Show>
    </TextField>
  );
}

export default function DockModal(props: { open: boolean; onOpenChange: (o: boolean) => void; onDocked: (c: Card) => void }) {
  const [kind, setKind] = createSignal<Kind>("server");
  const [cwd, setCwd] = createSignal("");
  const [command, setCommand] = createSignal("");
  const [serveDir, setServeDir] = createSignal("");
  const [liveReload, setLiveReload] = createSignal(true);
  const [port, setPort] = createSignal("auto");
  const [project, setProject] = createSignal("");
  const [name, setName] = createSignal("");
  const [busy, setBusy] = createSignal(false);
  const [err, setErr] = createSignal<string | null>(null);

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
    } else {
      const argv = splitCommand(command());
      if (!argv.length) return setErr("Enter the command to run.");
      params.command = argv;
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

  return (
    <Dialog open={props.open} onOpenChange={props.onOpenChange}>
      <DialogContent class="max-w-2xl">
        <DialogHeader>
          <DialogTitle>Dock something</DialogTitle>
          <DialogDescription>{kinds.find((k) => k.kind === kind())!.hint}</DialogDescription>
        </DialogHeader>
        <form class="flex flex-col gap-4" onSubmit={submit}>
          <Tabs value={kind()} onChange={(v: string) => setKind(v as Kind)}>
            <TabsList class="grid w-full grid-cols-4">
              <For each={kinds}>{(k) => <TabsTrigger value={k.kind}>{k.label}</TabsTrigger>}</For>
            </TabsList>
          </Tabs>

          <Show
            when={kind() === "folder-server"}
            fallback={
              <TextField value={command()} onChange={setCommand}>
                <TextFieldLabel>Command</TextFieldLabel>
                <TextFieldInput
                  class="font-mono text-sm"
                  spellcheck={false}
                  placeholder={kind() === "server" ? "pnpm dev --port {port}" : kind() === "gui" ? "dub run" : "pnpm test"}
                />
                <Show when={kind() === "server"}>
                  <TextFieldDescription>{"{port}"} becomes the card's port; the process also gets PORT.</TextFieldDescription>
                </Show>
              </TextField>
            }
          >
            <FolderField label="Folder to serve" value={serveDir()} onChange={setServeDir} placeholder="Z:\code\site\build\site" />
            <Checkbox checked={liveReload()} onChange={setLiveReload} label="Live reload when files change" />
          </Show>

          <FolderField
            label={kind() === "folder-server" ? "Working folder (optional)" : "Working folder"}
            value={cwd()}
            onChange={setCwd}
            placeholder="Z:\code\github.com\org\repo"
            description={kind() === "folder-server" ? "Defaults to the served folder." : undefined}
          />

          <div class="grid grid-cols-1 gap-3 sm:grid-cols-3">
            <TextField value={project()} onChange={setProject}>
              <TextFieldLabel>Project (optional)</TextFieldLabel>
              <TextFieldInput placeholder="from the repo" />
            </TextField>
            <TextField value={name()} onChange={setName}>
              <TextFieldLabel>Name (optional)</TextFieldLabel>
              <TextFieldInput placeholder="web" />
            </TextField>
            <Show when={kind() === "server" || kind() === "folder-server"}>
              <TextField value={port()} onChange={setPort}>
                <TextFieldLabel>Port</TextFieldLabel>
                <TextFieldInput class="font-mono text-sm" placeholder="auto" />
              </TextField>
            </Show>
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
          <DialogFooter>
            <Button type="button" variant="outline" onClick={() => props.onOpenChange(false)}>
              Cancel
            </Button>
            <Button type="submit" disabled={busy()}>
              {busy() ? "Docking…" : kind() === "cli-run" ? "Run" : "Dock and start"}
            </Button>
          </DialogFooter>
        </form>
      </DialogContent>
    </Dialog>
  );
}
