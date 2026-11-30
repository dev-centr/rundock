import { For, Match, Show, Switch, createMemo, createSignal, onMount } from "solid-js";
import { Card } from "./api";
import { cards, conn, connect, engine, lastError, refresh, startLive } from "./store";
import CardTile from "./components/CardTile";
import Details from "./components/Details";
import DockModal from "./components/DockModal";
import { RundockMark } from "./components/Icons";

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

  return (
    <div class="app">
      <header class="topbar">
        <div class="brand" onClick={() => setSelected(null)}>
          <RundockMark size={26} />
          <span>Rundock</span>
        </div>
        <div
          class={`conn conn-${conn()}`}
          title={engine()?.path ? `engine: ${engine()!.path}` : lastError() ?? ""}
        >
          <span class="conn-dot" />
          {connLabel()}
          <Show when={conn() === "offline"}>
            <button class="link-btn" onClick={() => void connect()}>
              Retry
            </button>
          </Show>
        </div>
        <div class="topbar-spacer" />
        <input
          class="search"
          type="search"
          placeholder="Filter runs…"
          value={query()}
          onInput={(e) => setQuery(e.currentTarget.value)}
        />
        <button class="btn btn-primary" disabled={conn() !== "connected"} onClick={() => setDockOpen(true)}>
          + Dock
        </button>
      </header>

      <main class="content">
        <Switch>
          <Match when={selected() && current()}>
            <Details card={current()!} onBack={() => setSelected(null)} onError={showError} />
          </Match>
          <Match when={selected() && !current()}>
            <div class="empty">
              <p>That card is gone (destroyed or the engine forgot it).</p>
              <button class="btn" onClick={() => setSelected(null)}>
                Back to all runs
              </button>
            </div>
          </Match>
          <Match when={conn() === "offline" && !cards().length}>
            <div class="empty">
              <RundockMark size={64} />
              <h2>The Rundock engine isn't reachable</h2>
              <p class="muted">{lastError()}</p>
              <button class="btn btn-primary" onClick={() => void connect()}>
                Retry
              </button>
            </div>
          </Match>
          <Match when={true}>
            <section class="section">
              <div class="section-head">
                <h2>Active</h2>
                <span class="count">{active().length}</span>
              </div>
              <Show
                when={active().length}
                fallback={
                  <div class="empty-inline">
                    <Show when={cards().length} fallback={<>Nothing is docked yet. Use <strong>+ Dock</strong>, or let an agent run <code>rundock ensure</code>.</>}>
                      No active runs{query() ? " match this filter" : ""}.
                    </Show>
                  </div>
                }
              >
                <div class="grid">
                  <For each={active()}>{(c) => <CardTile card={c} onSelect={select} onError={showError} />}</For>
                </div>
              </Show>
            </section>

            <Show when={unused().length}>
              <section class="section section-unused">
                <div class="section-head">
                  <h2>Unused</h2>
                  <span class="count">{unused().length}</span>
                  <span class="muted small">No connected chat. Rundock never stops these for you.</span>
                </div>
                <div class="grid">
                  <For each={unused()}>{(c) => <CardTile card={c} onSelect={select} onError={showError} />}</For>
                </div>
              </section>
            </Show>
          </Match>
        </Switch>
      </main>

      <Show when={dockOpen()}>
        <DockModal
          onClose={() => setDockOpen(false)}
          onDocked={async (c) => {
            await refresh();
            setDockOpen(false);
            setSelected(c.key);
          }}
        />
      </Show>

      <Show when={toast()}>
        <div class="toast" role="alert" onClick={() => setToast(null)}>
          {toast()}
        </div>
      </Show>
    </div>
  );
}
