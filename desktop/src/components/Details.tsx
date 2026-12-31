import { For, JSX, Show, createEffect, createMemo, createSignal, on, onCleanup } from "solid-js";
import { Badge } from "~/components/ui/badge";
import { Button } from "~/components/ui/button";
import { Card as Panel, CardContent, CardHeader, CardTitle } from "~/components/ui/card";
import { Checkbox } from "~/components/ui/checkbox";
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle } from "~/components/ui/dialog";
import { Separator } from "~/components/ui/separator";
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from "~/components/ui/table";
import { Tip, Tooltip, TooltipContent, TooltipTrigger } from "~/components/ui/tooltip";
import { ShellLines } from "~/components/ShellOutput";
import {
  Card,
  CardContext,
  cardAction,
  cardSecondLine,
  destroyCard,
  devcentrStatus,
  extractExeIcon,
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
  openHarnessChat,
  openInDevCentr,
  openPath,
  openUrl,
  revealPath,
} from "../api";
import { eventTick, liveElapsed, now, queueRefresh, retainArchived, retainStopped } from "../store";
import { cn } from "~/lib/utils";
import ActionButton from "./ActionButton";
import ContextToolbars from "./ContextToolbars";
import { CardIcon, DevCentrMark } from "./Icons";
import { StatusBadge, SubsBadge } from "./Badges";
import DevCentrModal from "./DevCentrModal";
import ExcludeDialog from "./ExcludeDialog";
import SendToAgentModal, { type SendToAgentTab } from "./SendToAgentModal";

const tbIcon = "size-4 shrink-0";

function PlayIcon() {
  return (
    <svg viewBox="0 0 24 24" class={tbIcon} fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
      <polygon points="6 3 20 12 6 21 6 3" />
    </svg>
  );
}
function StopIcon() {
  return (
    <svg viewBox="0 0 24 24" class={tbIcon} fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
      <rect x="6" y="6" width="12" height="12" rx="1.5" />
    </svg>
  );
}
function PauseIcon() {
  return (
    <svg viewBox="0 0 24 24" class={tbIcon} fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
      <rect x="6" y="4" width="4" height="16" rx="1" />
      <rect x="14" y="4" width="4" height="16" rx="1" />
    </svg>
  );
}
function RerunIcon() {
  return (
    <svg viewBox="0 0 24 24" class={tbIcon} fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
      <path d="M3 12a9 9 0 1 0 3-6.7L3 8" />
      <path d="M3 3v5h5" />
    </svg>
  );
}
function BanIcon() {
  return (
    <svg viewBox="0 0 24 24" class={tbIcon} fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
      <circle cx="12" cy="12" r="9" />
      <path d="m5.6 5.6 12.8 12.8" />
    </svg>
  );
}
function SendIcon() {
  return (
    <svg viewBox="0 0 24 24" class={tbIcon} fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
      <path d="M22 2 11 13" />
      <path d="m22 2-7 20-4-9-9-4Z" />
    </svg>
  );
}
function ArchiveIcon() {
  return (
    <svg viewBox="0 0 24 24" class={tbIcon} fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
      <rect x="2" y="3" width="20" height="5" rx="1" />
      <path d="M4 8v11a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V8" />
      <path d="M10 12h4" />
    </svg>
  );
}
function TrashIcon() {
  return (
    <svg viewBox="0 0 24 24" class={tbIcon} fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
      <path d="M3 6h18" />
      <path d="M8 6V4a2 2 0 0 1 2-2h4a2 2 0 0 1 2 2v2" />
      <path d="M19 6l-1 14a2 2 0 0 1-2 2H8a2 2 0 0 1-2-2L5 6" />
    </svg>
  );
}

