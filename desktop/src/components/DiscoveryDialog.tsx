import { For, Show, createEffect, createMemo, createSignal, on, onCleanup } from "solid-js";
import { Badge } from "~/components/ui/badge";
import { Button } from "~/components/ui/button";
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle } from "~/components/ui/dialog";
import { Tip, Tooltip, TooltipContent, TooltipTrigger } from "~/components/ui/tooltip";
import { PendingDiscovery, decideDiscovery } from "../api";
import { verdictForPrefix, type PrefixVerdict } from "~/lib/discovery-prefix";
import { discovery, pendingDiscoveries, refresh, refreshDiscovery } from "../store";
import { cn } from "~/lib/utils";

function buildPrefixPath(segments: string[], upToIndex: number, originalPath: string): string {
  const slice = segments.slice(0, upToIndex + 1);
  if (!slice.length) return "";
  const isWin = originalPath.includes("\\") || (slice[0].length === 2 && slice[0][1] === ":");
  if (slice[0] === "/") {
    return slice.length === 1 ? "/" : "/" + slice.slice(1).join("/");
  }
  const sep = isWin ? "\\" : "/";
  const joined = slice.join(sep);
  // Keep drive root as Z:\ instead of bare Z:
  if (isWin && slice.length === 1 && slice[0].endsWith(":")) {
    return `${slice[0]}\\`;
  }
  return joined;
}

/**
 * Folder-Prefix Disambiguation Dialog for newly detected local services outside
 * known include/exclude profiles.
 *
 * UX contract:
 * - Flat 2D conjoined rectangular horizontal queue of folder path segments (no 3D, no gaps).
 * - None highlighted by default so accidental confirmation cannot happen.
 * - Clicking segment `i` marks segments `0..i` in bold with a subtle surface fill.
 * - A folder with no rule keeps the normal border and text. Included and excluded
 *   folders change only the border and the text (verdigris / brick), in both light and dark.
 *   An inner include can sit inside an outer exclude (longest prefix wins).
 * - Displays the constructed path string clearly above the queue.
 * - Include and Exclude enable only for an unaccounted prefix. A prefix that
 *   already has a rule can still be selected; the dialog says so and the buttons stay off.
 * - Preserves the user's selected folder segment across background discovery/state polls;
 *   only resets when the displayed runtime actually disappears or changes to a different process.
 * - When that process is no longer listening, the dialog closes. Closing for that
 *   reason is not Ignore once, so a later start of the same program can ask again.
 */
