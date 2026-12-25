import { For, Show, createEffect, createMemo, createSignal, on } from "solid-js";
import { Badge } from "~/components/ui/badge";
import { Button } from "~/components/ui/button";
import { Card as Panel, CardContent, CardHeader, CardTitle } from "~/components/ui/card";
import { Separator } from "~/components/ui/separator";
import {
  Card,
  EngineInfo,
  fmtDuration,
  fmtTime,
  getEngineInfo,
  isLive,
  openPath,
  revealPath,
} from "../api";
import {
  cards,
  conn,
  connect,
  engine,
  eventTick,
  lastError,
  now,
  refresh,
} from "../store";
import { cn } from "~/lib/utils";
import { StatusBadge } from "./Badges";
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
  onOpenSettings?: () => void;
  onError: (m: string) => void;
}) {
  const [info, setInfo] = createSignal<EngineInfo | null>(engine()?.info ?? null);
  const [busy, setBusy] = createSignal(false);
  const [copied, setCopied] = createSignal<string | null>(null);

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
        <Show when={props.onOpenSettings}>
          <Button size="sm" variant="outline" onClick={() => props.onOpenSettings?.()}>
            Settings
          </Button>
        </Show>
      </div>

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
    </section>
  );
}
