import { UpdatesDiagnosticsBox } from "./UpdatesDiagnosticsBox";
import { For, Show, createEffect, createMemo, createSignal, on, onMount } from "solid-js";
import { Badge } from "~/components/ui/badge";
import { Button } from "~/components/ui/button";
import { Card as Panel, CardContent, CardHeader, CardTitle } from "~/components/ui/card";
import { Checkbox } from "~/components/ui/checkbox";
import { Separator } from "~/components/ui/separator";
import {
  Card,
  EngineInfo,
  autostartStatus,
  fmtDuration,
  fmtTime,
  getEngineInfo,
  isLive,
  openPath,
  UpdateStatus,
  applyUpdate,
  checkForUpdate,
  quitApp,
  removeDiscoveryRule,
  revealPath,
  setAutostart,
  setWidgetPresence,
} from "../api";
import {
  autoHideWhenEmpty,
  cards,
  conn,
  connect,
  discovery,
  engine,
  eventTick,
  lastError,
  notifyCardGlow,
  notifyRaiseWindow,
  notifyToast,
  notifyWindowGlow,
  now,
  refresh,
  refreshDiscovery,
  setAutoHideWhenEmpty,
  setNotifyCardGlow,
  setNotifyRaiseWindow,
  setNotifyToast,
  setNotifyWindowGlow,
} from "../store";
import { cn } from "~/lib/utils";
import KeyComboView from "./KeyCombo";
import { beginRecording, cancelRecording, recording, resetShortcuts, shortcutDefs, shortcutNotice, shortcuts } from "../lib/shortcuts";
import { StatusBadge } from "./Badges";
import GlassStyleControl from "./GlassStyleControl";
import { RundockMark } from "./Icons";

function MetaRow(props: { label: string; value?: string | number | null; mono?: boolean; children?: any }) {
  return (
    <>
      <dt class="text-muted-foreground">{props.label}</dt>
      <dd class={cn("min-w-0 break-words", props.mono && "font-mono text-[13px]")}>
        {props.children ?? (props.value !== undefined && props.value !== null && props.value !== "" ? props.value : "—")}
      </dd>
    </>
  );
}

function joinPath(dir: string, file: string): string {
  if (!dir) return "";
  const sep = dir.includes("\\") ? "\\" : "/";
  return dir.endsWith("\\") || dir.endsWith("/") ? `${dir}${file}` : `${dir}${sep}${file}`;
}

