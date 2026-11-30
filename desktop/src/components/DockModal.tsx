import { For, Match, Show, Switch, createSignal } from "solid-js";
import { open as pickFolder } from "@tauri-apps/plugin-dialog";
import { Card, Kind, ensureCard, splitCommand } from "../api";
import Modal from "./Modal";

const kinds: { kind: Kind; label: string; hint: string }[] = [
  { kind: "server", label: "Server", hint: "A dev server: pnpm dev, dub run, flutter run…" },
  { kind: "folder-server", label: "Folder", hint: "Serve a built folder (Antora, static output) with live reload." },
  { kind: "gui", label: "GUI app", hint: "A desktop app session you want to keep around." },
  { kind: "cli-run", label: "CLI run", hint: "A one-shot command: tests, a build, a script." },
];

export default function DockModal(props: { onClose: () => void; onDocked: (c: Card) => void }) {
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

  const browse = async (set: (v: string) => void) => {
    const picked = await pickFolder({ directory: true, multiple: false });
    if (typeof picked === "string") set(picked);
  };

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
    <Modal
      title="Dock something"
      wide
      onClose={props.onClose}
      footer={
        <>
          <button class="btn" onClick={props.onClose}>
            Cancel
          </button>
          <button class="btn btn-primary" disabled={busy()} onClick={() => submit()}>
            {busy() ? "Docking…" : kind() === "cli-run" ? "Run" : "Dock and start"}
          </button>
        </>
      }
    >
      <form class="form" onSubmit={submit}>
        <div class="segmented" role="tablist">
          <For each={kinds}>
            {(k) => (
              <button
                type="button"
                role="tab"
                class={kind() === k.kind ? "seg seg-on" : "seg"}
                aria-selected={kind() === k.kind}
                onClick={() => setKind(k.kind)}
              >
                {k.label}
              </button>
            )}
          </For>
        </div>
        <p class="muted small">{kinds.find((k) => k.kind === kind())!.hint}</p>

        <Switch>
          <Match when={kind() === "folder-server"}>
            <label class="field">
              <span>Folder to serve</span>
              <div class="row">
                <input value={serveDir()} onInput={(e) => setServeDir(e.currentTarget.value)} placeholder="Z:\code\site\build\site" />
                <button type="button" class="btn" onClick={() => browse(setServeDir)}>
                  Browse…
                </button>
              </div>
            </label>
            <label class="check">
              <input type="checkbox" checked={liveReload()} onChange={(e) => setLiveReload(e.currentTarget.checked)} />
              Live reload when files change
            </label>
          </Match>
          <Match when={true}>
            <label class="field">
              <span>Command</span>
              <input
                value={command()}
                onInput={(e) => setCommand(e.currentTarget.value)}
                placeholder={kind() === "server" ? "pnpm dev --port {port}" : kind() === "gui" ? "dub run" : "pnpm test"}
                spellcheck={false}
              />
              <Show when={kind() === "server"}>
                <small class="muted">{"{port}"} becomes the card's port; the process also gets PORT.</small>
              </Show>
            </label>
          </Match>
        </Switch>

        <label class="field">
          <span>Working folder {kind() === "folder-server" ? "(optional; defaults to the served folder)" : ""}</span>
          <div class="row">
            <input value={cwd()} onInput={(e) => setCwd(e.currentTarget.value)} placeholder="Z:\code\github.com\org\repo" />
            <button type="button" class="btn" onClick={() => browse(setCwd)}>
              Browse…
            </button>
          </div>
        </label>

        <div class="grid-3">
          <label class="field">
            <span>Project (optional)</span>
            <input value={project()} onInput={(e) => setProject(e.currentTarget.value)} placeholder="from the repo" />
          </label>
          <label class="field">
            <span>Name (optional)</span>
            <input value={name()} onInput={(e) => setName(e.currentTarget.value)} placeholder="web" />
          </label>
          <Show when={kind() === "server" || kind() === "folder-server"}>
            <label class="field">
              <span>Port</span>
              <input value={port()} onInput={(e) => setPort(e.currentTarget.value)} placeholder="auto" />
            </label>
          </Show>
        </div>
        <p class="muted small">
          Anything missing comes from the <code>rundock {"{ }"}</code> block in the repo's <code>.devcentr.sdl</code>,
          then from the folder itself. An identical card is reused instead of duplicated.
        </p>
        <Show when={err()}>
          <div class="notice notice-err">{err()}</div>
        </Show>
        <button type="submit" hidden />
      </form>
    </Modal>
  );
}
