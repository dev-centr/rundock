import { For, Match, Show, Switch, createMemo, createSignal, onMount } from "solid-js";
import { Button } from "~/components/ui/button";
import { TextField, TextFieldInput, TextFieldLabel } from "~/components/ui/text-field";
import { cn } from "~/lib/utils";
import { Card } from "./api";
import { cards, conn, connect, engine, lastError, refresh, startLive } from "./store";
import CardTile from "./components/CardTile";
import Details from "./components/Details";
import DockModal from "./components/DockModal";
import ThemeToggle from "./components/ThemeToggle";
import { RundockMark } from "./components/Icons";

function SectionHead(props: { title: string; count: number; note?: string }) {
  return (
    <div class="mb-3 flex flex-wrap items-baseline gap-x-2.5 gap-y-1">
      <h2 class="text-xs font-semibold uppercase tracking-wider text-muted-foreground">{props.title}</h2>
      <span class="rounded-full border border-border-subtle bg-surface-2 px-2 text-xs text-muted-foreground">{props.count}</span>
      <Show when={props.note}>
        <span class="text-xs text-muted-foreground">{props.note}</span>
      </Show>
    </div>
  );
}

export default function App() {
  const [selected, setSelected] = createSignal<string | null>(null);
  const [query, setQuery] = createSignal("");
  const [dockOpen, setDockOpen] = createSignal(false);
  const [toast, setToast] = createSignal<string | null>(null);
  let toastTimer: number | undefined;

  const showError = (m: string) => {
    setToast(m);
    window.clearTimeout(toastTimer);
    toastTimer = window.setTimeout(() => setToast(null), 7000);
  };

  onMount(() => void startLive());

  const filtered = createMemo(() => {
    const q = query().trim().toLowerCase();
    const list = [...cards()].sort((a, b) => (a.groupId || a.project).localeCompare(b.groupId || b.project) || a.num - b.num);
    if (!q) return list;
    return list.filter((c) =>
      [c.key, c.id, c.url, c.kind, c.status, c.worktree?.branch, c.cwd].some((v) => v && String(v).toLowerCase().includes(q)),
    );
  });
  const active = () => filtered().filter((c) => c.section !== "unused");
  const unused = () => filtered().filter((c) => c.section === "unused");
  const current = createMemo(() => cards().find((c) => c.key === selected()) ?? null);
  const select = (c: Card) => setSelected(c.key);

  const connLabel = () =>
    ({
      connecting: "Starting engine…",
      connected: "Engine connected",
      reconnecting: "Reconnecting…",
      offline: "Engine offline",
    })[conn()];
  const dotClass = () =>
    ({
      connecting: "bg-status-push animate-pulse-dot",
      connected: "bg-status-running shadow-[0_0_0_3px_hsl(var(--status-running)/0.2)]",
      reconnecting: "bg-status-push animate-pulse-dot",
      offline: "bg-status-error",
    })[conn()];

  return (
    <div class="flex h-full flex-col" data-view-check-page="workspace">
      <header class="flex min-h-[56px] items-center gap-3 border-b border-border-subtle bg-surface-1 px-4 py-2">
        <div
          role="status"
          class="inline-flex min-h-[28px] items-center gap-2 rounded-full border border-border-subtle bg-surface-0 px-3 text-xs text-muted-foreground"
          title={engine()?.path ? `engine: ${engine()!.path}` : lastError() ?? ""}
        >
          <span class={cn("size-2 rounded-full", dotClass())} aria-hidden="true" />
          {connLabel()}
        </div>
        <Show when={conn() === "offline"}>
          <Button variant="link" size="xs" onClick={() => void connect()}>
            Retry
          </Button>
        </Show>
        <div class="flex-1" />
        <TextField class="w-full max-w-[260px]" value={query()} onChange={setQuery}>
          <TextFieldLabel class="sr-only">Filter runs</TextFieldLabel>
          <TextFieldInput type="search" placeholder="Filter runs…" class="h-9" />
        </TextField>
        <Button
          size="sm"
          class="h-9"
          aria-disabled={conn() !== "connected" ? "true" : undefined}
          title={conn() !== "connected" ? "Waiting for the engine" : "Start a server, folder, GUI app, or CLI run"}
          onClick={() => conn() === "connected" && setDockOpen(true)}
        >
          <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" aria-hidden="true">
            <path d="M12 5v14M5 12h14" />
          </svg>
          Dock
        </Button>
        <ThemeToggle />
      </header>

      <main class="flex-1 overflow-auto px-4 pb-10 pt-5 sm:px-6">
        <Switch>
          <Match when={selected() && current()}>
            <Details card={current()!} onBack={() => setSelected(null)} onError={showError} />
          </Match>
          <Match when={selected() && !current()}>
            <div class="flex min-h-[60%] flex-col items-center justify-center gap-3 text-center">
              <p>That card is gone (deleted, or the engine forgot it).</p>
              <Button variant="outline" onClick={() => setSelected(null)}>
                Back to all runs
              </Button>
            </div>
          </Match>
          <Match when={conn() === "offline" && !cards().length}>
            <div class="flex min-h-[60%] flex-col items-center justify-center gap-3 text-center">
              <RundockMark size={56} />
              <h2 class="font-display text-xl font-semibold">The Rundock engine isn't reachable</h2>
              <p class="max-w-md text-sm text-muted-foreground">{lastError()}</p>
              <Button onClick={() => void connect()}>Retry</Button>
            </div>
          </Match>
          <Match when={true}>
            <h1 class="sr-only">Rundock runs</h1>
            <section>
              <SectionHead title="Active" count={active().length} />
              <Show
                when={active().length}
                fallback={
                  <div class="rounded-lg border border-dashed border-border-strong/50 px-5 py-6 text-sm text-muted-foreground">
                    <Show
                      when={cards().length}
                      fallback={
                        <>
                          Nothing is docked yet. Use <strong class="text-foreground">Dock</strong>, or let an agent run{" "}
                          <code class="font-mono">rundock ensure</code>.
                        </>
                      }
                    >
                      No active runs{query() ? " match this filter" : ""}.
                    </Show>
                  </div>
                }
              >
                <div class="grid grid-cols-[repeat(auto-fill,minmax(290px,1fr))] gap-3.5">
                  <For each={active()}>{(c) => <CardTile card={c} onSelect={select} onError={showError} />}</For>
                </div>
              </Show>
            </section>

            <Show when={unused().length}>
              <section class="mt-8">
                <SectionHead title="Unused" count={unused().length} note="No connected chat. Rundock never stops these for you." />
                <div class="grid grid-cols-[repeat(auto-fill,minmax(290px,1fr))] gap-3.5">
                  <For each={unused()}>{(c) => <CardTile card={c} onSelect={select} onError={showError} />}</For>
                </div>
              </section>
            </Show>
          </Match>
        </Switch>
      </main>

      <DockModal
        open={dockOpen()}
        onOpenChange={setDockOpen}
        onDocked={async (c) => {
          await refresh();
          setDockOpen(false);
          setSelected(c.key);
        }}
      />

      <Show when={toast()}>
        <div
          role="alert"
          class="fixed bottom-4 right-4 z-[60] max-w-md cursor-pointer whitespace-pre-wrap rounded-lg border border-status-error/40 bg-card px-4 py-3 text-sm shadow-lift"
          onClick={() => setToast(null)}
        >
          {toast()}
        </div>
      </Show>
    </div>
  );
}
