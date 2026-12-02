import { For, JSX, Show, createEffect, createSignal, on, onCleanup } from "solid-js";
import { Badge } from "~/components/ui/badge";
import { Button } from "~/components/ui/button";
import { Card as Panel, CardContent, CardHeader, CardTitle } from "~/components/ui/card";
import { Checkbox } from "~/components/ui/checkbox";
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle } from "~/components/ui/dialog";
import { Separator } from "~/components/ui/separator";
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from "~/components/ui/table";
import { ShellLines } from "~/components/ShellOutput";
import {
  Card,
  CardContext,
  cardAction,
  cardSubtitle,
  cardTags,
  decideDiscovery,
  destroyCard,
  devcentrStatus,
  fmtAgo,
  fmtDuration,
  fmtTime,
  getCardContext,
  getOutput,
  outputLines,
  type OutputLine,
  isBattery,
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
import { cn } from "~/lib/utils";
import ActionButton from "./ActionButton";
import ContextToolbars from "./ContextToolbars";
import { CardIcon } from "./Icons";
import { StatusBadge, SubsBadge } from "./Badges";
import DevCentrModal from "./DevCentrModal";

function Meta(props: { label: string; children: JSX.Element; mono?: boolean }) {
  return (
    <>
      <dt class="text-muted-foreground">{props.label}</dt>
      <dd class={cn("min-w-0 break-words", props.mono && "font-mono text-[13px]")}>{props.children}</dd>
    </>
  );
}

/** Remember discovered Environment / Settings context across Details mounts so bars never flash or unload. */
const contextCache = new Map<string, CardContext>();

const contextCacheKey = (c: Card) => `${c.key}|${c.cwd}|${c.command?.join("\0") ?? ""}`;

/** The detailed status page for one card. */
export default function Details(props: { card: Card; onBack: () => void; onError: (m: string) => void }) {
  const c = () => props.card;
  const [busy, setBusy] = createSignal<string | null>(null);
  const [confirmDelete, setConfirmDelete] = createSignal(false);
  const [invite, setInvite] = createSignal(false);
  const [lines, setLines] = createSignal<OutputLine[]>([]);
  const [outErr, setOutErr] = createSignal<string | null>(null);
  const [follow, setFollow] = createSignal(true);
  const [selectedStep, setSelectedStep] = createSignal<number | undefined>(undefined);
  const [context, setContext] = createSignal<CardContext | null>(contextCache.get(contextCacheKey(props.card)) ?? null);
  const [contextLoading, setContextLoading] = createSignal(!contextCache.has(contextCacheKey(props.card)));
  let outEl: HTMLPreElement | undefined;
  let contextReqSeq = 0;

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
      const o = await getOutput(c(), 500, selectedStep());
      setLines(outputLines(o));
      setOutErr(null);
      if (follow() && outEl) queueMicrotask(() => outEl && (outEl.scrollTop = outEl.scrollHeight));
    } catch (e) {
      setOutErr(String(e));
    }
  };

  const loadContext = async () => {
    const card = c();
    const key = contextCacheKey(card);
    const cached = contextCache.get(key) ?? null;
    const reqId = ++contextReqSeq;
    if (cached) {
      setContext(cached);
      setContextLoading(false);
    } else {
      setContext(null);
      setContextLoading(true);
    }
    try {
      const ctx = await getCardContext(card);
      contextCache.set(key, ctx);
      if (reqId === contextReqSeq) {
        setContext(ctx);
      }
    } catch {
      // Keep any previously cached context instead of unloading the bars.
      if (reqId === contextReqSeq && !cached) {
        setContext(null);
      }
    } finally {
      if (reqId === contextReqSeq) {
        setContextLoading(false);
      }
    }
  };

  createEffect(
    on(
      () => contextCacheKey(c()),
      () => {
        setSelectedStep(undefined);
        void loadOutput();
        void loadContext();
      },
    ),
  );
  createEffect(on(selectedStep, () => void loadOutput(), { defer: true }));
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
  const paused = () => c().status === "frozen";
  const running = () => isLive(c()) && !paused();
  const pushing = () => c().pushState === "push-waiting" || c().pushState === "claimed";
  const busyReason = () => busy() && "Working on the last action…";

  return (
    <section class="mx-auto flex max-w-6xl flex-col gap-4">
      <header class="flex flex-wrap items-start gap-4">
        <CardIcon card={c()} size={56} />
        <div class="flex min-w-0 flex-1 flex-col gap-1.5">
          <h1 class="truncate font-display text-2xl font-semibold tracking-tight">
            {c().project}
            <Show when={cardSubtitle(c())}>
              <span class="font-medium text-muted-foreground"> / {cardSubtitle(c())}</span>
            </Show>
          </h1>
          <div class="flex flex-wrap items-center gap-1.5">
            <For each={cardTags(c())}>
              {(tag) => (
                <Badge round variant="outline" class="font-medium">
                  {tag}
                </Badge>
              )}
            </For>
            <Badge round variant="subtle">
              {c().id}
            </Badge>
            <StatusBadge card={c()} />
            <SubsBadge card={c()} />
            <Show when={isBattery(c())}>
              <Badge round variant="outline" class="font-mono">
                {c().stepSummary
                  ? `Battery ${c().stepSummary!.passed}/${c().stepSummary!.total}`
                  : `Battery (${c().steps?.length ?? 0})`}
              </Badge>
            </Show>
            <Show when={c().observed}>
              <Badge round variant="outline" title="Rundock did not start this process. It was already running. Take over to capture its output.">
                External
              </Badge>
            </Show>
            <Show when={c().transient}>
              <Badge
                round
                variant="subtle"
                title={
                  c().observed
                    ? "No matching server card in .devcentr.sdl. Removed when this process stops, unless that file defines it first."
                    : "One-off run"
                }
              >
                Transient
              </Badge>
            </Show>
            <Show when={c().archived}>
              <Badge round variant="subtle">
                Archived
              </Badge>
            </Show>
          </div>
          <Show when={c().url}>
            <a
              class="w-fit font-mono text-sm"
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
        <div class="ml-auto">
          <Button variant="outline" onClick={openDevCentr} title="Open this repository in DevCentr">
            Open in DevCentr
          </Button>
        </div>
      </header>

      <div class="flex flex-col gap-2">
        <div
          role="toolbar"
          aria-label="Run actions"
          class="flex flex-wrap items-center gap-2 rounded-lg border border-toolbar-1-border bg-toolbar-1 p-2.5 shadow-tile"
        >
          <ActionButton
            reason={
              busyReason() ||
              (!c().url
                ? c().observed
                  ? "This port is not serving a web page"
                  : "This card has no URL"
                : !running()
                  ? paused()
                    ? "Resume the card first"
                    : "Start the card first"
                  : false)
            }
            onClick={() => run("open", () => openUrl(c().url))}
          >
            Open URL
          </ActionButton>
          <Show
            when={!isRun(c())}
            fallback={
              <ActionButton
                variant="outline"
                reason={busyReason() || (isLive(c()) && "This run is still going")}
                onClick={() => run("rerun", () => cardAction(c(), "rerun"))}
              >
                Re-run
              </ActionButton>
            }
          >
            <ActionButton
              variant="outline"
              reason={busyReason() || (running() && "Already running")}
              tip={paused() ? "Resume the paused process tree" : "Start this card"}
              onClick={() => run("wake", () => cardAction(c(), "wake"))}
            >
              {paused() ? "Resume" : "Start"}
            </ActionButton>
          </Show>
          <ActionButton
            variant="outline"
            reason={busyReason() || (!(isLive(c()) || paused()) && "Not running")}
            tip="End the process tree. The card, subscribers, and log stay."
            onClick={() => run("stop", () => cardAction(c(), "stop"))}
          >
            Stop
          </ActionButton>
          <Show when={!isRun(c())}>
            <ActionButton
              variant="outline"
              reason={busyReason() || (paused() ? "Already paused" : c().status !== "running" && "Only a running card can be paused")}
              tip="Pause the process tree in place and trim its memory; Resume picks up where it left off."
              onClick={() => run("freeze", () => cardAction(c(), "freeze"))}
            >
              Pause
            </ActionButton>
          </Show>
          <Show when={c().observed}>
            <ActionButton
              variant="outline"
              reason={busyReason() || (!c().command?.length && "No command line was captured for this process")}
              tip="Stop the external process and relaunch it inside Rundock for live colorized logs"
              onClick={() => run("takeover", () => cardAction(c(), "takeover"))}
            >
              Take over
            </ActionButton>
            <Show when={c().cwd}>
              <ActionButton
                variant="outline"
                reason={busyReason()}
                tip={`Add ${c().cwd} to discovery exclude rules so future processes here are ignored`}
                onClick={() => run("exclude", () => decideDiscovery("", "exclude", c().cwd))}
              >
                Exclude folder
              </ActionButton>
            </Show>
          </Show>
          <ActionButton
            variant="outline"
            reason={busyReason() || (pushing() && "A push hand-off is already in progress")}
            tip="Hand the push to the most recently active connected agent chat"
            onClick={() => run("push", () => cardAction(c(), "push"))}
          >
            Request push
          </ActionButton>
          <span class="flex-1" />
          <ActionButton
            variant="outline"
            reason={busyReason() || (!c().archived && isLive(c()) && "Stop the card before archiving")}
            tip={
              c().archived
                ? "Restore this card back to your main dock"
                : "Move this finished card out of Active/Unused into Archived; logs stay"
            }
            onClick={() => run(c().archived ? "unarchive" : "archive", () => cardAction(c(), c().archived ? "unarchive" : "archive"))}
          >
            {c().archived ? "Unarchive" : "Archive"}
          </ActionButton>
          <ActionButton
            variant="delete"
            reason={busyReason()}
            tip="Stop the process if it is running and clear this card; logs and files stay"
            onClick={() => setConfirmDelete(true)}
          >
            Delete
          </ActionButton>
        </div>

        <ContextToolbars card={c()} context={context()} loading={contextLoading()} onError={props.onError} />
      </div>

      <Show when={c().observed}>
        <div role="status" class="rounded-lg border border-border-strong/50 bg-surface-2/60 px-4 py-3 text-sm text-muted-foreground">
          <strong class="text-foreground">Already running when Rundock found it.</strong> Rundock did not start this process
          {c().pid ? ` (PID ${c().pid})` : ""}. Stop and Pause work immediately. Take over restarts it inside Rundock so the log is captured here.
          <Show when={!c().url && c().port}>
            {" "}
            Nothing is served as a web page on this port, so there is nothing to open.
          </Show>
        </div>
      </Show>

      <Show when={c().pushState && c().pushState !== "idle"}>
        <div
          role="status"
          class={cn(
            "rounded-lg border px-4 py-3 text-sm",
            c().pushState === "failed" ? "border-status-error/40 bg-status-error/10" : "border-status-push/40 bg-status-push/10",
          )}
        >
          <strong class={c().pushState === "failed" ? "text-status-error" : "text-status-push"}>Push: {c().pushState}</strong>
          <Show when={c().push?.offeredTo}> — offered to {c().push.offeredTo}</Show>
          <Show when={c().push?.holder}> — held by {c().push.holder}</Show>
          <Show when={c().push?.reason}> — {c().push.reason}</Show>
          <Show when={c().pushState === "push-waiting" && c().connectedSubscribers === 0}>
            <div class="mt-1 text-muted-foreground">
              No connected chat is subscribed. Open or pick an agent chat for this repo to take the push.
            </div>
          </Show>
        </div>
      </Show>

      <div class="grid grid-cols-1 gap-4 lg:grid-cols-2">
        <Panel>
          <CardHeader class="pb-3">
            <CardTitle class="text-xs font-semibold uppercase tracking-wider text-muted-foreground">Run</CardTitle>
          </CardHeader>
          <CardContent>
            <dl class="grid grid-cols-[7.5rem_1fr] gap-x-3 gap-y-2 text-sm">
              <Meta label="Status">
                {paused() ? "paused" : c().status}
                <Show when={!isLive(c()) && c().endedAt && (c().status === "exited" || isRun(c()))}> (exit code {c().exitCode})</Show>
                <Show when={c().stale}>
                  <span class="text-status-push"> · stale: files changed since this run</span>
                </Show>
              </Meta>
              <Meta label="Elapsed" mono>
                {fmtDuration(liveElapsed(c()))}
              </Meta>
              <Meta label="Started">{fmtTime(c().startedAt)}</Meta>
              <Show when={c().endedAt}>
                <Meta label="Ended">{fmtTime(c().endedAt)}</Meta>
              </Show>
              <Meta label="Launched by">
                {launchedBy(c())}
                <Show when={c().initiator?.via}>
                  <span class="text-muted-foreground"> · via {c().initiator.via}</span>
                </Show>
              </Meta>
              <Show when={c().initiator?.terminal && launchedBy(c()) !== c().initiator.terminal}>
                <Meta label="Terminal">{c().initiator.terminal}</Meta>
              </Show>
              <Meta label="Kind">{c().kind}</Meta>
              <Show when={c().pid}>
                <Meta label="PID" mono>
                  {c().pid}
                </Meta>
              </Show>
              <Show when={c().port}>
                <Meta label="Port" mono>
                  {c().port}
                  {c().portAuto ? " (auto)" : ""}
                </Meta>
              </Show>
              <Show when={isRun(c())}>
                <Meta label="Runs">{c().runCount}</Meta>
              </Show>
              <Meta label="Command" mono>
                {c().command?.length ? joinCommand(c().command) : "—"}
              </Meta>
              <Meta label="Folder" mono>
                <Show when={c().cwd} fallback="—">
                  <a
                    href="#"
                    class="break-all"
                    title="Open folder on disk"
                    onClick={(e) => (e.preventDefault(), void openPath(c().cwd).catch((x) => props.onError(String(x))))}
                  >
                    {c().cwd}
                  </a>
                  <div>
                    <Button
                      variant="link"
                      size="xs"
                      class="font-sans"
                      onClick={() => void openPath(c().cwd).catch((x) => props.onError(String(x)))}
                    >
                      Open folder
                    </Button>
                  </div>
                </Show>
              </Meta>
              <Meta label="Log file" mono>
                <Show when={c().logPath} fallback="—">
                  <a href="#" class="break-all" onClick={(e) => (e.preventDefault(), void openPath(c().logPath).catch((x) => props.onError(String(x))))}>
                    {c().logPath}
                  </a>
                  <div>
                    <Button variant="link" size="xs" class="font-sans" onClick={() => void revealPath(c().logPath).catch((x) => props.onError(String(x)))}>
                      Show in folder
                    </Button>
                  </div>
                </Show>
              </Meta>
            </dl>
          </CardContent>
        </Panel>

        <Panel>
          <CardHeader class="pb-3">
            <CardTitle class="text-xs font-semibold uppercase tracking-wider text-muted-foreground">Worktree</CardTitle>
          </CardHeader>
          <CardContent>
            <Show when={wt()?.path} fallback={<p class="text-sm text-muted-foreground">Not in a git worktree.</p>}>
              <dl class="grid grid-cols-[7.5rem_1fr] gap-x-3 gap-y-2 text-sm">
                <Meta label="Branch">{wt()?.branch || "—"}</Meta>
                <Meta label="HEAD" mono>
                  {wt()?.head ? wt().head.slice(0, 12) : "—"}
                </Meta>
                <Meta label="Changes">
                  <span class={dirty() ? "text-status-push" : "text-status-running"}>{dirty() ? "uncommitted changes" : "clean"}</span>
                </Meta>
                <Meta label="Path" mono>
                  <Show when={wt()?.path} fallback="—">
                    <a
                      href="#"
                      class="break-all"
                      title="Open worktree folder on disk"
                      onClick={(e) => (e.preventDefault(), void openPath(wt()!.path).catch((x) => props.onError(String(x))))}
                    >
                      {wt()?.path}
                    </a>
                    <div>
                      <Button
                        variant="link"
                        size="xs"
                        class="font-sans"
                        onClick={() => void openPath(wt()!.path).catch((x) => props.onError(String(x)))}
                      >
                        Open folder
                      </Button>
                    </div>
                  </Show>
                </Meta>
                <Meta label="Linked">{wt()?.linked ? "yes (linked worktree)" : "no (main checkout)"}</Meta>
              </dl>
            </Show>
            <Separator class="my-4" />
            <h3 class="mb-2 text-xs font-semibold uppercase tracking-wider text-muted-foreground">Connections</h3>
            <Show
              when={c().subscribers?.length}
              fallback={<p class="text-sm text-muted-foreground">No agent chat has subscribed. Cards you dock from here have no subscribers.</p>}
            >
              <Table>
                <TableHeader>
                  <TableRow>
                    <TableHead>Harness</TableHead>
                    <TableHead>Chat</TableHead>
                    <TableHead>Status</TableHead>
                    <TableHead>Last active</TableHead>
                  </TableRow>
                </TableHeader>
                <TableBody>
                  <For each={c().subscribers}>
                    {(s) => (
                      <TableRow>
                        <TableCell>{s.harness}</TableCell>
                        <TableCell class="font-mono text-xs" title={s.purpose}>
                          {s.chatId}
                        </TableCell>
                        <TableCell>
                          <Badge round variant={s.status === "connected" ? "running" : "stopped"}>
                            <span class="size-1.5 rounded-full bg-current" aria-hidden="true" />
                            {s.status}
                          </Badge>
                        </TableCell>
                        <TableCell title={fmtTime(s.lastActiveAt)}>{fmtAgo(s.lastActiveAt, now())}</TableCell>
                      </TableRow>
                    )}
                  </For>
                </TableBody>
              </Table>
            </Show>
          </CardContent>
        </Panel>
      </div>

      <Show when={isBattery(c()) && c().steps?.length}>
        <Panel>
          <CardHeader class="flex-row flex-wrap items-center justify-between gap-2 space-y-0 pb-3">
            <div class="flex items-center gap-2">
              <CardTitle class="text-xs font-semibold uppercase tracking-wider text-muted-foreground">Execution battery</CardTitle>
              <Show when={c().stepSummary}>
                <Badge round variant="subtle" class="font-mono text-[11px]">
                  {c().stepSummary!.passed} passed
                  <Show when={c().stepSummary!.failed > 0}> · {c().stepSummary!.failed} failed</Show>
                  <Show when={c().stepSummary!.skipped > 0}> · {c().stepSummary!.skipped} skipped</Show>
                  {" / "}
                  {c().stepSummary!.total}
                </Badge>
              </Show>
              <Show when={c().continueOnError}>
                <Badge round variant="outline" class="text-[11px]">
                  continue on error
                </Badge>
              </Show>
            </div>
            <Show when={selectedStep() !== undefined}>
              <Button variant="link" size="xs" onClick={() => setSelectedStep(undefined)}>
                Show all steps output
              </Button>
            </Show>
          </CardHeader>
          <CardContent class="space-y-1.5">
            <For each={c().steps}>
              {(st) => {
                const active = () => selectedStep() === st.index;
                const badgeVariant = () => {
                  switch (st.status) {
                    case "succeeded":
                      return "running" as const;
                    case "running":
                      return "push" as const;
                    case "failed":
                      return "error" as const;
                    case "stopped":
                      return "paused" as const;
                    default:
                      return "stopped" as const;
                  }
                };
                return (
                  <button
                    type="button"
                    class={cn(
                      "flex w-full flex-wrap items-center justify-between gap-3 rounded-md border px-3 py-2 text-left text-sm transition-colors",
                      active()
                        ? "border-primary/60 bg-surface-2"
                        : "border-border-subtle bg-surface-0 hover:border-border-strong/60 hover:bg-surface-2/60",
                    )}
                    onClick={() => setSelectedStep((cur) => (cur === st.index ? undefined : st.index))}
                  >
                    <div class="flex min-w-0 flex-1 items-center gap-2.5">
                      <span class="w-5 shrink-0 font-mono text-xs text-muted-foreground">{st.index + 1}.</span>
                      <div class="min-w-0 flex-1">
                        <div class="flex flex-wrap items-center gap-2">
                          <span class="font-medium text-foreground">{st.label}</span>
                          <Show when={st.cwd}>
                            <span class="font-mono text-[11px] text-muted-foreground">in {st.cwd}</span>
                          </Show>
                        </div>
                        <div class="truncate font-mono text-xs text-muted-foreground">{joinCommand(st.command)}</div>
                      </div>
                    </div>
                    <div class="flex shrink-0 items-center gap-2">
                      <Show when={st.elapsedSec > 0 || st.status === "running"}>
                        <span class="font-mono text-xs text-muted-foreground">{fmtDuration(st.elapsedSec)}</span>
                      </Show>
                      <Show when={st.status === "failed" || (st.status === "succeeded" && st.exitCode !== 0)}>
                        <span class="font-mono text-xs text-status-error">exit {st.exitCode}</span>
                      </Show>
                      <Badge round variant={badgeVariant()}>
                        <span
                          class={cn("size-1.5 rounded-full bg-current", st.status === "running" && "animate-pulse-dot")}
                          aria-hidden="true"
                        />
                        {st.status}
                      </Badge>
                    </div>
                  </button>
                );
              }}
            </For>
          </CardContent>
        </Panel>
      </Show>

      <Panel>
        <CardHeader class="flex-row items-center justify-between space-y-0 pb-3">
          <div class="flex items-center gap-2">
            <CardTitle class="text-xs font-semibold uppercase tracking-wider text-muted-foreground">
              <Show
                when={selectedStep() !== undefined && c().steps?.[selectedStep()!]}
                fallback="Live output"
              >
                {(st) => `Step ${st().index + 1} output · ${st().label}`}
              </Show>
            </CardTitle>
            <Show when={selectedStep() !== undefined}>
              <Button variant="link" size="xs" onClick={() => setSelectedStep(undefined)}>
                All steps
              </Button>
            </Show>
          </div>
          <Checkbox checked={follow()} onChange={setFollow} label="Follow" />
        </CardHeader>
        <CardContent>
          <pre
            ref={outEl}
            tabindex="0"
            aria-label="Live output"
            class="sc-output m-0 h-[360px] overflow-auto whitespace-pre-wrap break-words rounded-md border border-border-subtle bg-terminal p-3 font-mono text-[12.5px] leading-relaxed text-terminal-foreground focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring"
            onScroll={(e) => {
              const el = e.currentTarget;
              const atBottom = el.scrollHeight - el.scrollTop - el.clientHeight < 24;
              if (atBottom !== follow()) setFollow(atBottom);
            }}
          >
            <Show when={lines().length} fallback={<span class="text-terminal-muted">{outErr() ?? "No output yet."}</span>}>
              <ShellLines lines={lines()} />
            </Show>
          </pre>
        </CardContent>
      </Panel>

      <Dialog open={confirmDelete()} onOpenChange={setConfirmDelete}>
        <DialogContent>
          <DialogHeader>
            <DialogTitle>Delete card?</DialogTitle>
            <DialogDescription>
              Deleting <strong class="text-foreground">{c().key}</strong> stops its process if it is running, then removes the card
              and its subscriber list from Rundock.
            </DialogDescription>
          </DialogHeader>
          <p class="text-sm text-muted-foreground">Log files and the worktree's files are left untouched. You can dock it again any time.</p>
          <DialogFooter>
            <Button variant="outline" onClick={() => setConfirmDelete(false)}>
              Keep it
            </Button>
            <Button
              variant="delete-confirm"
              disabled={!!busy()}
              onClick={() =>
                run("delete", async () => {
                  await destroyCard(c());
                  setConfirmDelete(false);
                  props.onBack();
                })
              }
            >
              Delete
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>

      <DevCentrModal open={invite()} onOpenChange={setInvite} />
    </section>
  );
}