export default function DiscoveryDialog(props: { onError: (m: string) => void }) {
  const [pinnedId, setPinnedId] = createSignal<string | null>(null);
  const [selectedIdx, setSelectedIdx] = createSignal<number | null>(null);
  const [busy, setBusy] = createSignal(false);

  // Pin to the currently displayed pending process so background polls and queue
  // additions never jump or reset the dialog while that runtime is still present.
  // Once the pin is gone from the queue, do not fall through to another process
  // inside this dialog — that one has disappeared and the dialog closes.
  const current = createMemo<PendingDiscovery | null>(() => {
    const list = pendingDiscoveries();
    const pinned = pinnedId();
    if (pinned) return list.find((p) => p.id === pinned) ?? null;
    return list[0] ?? null;
  });

  // Equality-checked primitive id: only notifies when the displayed runtime actually
  // disappears or advances to a different process — never on object-identity poll refreshes.
  const activeId = createMemo(() => current()?.id ?? "");

  createEffect(
    on(activeId, (id, prevId) => {
      setPinnedId(id || null);
      if (id !== prevId) {
        setSelectedIdx(null);
      }
    }),
  );

  // The engine drops a pending prompt on its next poll after the process exits.
  // Pull that update while the dialog is open so a missed event still closes it.
  createEffect(() => {
    if (!activeId()) return;
    const timer = window.setInterval(() => {
      void refreshDiscovery();
    }, 1000);
    onCleanup(() => window.clearInterval(timer));
  });

  // Value-compared segments so segment buttons never remount on background polls.
  const pathSegments = createMemo<string[]>(
    () => current()?.pathSegments ?? [],
    [],
    {
      equals: (a, b) => a.length === b.length && a.every((v, idx) => v === b[idx]),
    },
  );

  const queueCount = createMemo(() => pendingDiscoveries().length);
  const activePosition = createMemo(() => {
    const id = activeId();
    if (!id) return 1;
    const idx = pendingDiscoveries().findIndex((p) => p.id === id);
    return idx >= 0 ? idx + 1 : 1;
  });

  const selectedPath = createMemo(() => {
    const item = current();
    const idx = selectedIdx();
    if (!item || idx === null) return "";
    return buildPrefixPath(pathSegments(), idx, item.cwd || item.exePath);
  });

  // Working directory is only a parent of the program (often `C:\`). The
  // engine then sends the program directory's segments so the drive root is
  // not the only prefix that can be saved.
  const programDeeper = createMemo(() => {
    const item = current();
    const segs = pathSegments();
    if (!item || segs.length < 2) return false;
    const cwdSegs = item.cwd.split(/[\\/]/).filter((s) => s.length > 0);
    return segs.length > cwdSegs.length;
  });

  const programFolder = createMemo(() => {
    const item = current();
    const segs = pathSegments();
    if (!item || !segs.length) return "";
    return buildPrefixPath(segs, segs.length - 1, item.cwd || item.exePath);
  });

  // One verdict per segment. Longest prefix wins, so a deeper include stays
  // included when an ancestor is excluded. A folder with no covering rule keeps
  // the normal border and text.
  const segmentVerdicts = createMemo<PrefixVerdict[]>(() => {
    const item = current();
    const segs = pathSegments();
    const rules = discovery()?.rules ?? [];
    if (!item) return [];
    const basis = item.cwd || item.exePath;
    return segs.map((_, i) => verdictForPrefix(buildPrefixPath(segs, i, basis), rules));
  });

  const selectedVerdict = createMemo<PrefixVerdict | null>(() => {
    const idx = selectedIdx();
    if (idx === null) return null;
    return segmentVerdicts()[idx] ?? { action: null, rulePath: "" };
  });

  const canDecide = createMemo(() => selectedIdx() !== null && !busy() && selectedVerdict()?.action == null);

  const decide = async (action: "include" | "exclude" | "dismiss") => {
    const item = current();
    if (!item) return;
    if (action !== "dismiss" && (!selectedPath() || selectedVerdict()?.action)) return;
    setBusy(true);
    try {
      await decideDiscovery(item.id, action, action === "dismiss" ? "" : selectedPath());
      setSelectedIdx(null);
      setPinnedId(null);
      await refresh();
    } catch (e) {
      props.onError(String(e));
    } finally {
      setBusy(false);
    }
  };

  return (
    <Show when={activeId().length > 0}>
    <Dialog
      open
      onOpenChange={(next) => {
        if (next) return;
        // X, Escape, and the overlay record Ignore once. A process that already
        // left the queue just closes — the pin is gone, so this is not a decision.
        const id = pinnedId();
        if (!id || !pendingDiscoveries().some((p) => p.id === id)) return;
        void decide("dismiss");
      }}
    >
      <DialogContent class="max-w-2xl" onOpenAutoFocus={(e) => e.preventDefault()}>
        <Show when={current()}>
          {(item) => (
            <>
              <DialogHeader>
                <div class="flex flex-wrap items-center gap-2">
                  <DialogTitle class="font-display">Local service detected</DialogTitle>
                  <Badge round variant="outline" class="font-mono">
                    {item().exeName}
                  </Badge>
                  <Badge round variant="running" class="font-mono">
                    :{item().port}
                  </Badge>
                  <Badge round variant="subtle" class="font-mono">
                    PID {item().pid}
                  </Badge>
                  <Show when={queueCount() > 1}>
                    <Badge round variant="subtle">
                      {activePosition()} of {queueCount()}
                    </Badge>
                  </Show>
                </div>
                <DialogDescription>
                  {programDeeper()
                    ? "Rundock found a listening service whose working folder is only a parent of the program. The buttons follow the program's folder, so you can include or ignore that tree without covering the whole drive."
                    : "Rundock found a listening service in an unrecognized folder. Pick the folder depth below to remember whether Rundock should auto-detect services here or ignore this path."}
                </DialogDescription>
              </DialogHeader>

              <div class="flex flex-col gap-3">
                <div class="rounded-md border border-border-subtle bg-surface-2/60 px-3 py-2 text-xs">
                  <div class="flex flex-wrap items-baseline gap-x-2 gap-y-0.5">
                    <span class="font-medium text-muted-foreground">Command</span>
                    <code class="min-w-0 flex-1 break-all font-mono text-foreground">
                      {item().commandLine || item().command.join(" ") || item().exePath}
                    </code>
                  </div>
                  <div class="mt-1 flex flex-wrap items-baseline gap-x-2 gap-y-0.5">
                    <span class="font-medium text-muted-foreground">Working folder</span>
                    <code class="min-w-0 flex-1 break-all font-mono text-muted-foreground">{item().cwd}</code>
                  </div>
                  <Show when={programDeeper()}>
                    <div class="mt-1 flex flex-wrap items-baseline gap-x-2 gap-y-0.5">
                      <span class="font-medium text-muted-foreground">Program folder</span>
                      <code class="min-w-0 flex-1 break-all font-mono text-foreground">{programFolder()}</code>
                    </div>
                  </Show>
                </div>

                {/* Constructed prefix readout right above the flat segment queue */}
                <div class="flex flex-col gap-1.5">
                  <div class="flex items-center justify-between gap-2 text-xs">
                    <span class="font-medium text-muted-foreground" role="status">
                      {selectedIdx() === null
                        ? "Select a folder segment to define the rule prefix"
                        : selectedVerdict()?.action === "exclude"
                          ? `Already excluded by ${selectedVerdict()!.rulePath}. Pick an unaccounted folder to add a rule.`
                          : selectedVerdict()?.action === "include"
                            ? `Already included by ${selectedVerdict()!.rulePath}. Pick an unaccounted folder to add a rule.`
                            : "Rule applies to this folder and everything inside it"}
                    </span>
                    <Show when={selectedIdx() !== null}>
                      <button
                        type="button"
                        class="text-xs text-muted-foreground underline-offset-2 hover:text-foreground hover:underline"
                        onClick={() => setSelectedIdx(null)}
                      >
                        Clear selection
                      </button>
                    </Show>
                  </div>

                  <div
                    class={cn(
                      "min-h-[34px] rounded border px-3 py-1.5 font-mono text-xs transition-colors",
                      selectedPath()
                        ? "border-border-strong bg-surface-0 text-foreground"
                        : "border-dashed border-border-subtle bg-surface-1/60 text-muted-foreground",
                    )}
                    aria-live="polite"
                  >
                    {selectedPath() || "No folder prefix selected yet"}
                  </div>
                </div>

                {/* Flat 2D conjoined rectangular horizontal queue of folder path segments */}
                <div class="overflow-x-auto pb-1">
                  <div
                    role="group"
                    aria-label="Folder path segments"
                    class="inline-flex max-w-full flex-wrap items-stretch"
                  >
                    <For each={pathSegments()}>
                      {(seg, i) => {
                        const verdict = () => segmentVerdicts()[i()] ?? { action: null, rulePath: "" };
                        const inSelection = () => selectedIdx() !== null && i() <= selectedIdx()!;
                        const tone = () => {
                          const action = verdict().action;
                          // Status tokens switch with the theme: dark verdigris/brick in light,
                          // light verdigris/brick in dark. Fill stays the normal surface.
                          if (action === "include") return "border-status-running text-status-running";
                          if (action === "exclude") return "border-status-error text-status-error";
                          return "border-border-strong text-foreground";
                        };
                        const status = () =>
                          verdict().action === "exclude"
                            ? `Excluded by ${verdict().rulePath}`
                            : verdict().action === "include"
                              ? `Included by ${verdict().rulePath}`
                              : "Unaccounted";
                        return (
                          <Tooltip>
                            <TooltipTrigger
                              as="button"
                              type="button"
                              aria-pressed={inSelection()}
                              class={cn(
                                "m-0 rounded-none border px-3 py-2 font-mono text-xs leading-none transition-colors hover:bg-surface-2 focus-visible:z-10 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-inset focus-visible:ring-ring",
                                i() > 0 && "-ml-px",
                                inSelection() ? "z-10 bg-surface-2 font-bold" : "bg-surface-0 font-normal",
                                tone(),
                              )}
                              onClick={() => setSelectedIdx(i())}
                            >
                              {seg}
                            </TooltipTrigger>
                            <TooltipContent>{status()}</TooltipContent>
                          </Tooltip>
                        );
                      }}
                    </For>
                  </div>
                </div>
                <div class="flex flex-wrap items-center gap-x-4 gap-y-1 text-[11px]">
                  <span class="inline-flex items-center gap-1.5 text-foreground">
                    <span class="inline-block h-2.5 w-2.5 rounded-sm border border-border-strong bg-surface-0" />
                    Unaccounted
                  </span>
                  <span class="inline-flex items-center gap-1.5 text-status-running">
                    <span class="inline-block h-2.5 w-2.5 rounded-sm border border-status-running bg-surface-0" />
                    Included
                  </span>
                  <span class="inline-flex items-center gap-1.5 text-status-error">
                    <span class="inline-block h-2.5 w-2.5 rounded-sm border border-status-error bg-surface-0" />
                    Excluded
                  </span>
                </div>
              </div>

              <DialogFooter class="mt-2 flex-wrap items-center justify-between gap-2 sm:justify-between">
                <Button variant="quiet" size="sm" disabled={busy()} onClick={() => void decide("dismiss")}>
                  Ignore once
                </Button>
                <div class="flex items-center gap-2">
                  <Tip
                    text={
                      selectedIdx() === null
                        ? "Select a folder segment above first"
                        : selectedVerdict()?.action
                          ? `Already ${selectedVerdict()!.action}d by ${selectedVerdict()!.rulePath}`
                          : `Auto-detect services under ${selectedPath()}`
                    }
                    class={cn("inline-flex", !canDecide() && "cursor-not-allowed")}
                  >
                    <button
                      type="button"
                      disabled={!canDecide()}
                      class={cn(
                        "inline-flex h-9 items-center justify-center rounded-md border px-4 text-sm font-medium transition-colors focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring focus-visible:ring-offset-2 focus-visible:ring-offset-background",
                        canDecide()
                          ? "border-emerald-700/40 bg-emerald-600 text-white hover:bg-emerald-700"
                          : "pointer-events-none border-emerald-600/25 bg-emerald-600/15 text-emerald-700/60 dark:text-emerald-300/50",
                      )}
                      onClick={() => void decide("include")}
                    >
                      Include
                    </button>
                  </Tip>
                  <Tip
                    text={
                      selectedIdx() === null
                        ? "Select a folder segment above first"
                        : selectedVerdict()?.action
                          ? `Already ${selectedVerdict()!.action}d by ${selectedVerdict()!.rulePath}`
                          : `Never auto-detect services under ${selectedPath()}`
                    }
                    class={cn("inline-flex", !canDecide() && "cursor-not-allowed")}
                  >
                    <button
                      type="button"
                      disabled={!canDecide()}
                      class={cn(
                        "inline-flex h-9 items-center justify-center rounded-md border px-4 text-sm font-medium transition-colors focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring focus-visible:ring-offset-2 focus-visible:ring-offset-background",
                        canDecide()
                          ? "border-red-700/40 bg-red-600 text-white hover:bg-red-700"
                          : "pointer-events-none border-red-600/25 bg-red-600/15 text-red-700/60 dark:text-red-300/50",
                      )}
                      onClick={() => void decide("exclude")}
                    >
                      Exclude
                    </button>
                  </Tip>
                </div>
              </DialogFooter>
            </>
          )}
        </Show>
      </DialogContent>
    </Dialog>
    </Show>
  );
}