function FolderLink(props: { path: string; onOpen: (path: string) => void }) {
  return (
    <Tip text="Open folder" class="inline">
      <a
        href="#"
        class="break-all underline decoration-current/40 underline-offset-2"
        onClick={(e) => {
          e.preventDefault();
          if (window.getSelection()?.toString()) return;
          props.onOpen(props.path);
        }}
      >
        {props.path}
        <svg
          viewBox="0 0 24 24"
          class="ml-1 inline size-3.5 align-[-0.125em]"
          fill="none"
          stroke="currentColor"
          stroke-width="2"
          stroke-linecap="round"
          stroke-linejoin="round"
          aria-hidden="true"
        >
          <path d="M15 3h6v6" />
          <path d="M10 14 21 3" />
          <path d="M18 13v6a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V8a2 2 0 0 1 2-2h6" />
        </svg>
        <span class="sr-only"> Open folder</span>
      </a>
    </Tip>
  );
}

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
/** Dedup in-flight context requests per key so spinners never pile up. */
const inflightContext = new Map<string, Promise<CardContext>>();
const starterIconCache = new Map<string, string | null>();

const CONTEXT_TIMEOUT_MS = 15_000;
const contextCacheKey = (c: Card) => `${c.key}|${c.cwd}|${c.command?.join("\0") ?? ""}`;