/** Engine status and diagnostics page opened from the top-bar status pill. */
export default function EngineStatusPage(props: {
  onSelectCard: (c: Card) => void;
  onOpenAgentSetup?: () => void;
  onOpenThemes?: () => void;
  onError: (m: string) => void;
}) {
  const [info, setInfo] = createSignal<EngineInfo | null>(engine()?.info ?? null);
  const [busy, setBusy] = createSignal(false);
  const [copied, setCopied] = createSignal<string | null>(null);
  const [autostart, setAutostartSignal] = createSignal(true);
  const [updateInfo, setUpdateInfo] = createSignal<UpdateStatus | null>(null);
  const [updateBusy, setUpdateBusy] = createSignal(false);

  const loadUpdate = async () => {
    setUpdateBusy(true);
    try {
      setUpdateInfo(await checkForUpdate());
    } catch (e) {
      props.onError(String(e));
    } finally {
      setUpdateBusy(false);
    }
  };

  const installUpdate = async () => {
    setUpdateBusy(true);
    try {
      await applyUpdate();
    } catch (e) {
      setUpdateBusy(false);
      props.onError(String(e));
    }
  };

  onMount(() => {
    void autostartStatus()
      .then((v) => setAutostartSignal(v))
      .catch(() => {});
    void checkForUpdate().then(setUpdateInfo).catch(() => {});
  });

  const toggleAutostart = async (enabled: boolean) => {
    try {
      const next = await setAutostart(enabled);
      setAutostartSignal(next);
    } catch (e) {
      props.onError(String(e));
    }
  };

  const removeRule = async (path: string) => {
    setBusy(true);
    try {
      await removeDiscoveryRule(path);
      await refreshDiscovery();
    } catch (e) {
      props.onError(String(e));
    } finally {
      setBusy(false);
    }
  };

  const loadInfo = async () => {
    try {
      const data = await getEngineInfo();
      setInfo(data);
    } catch {
      setInfo(engine()?.info ?? null);
    }
  };

  createEffect(on(conn, () => void loadInfo()));
  createEffect(on(eventTick, () => void loadInfo(), { defer: true }));

  const doRefresh = async () => {
    setBusy(true);
    try {
      await refresh();
      await loadInfo();
    } catch (e) {
      props.onError(String(e));
    } finally {
      setBusy(false);
    }
  };

  const doReconnect = async () => {
    setBusy(true);
    try {
      await connect();
      await loadInfo();
    } catch (e) {
      props.onError(String(e));
    } finally {
      setBusy(false);
    }
  };

  const copyText = async (key: string, text: string) => {
    try {
      await navigator.clipboard.writeText(text);
      setCopied(key);
      window.setTimeout(() => setCopied((k) => (k === key ? null : k)), 1800);
    } catch (e) {
      props.onError(`Could not copy: ${String(e)}`);
    }
  };

  const statusMeta = createMemo(() => {
    switch (conn()) {
      case "connected":
        return { label: "Listening", variant: "running" as const, pulse: false };
      case "connecting":
        return { label: "Starting…", variant: "push" as const, pulse: true };
      case "reconnecting":
        return { label: "Reconnecting…", variant: "push" as const, pulse: true };
      default:
        return { label: "Offline", variant: "error" as const, pulse: false };
    }
  });

  const uptimeSec = createMemo(() => {
    const started = info()?.startedAt;
    if (!started || conn() !== "connected") return 0;
    const t = new Date(started).getTime();
    if (isNaN(t)) return 0;
    return Math.max(0, Math.floor((now() - t) / 1000));
  });

  const httpUrl = () => {
    const port = info()?.httpPort;
    return port ? `http://127.0.0.1:${port}/v1/` : "";
  };

  const exePath = () => info()?.exePath || engine()?.path || "";
  const stateDir = () => info()?.stateDir || "";
  const engineLogPath = () => joinPath(stateDir(), "engine.log");
  const registryPath = () => joinPath(stateDir(), "registry.json");

  const counts = createMemo(() => {
    const list = cards();
    let running = 0;
    let paused = 0;
    let stopped = 0;
    let archived = 0;
    let pushWaiting = 0;
    let failing = 0;
    for (const c of list) {
      if (c.archived) {
        archived++;
        continue;
      }
      if (c.status === "running" || c.status === "starting") running++;
      else if (c.status === "frozen") paused++;
      else stopped++;
      if (c.pushState === "push-waiting" || c.pushState === "claimed") pushWaiting++;
      if (c.status === "failed" || (c.status === "exited" && c.exitCode !== 0)) failing++;
    }
    return { total: list.length, running, paused, stopped, archived, pushWaiting, failing };
  });

  const liveCards = createMemo(() => cards().filter((c) => isLive(c) || c.status === "frozen"));

  return (
    <section class="mx-auto flex max-w-6xl flex-col gap-4">
      <header class="flex flex-col items-center gap-3 rounded-xl border border-border-subtle/80 bg-surface-1/75 px-6 py-6 text-center shadow-tile">
        <div class="grid size-16 flex-none place-items-center rounded-2xl border border-border-subtle bg-surface-2 shadow-[0_0_28px_-8px_hsl(var(--copper)/0.4)] ring-1 ring-primary/20">
          <RundockMark size={44} />
        </div>
        <div class="flex flex-col items-center gap-2">
          <h1 class="font-display text-2xl font-semibold tracking-tight">Rundock engine</h1>
          <div class="flex flex-wrap items-center justify-center gap-1.5">
            <Badge round variant={statusMeta().variant}>
              <span class={cn("size-1.5 rounded-full bg-current", statusMeta().pulse && "animate-pulse-dot")} aria-hidden="true" />
              {statusMeta().label}
            </Badge>
            <Show when={info()?.version}>
              <Badge round variant="outline" class="font-mono">
                v{info()!.version}
              </Badge>
            </Show>
            <Show when={info()?.apiVersion}>
              <Badge round variant="subtle" class="font-mono">
                API v{info()!.apiVersion}
              </Badge>
            </Show>
            <Show when={info()?.pid}>
              <Badge round variant="subtle" class="font-mono">
                PID {info()!.pid}
              </Badge>
            </Show>
          </div>
          <p class="max-w-xl text-sm text-muted-foreground">
            Headless session daemon. Closing the desktop window stops nothing; cards and logs stay owned by the engine.
          </p>
        </div>
      </header>

      <div class="flex flex-wrap items-center justify-center gap-2 rounded-lg border border-toolbar-1-border bg-toolbar-1 p-2.5 shadow-tile">
        <Button size="sm" variant="outline" disabled={busy()} onClick={() => void doRefresh()}>
          Refresh
        </Button>
        <Show when={props.onOpenThemes}>
          <Button size="sm" variant="outline" onClick={() => props.onOpenThemes?.()}>
            Themes
          </Button>
        </Show>
        <Button size="sm" variant={conn() === "connected" ? "outline" : "default"} disabled={busy()} onClick={() => void doReconnect()}>
          {conn() === "connected" ? "Reconnect" : "Start / reconnect"}
        </Button>
        <Show when={stateDir()}>
          <Button
            size="sm"
            variant="outline"
            onClick={() => void openPath(stateDir()).catch((e) => props.onError(String(e)))}
          >
            Open state folder
          </Button>
        </Show>
        <Show when={engineLogPath()}>
          <Button
            size="sm"
            variant="outline"
            onClick={() => void openPath(engineLogPath()).catch((e) => props.onError(String(e)))}
          >
            Open engine log
          </Button>
        </Show>
        <Show when={registryPath()}>
          <Button
            size="sm"
            variant="outline"
            onClick={() => void revealPath(registryPath()).catch((e) => props.onError(String(e)))}
          >
            Show registry
          </Button>
        </Show>
        <Show when={props.onOpenAgentSetup}>
          <Button size="sm" variant="outline" onClick={() => props.onOpenAgentSetup?.()}>
            Connect agent (MCP)
          </Button>
        </Show>
      </div>

      <Panel>
        <CardHeader class="pb-3">
          <CardTitle class="text-xs font-semibold uppercase tracking-wider text-muted-foreground">Keyboard</CardTitle>
        </CardHeader>
        <CardContent class="flex flex-col gap-3">
          <p class="text-sm text-muted-foreground">
            Back and forward are keyboard only. They move up and down the page, not through a visit history. Click Change, then press the new combination. Esc cancels.
          </p>
          <div class="flex flex-col gap-2">
            <For each={shortcutDefs}>
              {(def) => (
                <div class="flex flex-wrap items-center justify-between gap-3 rounded-md border border-border-subtle bg-surface-0 px-3 py-2">
                  <div class="min-w-0">
                    <div class="text-sm font-medium text-foreground">{def.label}</div>
                    <div class="text-xs text-muted-foreground">{def.detail}</div>
                  </div>
                  <div class="flex items-center gap-2">
                    <KeyComboView combo={shortcuts()[def.id]} />
                    <Button
                      size="sm"
                      variant={recording() === def.id ? "default" : "outline"}
                      aria-pressed={recording() === def.id}
                      onClick={() => (recording() === def.id ? cancelRecording() : beginRecording(def.id))}
                    >
                      {recording() === def.id ? "Press keys…" : "Change"}
                    </Button>
                  </div>
                </div>
              )}
            </For>
          </div>
          <Show when={shortcutNotice()}>
            <p role="status" class="text-sm text-status-error">
              {shortcutNotice()}
            </p>
          </Show>
          <Button size="sm" variant="quiet" class="self-start px-2" onClick={resetShortcuts}>
            Reset to defaults
          </Button>
        </CardContent>
      </Panel>

      <UpdatesDiagnosticsBox />

      <Show when={lastError()}>
        <div role="status" class="rounded-lg border border-status-error/40 bg-status-error/10 px-4 py-3 text-sm">
          <strong class="text-status-error">Last connection notice:</strong> {lastError()}
        </div>
      </Show>

      <div class="grid grid-cols-1 gap-4 lg:grid-cols-2">
        <Panel>
          <CardHeader class="pb-3">
            <CardTitle class="text-xs font-semibold uppercase tracking-wider text-muted-foreground">Daemon & transports</CardTitle>
          </CardHeader>
          <CardContent>
            <dl class="grid grid-cols-[7.5rem_1fr] gap-x-3 gap-y-2 text-sm">
              <MetaRow label="Status" value={statusMeta().label} />
              <MetaRow label="Version" mono value={info()?.version ? `${info()!.version} (API v${info()!.apiVersion})` : "—"} />
              <MetaRow label="PID" mono value={info()?.pid || "—"} />
              <MetaRow label="Uptime" mono value={uptimeSec() > 0 ? fmtDuration(uptimeSec()) : "—"} />
              <MetaRow label="Started" value={info()?.startedAt ? fmtTime(info()!.startedAt) : "—"} />
              <MetaRow label="Event seq" mono value={info()?.seq ?? "—"} />
              <MetaRow label="HTTP API" mono>
                <Show when={httpUrl()} fallback="—">
                  <div class="flex flex-wrap items-center gap-2">
                    <span class="break-all">{httpUrl()}</span>
                    <Button variant="link" size="xs" class="font-sans" onClick={() => void copyText("http", httpUrl())}>
                      {copied() === "http" ? "Copied" : "Copy"}
                    </Button>
                  </div>
                </Show>
              </MetaRow>
              <MetaRow label="IPC pipe" mono>
                <Show when={info()?.pipe} fallback="—">
                  <div class="flex flex-wrap items-center gap-2">
                    <span class="break-all">{info()!.pipe}</span>
                    <Button variant="link" size="xs" class="font-sans" onClick={() => void copyText("pipe", info()!.pipe)}>
                      {copied() === "pipe" ? "Copied" : "Copy"}
                    </Button>
                  </div>
                </Show>
              </MetaRow>
              <MetaRow label="Executable" mono>
                <Show when={exePath()} fallback="—">
                  <span class="break-all">{exePath()}</span>
                </Show>
              </MetaRow>
              <MetaRow label="MCP server" mono>
                <div class="flex flex-wrap items-center gap-2">
                  <span>rundock mcp</span>
                  <Button variant="link" size="xs" class="font-sans" onClick={() => void copyText("mcp", "rundock mcp")}>
                    {copied() === "mcp" ? "Copied" : "Copy"}
                  </Button>
                </div>
              </MetaRow>
              <MetaRow label="State folder" mono>
                <Show when={stateDir()} fallback="—">
                  <a
                    href="#"
                    class="break-all"
                    onClick={(e) => {
                      e.preventDefault();
                      void openPath(stateDir()).catch((x) => props.onError(String(x)));
                    }}
                  >
                    {stateDir()}
                  </a>
                </Show>
              </MetaRow>
            </dl>
          </CardContent>
        </Panel>

        <Panel>
          <CardHeader class="pb-3">
            <CardTitle class="text-xs font-semibold uppercase tracking-wider text-muted-foreground">Session overview</CardTitle>
          </CardHeader>
          <CardContent>
            <div class="grid grid-cols-3 gap-2.5 sm:grid-cols-6 lg:grid-cols-3">
              <div class="rounded-md border border-border-subtle bg-surface-2/60 p-2.5">
                <div class="text-xs text-muted-foreground">Total cards</div>
                <div class="mt-0.5 font-mono text-lg font-semibold">{counts().total}</div>
              </div>
              <div class="rounded-md border border-border-subtle bg-surface-2/60 p-2.5">
                <div class="text-xs text-muted-foreground">Live</div>
                <div class="mt-0.5 font-mono text-lg font-semibold text-status-running">{counts().running}</div>
              </div>
              <div class="rounded-md border border-border-subtle bg-surface-2/60 p-2.5">
                <div class="text-xs text-muted-foreground">Paused</div>
                <div class="mt-0.5 font-mono text-lg font-semibold text-status-paused">{counts().paused}</div>
              </div>
              <div class="rounded-md border border-border-subtle bg-surface-2/60 p-2.5">
                <div class="text-xs text-muted-foreground">Stopped</div>
                <div class="mt-0.5 font-mono text-lg font-semibold">{counts().stopped}</div>
              </div>
              <div class="rounded-md border border-border-subtle bg-surface-2/60 p-2.5">
                <div class="text-xs text-muted-foreground">Archived</div>
                <div class="mt-0.5 font-mono text-lg font-semibold">{counts().archived}</div>
              </div>
              <div class="rounded-md border border-border-subtle bg-surface-2/60 p-2.5">
                <div class="text-xs text-muted-foreground">Push / Failed</div>
                <div class="mt-0.5 font-mono text-lg font-semibold">
                  {counts().pushWaiting} / {counts().failing}
                </div>
              </div>
            </div>

            <Separator class="my-4" />
            <h3 class="mb-2 text-xs font-semibold uppercase tracking-wider text-muted-foreground">Live & paused runs</h3>
            <Show
              when={liveCards().length}
              fallback={<p class="text-sm text-muted-foreground">No cards are currently running or paused.</p>}
            >
              <div class="flex flex-col gap-1.5">
                <For each={liveCards()}>
                  {(c) => (
                    <button
                      type="button"
                      class="flex items-center justify-between gap-3 rounded-md border border-border-subtle bg-surface-0 px-3 py-2 text-left text-sm transition-colors hover:border-border-strong/60 hover:bg-surface-2"
                      onClick={() => props.onSelectCard(c)}
                    >
                      <div class="min-w-0 flex-1">
                        <div class="truncate font-medium">
                          {c.project}
                          <Show when={c.name && c.name !== c.project}>
                            <span class="text-muted-foreground"> / {c.name}</span>
                          </Show>
                        </div>
                        <div class="truncate font-mono text-xs text-muted-foreground">
                          {c.id}
                          <Show when={c.pid}> · PID {c.pid}</Show>
                          <Show when={c.url}> · {c.url}</Show>
                        </div>
                      </div>
                      <StatusBadge card={c} />
                    </button>
                  )}
                </For>
              </div>
            </Show>
          </CardContent>
        </Panel>
      </div>

      <div class="grid grid-cols-1 gap-4 lg:grid-cols-2">
        <Panel>
          <CardHeader class="pb-3">
            <CardTitle class="text-xs font-semibold uppercase tracking-wider text-muted-foreground">Desktop widget</CardTitle>
          </CardHeader>
          <CardContent class="flex flex-col gap-3">
            <p class="text-sm text-muted-foreground">
              Rundock starts when you sign in to Windows and stays up without a system tray icon. Closing the window hides it. By default, new or detected services show a clickable toast and pulse-glow the card without stealing focus. All notices pause while another app is fullscreen.
            </p>
            <div class="flex flex-col gap-2.5">
              <GlassStyleControl />
              <Separator class="my-1" />
              <Checkbox
                checked={autostart()}
                onChange={(v) => void toggleAutostart(v)}
                label="Start when I sign in to Windows"
              />
              <Checkbox
                checked={autoHideWhenEmpty()}
                onChange={setAutoHideWhenEmpty}
                label="Hide from taskbar when no services are running"
              />
              <Separator class="my-1" />
              <div class="text-xs font-semibold uppercase tracking-wider text-muted-foreground">Launch & detection notifications</div>
              <Checkbox
                checked={notifyToast()}
                onChange={setNotifyToast}
                label="Show clickable toast notification (opens Rundock and scrolls to the card)"
              />
              <Checkbox
                checked={notifyCardGlow()}
                onChange={setNotifyCardGlow}
                label="Pulse-glow the launched/detected card until hovered while focused (5s fade-out)"
              />
              <Checkbox
                checked={notifyRaiseWindow()}
                onChange={setNotifyRaiseWindow}
                label="Raise main window above other apps without stealing focus"
              />
              <Checkbox
                checked={notifyWindowGlow()}
                onChange={setNotifyWindowGlow}
                label="Glow main window border on notice"
              />
            </div>
            <Separator />
            <div class="flex flex-wrap items-center gap-2">
              <Button
                size="sm"
                variant="outline"
                onClick={() => void setWidgetPresence(false, true, false).catch((e) => props.onError(String(e)))}
              >
                Hide to background
              </Button>
              <Button
                size="sm"
                variant="destructive"
                title="Exit the persistent desktop app; detached services keep running in the engine"
                onClick={() => void quitApp().catch((e) => props.onError(String(e)))}
              >
                Quit Rundock
              </Button>
            </div>
          </CardContent>
        </Panel>

        <Panel>
          <CardHeader class="flex-row items-center justify-between gap-2 space-y-0 pb-3">
            <CardTitle class="text-xs font-semibold uppercase tracking-wider text-muted-foreground">
              Process discovery rules
            </CardTitle>
            <Show when={discovery()?.userRulesPath}>
              <Button
                size="xs"
                variant="link"
                onClick={() =>
                  void openPath(discovery()!.userRulesPath).catch(() =>
                    revealPath(stateDir()).catch((e) => props.onError(String(e))),
                  )
                }
              >
                Open discovery-rules.sdl
              </Button>
            </Show>
          </CardHeader>
          <CardContent class="flex flex-col gap-3">
            <p class="text-sm text-muted-foreground">
              Declarative rules in <code class="font-mono text-xs">profiles/process-discovery.sdl</code> and{" "}
              <code class="font-mono text-xs">discovery-rules.sdl</code> decide which local listening services are auto-detected (longest path prefix wins).
              <Show when={discovery()}>
                {" "}
                Polling every {discovery()!.pollIntervalSec}s · boot grace {discovery()!.bootGraceSec}s ·{" "}
                {discovery()!.rules.length} active rule{discovery()!.rules.length === 1 ? "" : "s"}.
              </Show>
            </p>
            <Show
              when={(discovery()?.userRules?.length ?? 0) > 0}
              fallback={
                <p class="rounded-md border border-dashed border-border-subtle px-3 py-2.5 text-xs text-muted-foreground">
                  No custom folder Include/Exclude rules saved yet. When Rundock spots a local server in a new folder, it will ask you which folder depth to include or exclude.
                </p>
              }
            >
              <div class="flex flex-col gap-1.5">
                <For each={discovery()!.userRules}>
                  {(r) => (
                    <div class="flex items-center justify-between gap-2 rounded-md border border-border-subtle bg-surface-0 px-2.5 py-1.5 text-xs">
                      <div class="flex min-w-0 items-center gap-2">
                        <Badge
                          round
                          variant={r.action === "include" ? "running" : "error"}
                          class="shrink-0 capitalize"
                        >
                          {r.action}
                        </Badge>
                        <span class="truncate font-mono" title={r.expandedPath || r.path}>
                          {r.path}
                        </span>
                      </div>
                      <Button
                        size="xs"
                        variant="quiet"
                        disabled={busy()}
                        onClick={() => void removeRule(r.path)}
                      >
                        Remove
                      </Button>
                    </div>
                  )}
                </For>
              </div>
            </Show>
          </CardContent>
        </Panel>
      </div>
    </section>
  );
}
