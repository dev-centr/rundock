import { For, Show, createEffect, createSignal, on, onCleanup } from "solid-js";
import {
  Card,
  cardAction,
  destroyCard,
  devcentrStatus,
  fmtAgo,
  fmtDuration,
  fmtTime,
  getOutput,
  isLive,
  isRun,
  joinCommand,
  launchedBy,
  openInDevCentr,
  openPath,
  openUrl,
  revealPath,
} from "../api";
import { eventTick, liveElapsed, now, queueRefresh } from "../store";
import { CardIcon } from "./Icons";
import { StatusBadge, SubsBadge } from "./Badges";
import DevCentrModal from "./DevCentrModal";
import Modal from "./Modal";

/** The detailed status page for one card. */
export default function Details(props: { card: Card; onBack: () => void; onError: (m: string) => void }) {
  const c = () => props.card;
  const [busy, setBusy] = createSignal<string | null>(null);
  const [confirmDelete, setConfirmDelete] = createSignal(false);
  const [invite, setInvite] = createSignal(false);
  const [lines, setLines] = createSignal<string[]>([]);
  const [outErr, setOutErr] = createSignal<string | null>(null);
  const [follow, setFollow] = createSignal(true);
  let outEl: HTMLPreElement | undefined;

  const run = async (label: string, fn: () => Promise<unknown>) => {
    setBusy(label);
    try {
      await fn();
    } catch (e) {
      props.onError(String(e));
    } finally {
      setBusy(null);
      queueRefresh(30);
      void loadOutput();
    }
  };

  const loadOutput = async () => {
    try {
      const o = await getOutput(c(), 500);
      setLines(o.lines ?? []);
      setOutErr(null);
      if (follow() && outEl) queueMicrotask(() => outEl && (outEl.scrollTop = outEl.scrollHeight));
    } catch (e) {
      setOutErr(String(e));
    }
  };

  // Tail the output: fast while live, and again whenever an engine event lands.
  createEffect(on(() => c().key, () => void loadOutput()));
  createEffect(on(eventTick, () => void loadOutput(), { defer: true }));
  const poll = window.setInterval(() => {
    if (isLive(c())) void loadOutput();
  }, 1500);
  onCleanup(() => window.clearInterval(poll));

  const openDevCentr = async () => {
    try {
      const st = await devcentrStatus();
      if (!st.installed) return setInvite(true);
      await openInDevCentr(c().worktree?.path || c().cwd);
    } catch (e) {
      props.onError(String(e));
    }
  };

  const wt = () => c().worktree;
  const dirty = () => !!wt()?.dirtyHash;
  const canOpen = () => !!c().url && isLive(c()) && c().status !== "frozen";

  return (
    <section class="details">
      <button class="back" onClick={props.onBack}>
        ← All runs
      </button>

      <header class="details-head">
        <CardIcon card={c()} size={56} />
        <div class="details-title">
          <h1>
            {c().project}
            <Show when={c().name && c().name !== c().project}>
              <span class="tile-sub"> / {c().name}</span>
            </Show>
          </h1>
          <div class="tile-pills">
            <Show when={c().variant}>
              <span class="pill">{c().variant}</span>
            </Show>
            <Show when={wt()?.label || wt()?.branch}>
              <span class="pill">⎇ {wt()?.branch || wt()?.label}</span>
            </Show>
            <span class="pill pill-id">{c().id}</span>
            <StatusBadge card={c()} />
            <SubsBadge card={c()} />
          </div>
          <Show when={c().url}>
            <a
              class="details-url"
              href={c().url}
              onClick={(e) => {
                e.preventDefault();
                void openUrl(c().url);
              }}
            >
              {c().url}
            </a>
          </Show>
        </div>
        <div class="details-head-right">
          <button class="btn btn-devcentr" onClick={openDevCentr} title="Open this repository in DevCentr">
            Open in DevCentr
          </button>
        </div>
      </header>

      <div class="controls">
        <button class="btn btn-primary" disabled={!canOpen()} onClick={() => run("open", () => openUrl(c().url))}>
          Open URL
        </button>
        <Show when={!isRun(c())}>
          <button
            class="btn"
            disabled={!!busy() || (isLive(c()) && c().status !== "frozen")}
            onClick={() => run("wake", () => cardAction(c(), "wake"))}
          >
            {c().status === "frozen" ? "Resume" : "Start"}
          </button>
        </Show>
        <Show when={isRun(c())}>
          <button class="btn" disabled={!!busy() || isLive(c())} onClick={() => run("rerun", () => cardAction(c(), "rerun"))}>
            Re-run
          </button>
        </Show>
        <button
          class="btn"
          disabled={!!busy() || !(isLive(c()) || c().status === "frozen")}
          onClick={() => run("stop", () => cardAction(c(), "stop"))}
        >
          Stop
        </button>
        <Show when={!isRun(c())}>
          <button
            class="btn"
            disabled={!!busy() || c().status !== "running"}
            onClick={() => run("freeze", () => cardAction(c(), "freeze"))}
            title="Pause the process tree in place and trim its memory; Resume picks up where it left off. Stop ends the process instead."
          >
            Pause
          </button>
        </Show>
        <button
          class="btn"
          disabled={!!busy() || c().pushState === "push-waiting" || c().pushState === "claimed"}
          onClick={() => run("push", () => cardAction(c(), "push"))}
          title="Hand the push to the most recently active connected agent chat"
        >
          Request push
        </button>
        <span class="spacer" />
        <button
          class="btn btn-delete"
          disabled={!!busy()}
          onClick={() => setConfirmDelete(true)}
          title="Stop the process if it is running and clear this card; logs and files stay"
        >
          Delete
        </button>
      </div>

      <Show when={c().pushState && c().pushState !== "idle"}>
        <div class={`notice ${c().pushState === "failed" ? "notice-err" : "notice-info"}`}>
          <strong>Push: {c().pushState}</strong>
          <Show when={c().push?.offeredTo}> — offered to {c().push.offeredTo}</Show>
          <Show when={c().push?.holder}> — held by {c().push.holder}</Show>
          <Show when={c().push?.reason}> — {c().push.reason}</Show>
          <Show when={c().pushState === "push-waiting" && c().connectedSubscribers === 0}>
            <div class="small">No connected chat is subscribed. Open or pick an agent chat for this repo to take the push.</div>
          </Show>
        </div>
      </Show>

      <div class="details-grid">
        <div class="panel">
          <h3>Run</h3>
          <dl class="meta">
            <dt>Status</dt>
            <dd>
              {c().status === "frozen" ? "paused" : c().status}
              <Show when={c().status === "exited" || isRun(c())}>
                <Show when={!isLive(c()) && c().endedAt}> (exit code {c().exitCode})</Show>
              </Show>
              <Show when={c().stale}> · stale: files changed since this run</Show>
            </dd>
            <dt>Elapsed</dt>
            <dd class="mono">{fmtDuration(liveElapsed(c()))}</dd>
            <dt>Started</dt>
            <dd>{fmtTime(c().startedAt)}</dd>
            <Show when={c().endedAt}>
              <dt>Ended</dt>
              <dd>{fmtTime(c().endedAt)}</dd>
            </Show>
            <dt>Launched by</dt>
            <dd>
              {launchedBy(c())}
              <Show when={c().initiator?.via}>
                <span class="muted"> · via {c().initiator.via}</span>
              </Show>
            </dd>
            <Show when={c().initiator?.terminal && launchedBy(c()) !== c().initiator.terminal}>
              <dt>Terminal</dt>
              <dd>{c().initiator.terminal}</dd>
            </Show>
            <dt>Kind</dt>
            <dd>{c().kind}</dd>
            <Show when={c().pid}>
              <dt>PID</dt>
              <dd class="mono">{c().pid}</dd>
            </Show>
            <Show when={c().port}>
              <dt>Port</dt>
              <dd class="mono">
                {c().port}
                {c().portAuto ? " (auto)" : ""}
              </dd>
            </Show>
            <Show when={isRun(c())}>
              <dt>Runs</dt>
              <dd>{c().runCount}</dd>
            </Show>
            <dt>Command</dt>
            <dd class="mono wrap">{c().command?.length ? joinCommand(c().command) : "—"}</dd>
            <dt>Folder</dt>
            <dd class="mono wrap">
              <a href="#" onClick={(e) => (e.preventDefault(), void openPath(c().cwd))}>
                {c().cwd || "—"}
              </a>
            </dd>
            <dt>Log file</dt>
            <dd class="mono wrap">
              <Show when={c().logPath} fallback="—">
                <a href="#" onClick={(e) => (e.preventDefault(), void openPath(c().logPath).catch((x) => props.onError(String(x))))}>
                  {c().logPath}
                </a>
                <button class="link-btn" onClick={() => void revealPath(c().logPath).catch((x) => props.onError(String(x)))}>
                  Show in folder
                </button>
              </Show>
            </dd>
          </dl>
        </div>

        <div class="panel">
          <h3>Worktree</h3>
          <Show when={wt()?.path} fallback={<p class="muted small">Not in a git worktree.</p>}>
          <dl class="meta">
            <dt>Branch</dt>
            <dd>{wt()?.branch || "—"}</dd>
            <dt>HEAD</dt>
            <dd class="mono">{wt()?.head ? wt().head.slice(0, 12) : "—"}</dd>
            <dt>Changes</dt>
            <dd>
              <span class={dirty() ? "warn" : "ok"}>{dirty() ? "uncommitted changes" : "clean"}</span>
            </dd>
            <dt>Path</dt>
            <dd class="mono wrap">{wt()?.path || "—"}</dd>
            <dt>Linked</dt>
            <dd>{wt()?.linked ? "yes (linked worktree)" : "no (main checkout)"}</dd>
          </dl>
          </Show>

          <h3>Connections</h3>
          <Show
            when={c().subscribers?.length}
            fallback={<p class="muted small">No agent chat has subscribed. Cards you dock from here have no subscribers.</p>}
          >
            <table class="subs-table">
              <thead>
                <tr>
                  <th>Harness</th>
                  <th>Chat</th>
                  <th>Status</th>
                  <th>Last active</th>
                </tr>
              </thead>
              <tbody>
                <For each={c().subscribers}>
                  {(s) => (
                    <tr>
                      <td>{s.harness}</td>
                      <td class="mono" title={s.purpose}>
                        {s.chatId}
                      </td>
                      <td>
                        <span class={`badge ${s.status === "connected" ? "status-running" : "status-stopped"}`}>
                          <span class="badge-dot" />
                          {s.status}
                        </span>
                      </td>
                      <td title={fmtTime(s.lastActiveAt)}>{fmtAgo(s.lastActiveAt, now())}</td>
                    </tr>
                  )}
                </For>
              </tbody>
            </table>
          </Show>
        </div>
      </div>

      <div class="panel output-panel">
        <div class="output-head">
          <h3>Live output</h3>
          <label class="check small">
            <input type="checkbox" checked={follow()} onChange={(e) => setFollow(e.currentTarget.checked)} />
            Follow
          </label>
        </div>
        <pre
          class="output"
          ref={outEl}
          onScroll={(e) => {
            const el = e.currentTarget;
            const atBottom = el.scrollHeight - el.scrollTop - el.clientHeight < 24;
            if (atBottom !== follow()) setFollow(atBottom);
          }}
        >
          <Show when={lines().length} fallback={<span class="muted">{outErr() ?? "No output yet."}</span>}>
            {lines().join("\n")}
          </Show>
        </pre>
      </div>

      <Show when={confirmDelete()}>
        <Modal
          title="Delete card?"
          onClose={() => setConfirmDelete(false)}
          footer={
            <>
              <button class="btn" onClick={() => setConfirmDelete(false)}>
                Keep it
              </button>
              <button
                class="btn btn-delete-confirm"
                onClick={() =>
                  run("delete", async () => {
                    await destroyCard(c());
                    setConfirmDelete(false);
                    props.onBack();
                  })
                }
              >
                Delete
              </button>
            </>
          }
        >
          <p>
            Deleting <strong>{c().key}</strong> stops its process if it is running, then clears the card and its subscriber
            list from Rundock.
          </p>
          <p class="muted">
            Log files and the worktree's files are left untouched. You can dock it again any time.
          </p>
        </Modal>
      </Show>

      <Show when={invite()}>
        <DevCentrModal onClose={() => setInvite(false)} />
      </Show>
    </section>
  );
}