/** The detailed status page for one card. */
export default function Details(props: { card: Card; onBack: () => void; onError: (m: string) => void }) {
  const c = () => props.card;
  const ctxKey = createMemo(() => contextCacheKey(c()));
  const [busy, setBusy] = createSignal<string | null>(null);
  const [confirmDelete, setConfirmDelete] = createSignal(false);
  const [invite, setInvite] = createSignal(false);
  const [excludeOpen, setExcludeOpen] = createSignal(false);
  const [agentOpen, setAgentOpen] = createSignal(false);
  const [agentTab, setAgentTab] = createSignal<SendToAgentTab>("push");
  const [starterIcon, setStarterIcon] = createSignal<string | null>(null);
  const [stopTriedPid, setStopTriedPid] = createSignal<number | null>(null);
  const [lines, setLines] = createSignal<OutputLine[]>([]);
  const [notice, setNotice] = createSignal<string | null>(null);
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
      setNotice(o.notice ?? null);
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
      let pending = inflightContext.get(key);
      if (!pending) {
        const timeout = new Promise<never>((_, reject) =>
          window.setTimeout(() => reject(new Error("Context detection timed out")), CONTEXT_TIMEOUT_MS),
        );
        pending = Promise.race([getCardContext(card), timeout]).finally(() => {
          inflightContext.delete(key);
        });
        inflightContext.set(key, pending);
      }
      const ctx = await pending;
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
    on(ctxKey, () => {
      setSelectedStep(undefined);
      void loadOutput();
      void loadContext();
    }),
  );

  const starterExe = createMemo(() => c().initiator?.starterExePath || "");
  createEffect(
    on(starterExe, (exe) => {
      if (!exe) {
        setStarterIcon(null);
        return;
      }
      if (starterIconCache.has(exe)) {
        setStarterIcon(starterIconCache.get(exe) ?? null);
        return;
      }
      setStarterIcon(null);
      void extractExeIcon(exe)
        .then((url) => {
          starterIconCache.set(exe, url ?? null);
          if (starterExe() === exe) setStarterIcon(url ?? null);
        })
        .catch(() => {
          starterIconCache.set(exe, null);
        });
    }),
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
  const stoppedState = () => !(isLive(c()) || paused());
  const busyReason = () => busy() && "Working on the last action…";
  const openSendToAgent = (tab: SendToAgentTab) => {
    setAgentTab(tab);
    setAgentOpen(true);
  };
  const wtBadgeLabel = () => wt()?.branch || wt()?.label || "";
  const commandSummary = () => (c().command?.length ? joinCommand(c().command) : cardSecondLine(c()));

  createEffect(() => {
    const pid = c().pid;
    if (!pid || stoppedState()) {
      setStopTriedPid(null);
    }
  });

  const handleStop = async () => {
    const pidBefore = c().pid;
    let updated: Card | undefined;
    await run("stop", async () => {
      updated = await cardAction(c(), "stop");
    });
    if (!retainStopped() && updated && (updated.status === "stopped" || updated.status === "exited")) {
      props.onBack();
      return;
    }
    if (pidBefore > 0 && c().pid === pidBefore && (isLive(c()) || paused())) {
      setStopTriedPid(pidBefore);
    }
  };

  const startDisabled = () => !!busyReason() || running();
  const stopDisabled = () => !!busyReason() || stoppedState();
  const pauseDisabled = () => !!busyReason() || paused() || c().status !== "running";

  const passiveEdgeBase =
    "relative gap-1.5 overflow-hidden after:pointer-events-none after:absolute after:inset-x-0 after:bottom-0 after:h-[2.5px] after:transition-colors";

  const startBtnCls = () =>
    running()
      ? "gap-1.5 border-emerald-500/75 bg-emerald-500/20 font-semibold text-emerald-700 aria-disabled:opacity-100 aria-disabled:hover:bg-emerald-500/20 dark:text-emerald-300"
      : startDisabled()
        ? "gap-1.5"
        : cn(passiveEdgeBase, "after:bg-emerald-500/85 hover:after:bg-emerald-500 dark:after:bg-emerald-400/85");
  const stopBtnCls = () =>
    stoppedState()
      ? "gap-1.5 border-red-500/75 bg-red-500/20 font-semibold text-red-700 aria-disabled:opacity-100 aria-disabled:hover:bg-red-500/20 dark:text-red-300"
      : stopDisabled()
        ? "gap-1.5"
        : cn(passiveEdgeBase, "after:bg-red-500/85 hover:after:bg-red-500 dark:after:bg-red-400/85");
  const pauseBtnCls = () =>
    paused()
      ? "gap-1.5 border-amber-500/75 bg-amber-500/20 font-semibold text-amber-800 aria-disabled:opacity-100 aria-disabled:hover:bg-amber-500/20 dark:text-amber-300"
      : pauseDisabled()
        ? "gap-1.5"
        : cn(passiveEdgeBase, "after:bg-amber-500/85 hover:after:bg-amber-500 dark:after:bg-amber-400/85");
  const excludeBtnCls =
    "gap-1.5 border-border-strong bg-white text-zinc-900 hover:bg-zinc-100 dark:border-white/75 dark:bg-white dark:text-zinc-950 dark:hover:bg-zinc-200";
  const sendAgentBtnCls =
    "gap-1.5 border-sky-500/60 bg-sky-500/15 text-sky-700 hover:bg-sky-500/25 dark:border-sky-400/60 dark:bg-sky-500/20 dark:text-sky-300 dark:hover:bg-sky-500/30";

  return (
    <section class="mx-auto flex max-w-6xl flex-col gap-4">
      <header class="flex flex-col gap-2">
        <div class="flex flex-wrap items-center justify-between gap-x-4 gap-y-2">
          <div class="flex min-w-0 flex-1 items-center gap-3">
            <CardIcon card={c()} size={38} />
            <div class="flex min-w-0 flex-wrap items-center gap-2">
              <h1 class="truncate font-display text-2xl font-semibold leading-tight tracking-tight">{c().project}</h1>
              <Show when={wtBadgeLabel()}>
                <Tooltip>
                  <TooltipTrigger
                    as={Badge}
                    round
                    variant="outline"
                    class="shrink-0 gap-1 border-border-strong/60 bg-surface-2 font-mono text-xs text-foreground"
                  >
                    <svg viewBox="0 0 24 24" class="size-3 shrink-0" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
                      <line x1="6" y1="3" x2="6" y2="15" />
                      <circle cx="18" cy="6" r="3" />
                      <circle cx="6" cy="18" r="3" />
                      <path d="M18 9a9 9 0 0 1-9 9" />
                    </svg>
                    {wtBadgeLabel()}
                  </TooltipTrigger>
                  <TooltipContent>{wt()?.path ? `Worktree: ${wt()!.path}` : `Worktree: ${wtBadgeLabel()}`}</TooltipContent>
                </Tooltip>
              </Show>
              <Show when={c().observed}>
                <Tooltip>
                  <TooltipTrigger as={Badge} round variant="outline" class="shrink-0">
                    Detected
                  </TooltipTrigger>
                  <TooltipContent>Rundock found this process already running outside of Rundock.</TooltipContent>
                </Tooltip>
              </Show>
            </div>
          </div>
          <div class="ml-auto flex shrink-0 items-center gap-2">
            <span class="text-xs font-medium text-muted-foreground">Open in</span>
            <Tooltip>
              <TooltipTrigger as={Button} variant="outline" class="gap-2" onClick={openDevCentr}>
                <DevCentrMark class="size-4" />
                <span>DevCentr</span>
              </TooltipTrigger>
              <TooltipContent>Open this repository in DevCentr</TooltipContent>
            </Tooltip>
          </div>
        </div>
        <div class="flex flex-col gap-1.5">
          <div class="flex flex-wrap items-center gap-1.5">
            <Tooltip>
              <TooltipTrigger as={Badge} round variant="subtle">
                {c().id}
              </TooltipTrigger>
              <TooltipContent>{`Command id. Example: rundock stop "${c().id}"`}</TooltipContent>
            </Tooltip>
            <StatusBadge card={c()} />
            <SubsBadge card={c()} />
            <Show when={isBattery(c())}>
              <Badge round variant="outline" class="font-mono">
                {c().stepSummary
                  ? `Battery ${c().stepSummary!.passed}/${c().stepSummary!.total}`
                  : `Battery (${c().steps?.length ?? 0})`}
              </Badge>
            </Show>
            <Show when={c().archived}>
              <Badge round variant="subtle">
                Archived
              </Badge>
            </Show>
          </div>
          <Show when={commandSummary()}>
            <Tooltip>
              <TooltipTrigger as="p" class="break-all font-mono text-xs text-muted-foreground">
                {commandSummary()}
              </TooltipTrigger>
              <TooltipContent class="max-w-md break-all font-mono">{commandSummary()}</TooltipContent>
            </Tooltip>
          </Show>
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
      </header>

      <div class="flex flex-col gap-2">
        <div
          role="toolbar"
          aria-label="Run actions"
          class="flex items-start justify-between gap-2 rounded-lg border border-toolbar-1-border bg-toolbar-1 p-2.5 shadow-tile"
        >
          <div class="flex min-w-0 flex-1 flex-wrap items-center gap-2">
            <Show
              when={!isRun(c())}
              fallback={
                <ActionButton
                  variant="outline"
                  class="gap-1.5"
                  reason={busyReason() || (isLive(c()) && "This run is still going")}
                  onClick={() => run("rerun", () => cardAction(c(), "rerun"))}
                >
                  <RerunIcon />
                  <span>Re-run</span>
                </ActionButton>
              }
            >
              <ActionButton
                variant="outline"
                class={startBtnCls()}
                reason={busyReason() || (running() && "Already started")}
                tip={running() ? "Process is currently running" : paused() ? "Resume the paused process tree" : "Start this card"}
                onClick={() => run("wake", () => cardAction(c(), "wake"))}
              >
                <PlayIcon />
                <span>{running() ? "Started" : paused() ? "Resume" : "Start"}</span>
              </ActionButton>
            </Show>
            <ActionButton
              variant="outline"
              class={stopBtnCls()}
              reason={busyReason() || (stoppedState() && "Already stopped")}
              tip={
                stoppedState()
                  ? "Process is stopped"
                  : retainStopped()
                    ? "End the process tree. The card, subscribers, and log stay."
                    : "End the process tree and clear this card from Rundock; log files stay on disk."
              }
              onClick={() => void handleStop()}
            >
              <StopIcon />
              <span>{stoppedState() ? "Stopped" : "Stop"}</span>
            </ActionButton>
            <Show when={!isRun(c())}>
              <ActionButton
                variant="outline"
                class={pauseBtnCls()}
                reason={busyReason() || (paused() ? "Already paused" : c().status !== "running" && "Only a running card can be paused")}
                tip={paused() ? "Process is paused" : "Pause the process tree in place and trim its memory; Resume picks up where it left off."}
                onClick={() => run("freeze", () => cardAction(c(), "freeze"))}
              >
                <PauseIcon />
                <span>{paused() ? "Paused" : "Pause"}</span>
              </ActionButton>
            </Show>
            <Show when={c().observed && c().cwd}>
              <ActionButton
                variant="outline"
                class={excludeBtnCls}
                reason={busyReason()}
                tip="Choose a folder prefix to ignore in future auto-detection"
                onClick={() => setExcludeOpen(true)}
              >
                <BanIcon />
                <span>Exclude…</span>
              </ActionButton>
            </Show>
            <ActionButton
              variant="outline"
              class={sendAgentBtnCls}
              reason={busyReason()}
              tip="Open options for sending a push or restart request to an agent chat"
              onClick={() => openSendToAgent("push")}
            >
              <SendIcon />
              <span>Send to Agent…</span>
            </ActionButton>
          </div>
          <div class="flex shrink-0 items-center gap-2">
            <Show when={retainArchived() || c().archived}>
              <ActionButton
                variant="outline"
                class="gap-1.5"
                reason={busyReason() || (!c().archived && isLive(c()) && "Stop the card before archiving")}
                tip={
                  c().archived
                    ? "Restore this card back to your main dock"
                    : "Move this finished card out of Active/Stopped into Archived; logs stay"
                }
                onClick={() => run(c().archived ? "unarchive" : "archive", () => cardAction(c(), c().archived ? "unarchive" : "archive"))}
              >
                <ArchiveIcon />
                <span>{c().archived ? "Unarchive" : "Archive"}</span>
              </ActionButton>
            </Show>
            <ActionButton
              variant="delete"
              class="gap-1.5"
              reason={busyReason()}
              tip="Stop the process if it is running and clear this card; logs and files stay"
              onClick={() => setConfirmDelete(true)}
            >
              <TrashIcon />
              <span>Delete</span>
            </ActionButton>
          </div>
        </div>

        <ContextToolbars card={c()} context={context()} loading={contextLoading()} onError={props.onError} />
      </div>

      <Show when={c().observed}>
        <div
          role="status"
          class="flex flex-col gap-3 rounded-lg border border-border-strong/50 bg-surface-2/60 px-4 py-3 text-sm text-muted-foreground sm:flex-row sm:items-center sm:justify-between"
        >
          <div class="min-w-0 flex-1 space-y-1.5">
            <div>
              <span class="text-foreground font-medium">Process was started </span>
              <Show when={c().initiator?.starterName}>
                <span class="inline-flex items-center gap-1.5 align-middle font-semibold text-foreground">
                  <span>by</span>
                  <Show when={starterIcon()}>
                    <img src={starterIcon()!} alt="" class="inline-block size-4 shrink-0 object-contain" />
                  </Show>
                  <span>{c().initiator.starterName}</span>
                </span>{" "}
              </Show>
              <span>
                outside of Rundock{c().pid ? ` (PID ${c().pid})` : ""}. To capture logs inside of Rundock, take ownership.
              </span>
              <Show when={!c().url && c().lastReason}>
                {" "}
                <span>{c().lastReason}</span>
              </Show>
            </div>
            <Show when={c().externalLogAttached || c().externalLogDetail}>
              <div class="flex flex-wrap items-center gap-2 text-xs text-muted-foreground">
                <Show when={c().externalLogAttached}>
                  <Badge round variant="running" class="shrink-0">
                    <span class="size-1.5 rounded-full bg-current" aria-hidden="true" />
                    {c().externalLogMode === "file" ? "Attached to log file" : "Attached to console"}
                  </Badge>
                </Show>
                <Show when={c().externalLogDetail}>
                  <span class="break-all">{c().externalLogDetail}</span>
                </Show>
              </div>
            </Show>
          </div>
          <div class="flex shrink-0 flex-col gap-2 sm:w-52">
            <Show when={c().externalLogAttached}>
              <ActionButton
                variant="outline"
                size="sm"
                class="w-full"
                reason={busyReason()}
                tip="Stop reading external stdout/log output for this card"
                onClick={() => run("detach-log", () => cardAction(c(), "detach-log"))}
              >
                Detach Log
              </ActionButton>
            </Show>
            <Show when={!c().externalLogAttached && c().externalLogMode === "file"}>
              <ActionButton
                variant="outline"
                size="sm"
                class="w-full"
                reason={busyReason()}
                tip="Tail the process's redirected log file live without restarting it"
                onClick={() => run("attach-log", () => cardAction(c(), "attach-log"))}
              >
                Attach Log File
              </ActionButton>
            </Show>
            <Show when={!c().externalLogAttached && c().externalLogMode === "console"}>
              <ActionButton
                variant="outline"
                size="sm"
                class="w-full"
                reason={busyReason()}
                tip="Stream the Windows console buffer live via AttachConsole without restarting or attaching a debugger"
                onClick={() => run("attach-log", () => cardAction(c(), "attach-log"))}
              >
                Attach Console Output
              </ActionButton>
            </Show>
            <ActionButton
              variant="outline"
              size="sm"
              class="w-full"
              reason={busyReason() || (!c().command?.length && "No command line was captured for this process")}
              tip="Stop the external process and relaunch it inside Rundock for live colorized logs"
              onClick={() => run("takeover", () => cardAction(c(), "takeover"))}
            >
              Take Ownership
            </ActionButton>
            <Button
              variant="quiet"
              size="sm"
              class="w-full"
              onClick={() => openSendToAgent("restart")}
            >
              Ask Agent to Restart…
            </Button>
          </div>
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
                  <span class="inline-flex items-center gap-2">
                    <span>{c().pid}</span>
                    <Show when={stopTriedPid() === c().pid && (isLive(c()) || paused())}>
                      <ActionButton
                        size="xs"
                        variant="delete"
                        class="h-5 px-2 text-[11px] font-sans"
                        reason={busyReason()}
                        tip="Force-terminate this PID immediately because Stop did not end it"
                        onClick={() =>
                          run("kill", async () => {
                            const updated = await cardAction(c(), "kill");
                            if (!retainStopped() && updated && (updated.status === "stopped" || updated.status === "exited")) {
                              props.onBack();
                            }
                          })
                        }
                      >
                        Kill
                      </ActionButton>
                    </Show>
                  </span>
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
                  <FolderLink path={c().cwd} onOpen={(p) => void openPath(p).catch((x) => props.onError(String(x)))} />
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
                    <FolderLink path={wt()!.path} onOpen={(p) => void openPath(p).catch((x) => props.onError(String(x)))} />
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
                    <TableHead class="text-right">Action</TableHead>
                  </TableRow>
                </TableHeader>
                <TableBody>
                  <For each={c().subscribers}>
                    {(s) => (
                      <TableRow>
                        <TableCell>{s.harness}</TableCell>
                        <TableCell class="font-mono text-xs">
                          <Tip text={s.purpose || undefined} class="inline-block">
                            {s.chatId}
                          </Tip>
                        </TableCell>
                        <TableCell>
                          <Badge round variant={s.status === "connected" ? "running" : "stopped"}>
                            <span class="size-1.5 rounded-full bg-current" aria-hidden="true" />
                            {s.status}
                          </Badge>
                        </TableCell>
                        <TableCell>
                          <Tip text={fmtTime(s.lastActiveAt)} class="inline-block">
                            {fmtAgo(s.lastActiveAt, now())}
                          </Tip>
                        </TableCell>
                        <TableCell class="text-right">
                          <Button
                            variant="outline"
                            size="xs"
                            disabled={!s.harness || !s.chatId}
                            onClick={() => void openHarnessChat(s.harness, s.chatId).catch((e) => props.onError(String(e)))}
                          >
                            Open Chat
                          </Button>
                        </TableCell>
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
            <Show when={lines().length} fallback={<span class="text-terminal-muted">{outErr() ?? notice() ?? "No output yet."}</span>}>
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
      <ExcludeDialog open={excludeOpen()} onOpenChange={setExcludeOpen} card={c()} onError={props.onError} />
      <SendToAgentModal open={agentOpen()} onOpenChange={setAgentOpen} card={c()} initialTab={agentTab()} onError={props.onError} />
    </section>
  );
}
