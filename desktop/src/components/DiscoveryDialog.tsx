import { For, Show, createEffect, createMemo, createSignal, on } from "solid-js";
import { Badge } from "~/components/ui/badge";
import { Button } from "~/components/ui/button";
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle } from "~/components/ui/dialog";
import { PendingDiscovery, decideDiscovery } from "../api";
import { verdictForPrefix, type PrefixVerdict } from "~/lib/discovery-prefix";
import { discovery, pendingDiscoveries, refresh } from "../store";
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
 * - Clicking segment `i` marks segments `0..i` with an underline. Each segment keeps its own color.
 * - White: no rule covers that prefix. Faded green: included. Faded red: excluded.
 *   An inner include can sit inside an outer exclude (longest prefix wins).
 * - Displays the constructed path string clearly above the queue.
 * - Include and Exclude enable only for a white (unaccounted) prefix. A prefix that
 *   already has a rule can still be selected; the dialog says so and the buttons stay off.
 * - Preserves the user's selected folder segment across background discovery/state polls;
 *   only resets when the displayed runtime actually disappears or changes to a different process.
 */
export default function DiscoveryDialog(props: { onError: (m: string) => void }) {
  const [pinnedId, setPinnedId] = createSignal<string | null>(null);
  const [selectedIdx, setSelectedIdx] = createSignal<number | null>(null);
  const [busy, setBusy] = createSignal(false);

  // Pin to the currently displayed pending process so background polls and queue
  // additions never jump or reset the dialog while that runtime is still present.
  const current = createMemo<PendingDiscovery | null>(() => {
    const list = pendingDiscoveries();
    if (!list.length) return null;
    const pinned = pinnedId();
    if (pinned) {
      const match = list.find((p) => p.id === pinned);
      if (match) return match;
    }
    return list[0];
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
  // green when an ancestor is excluded, and a folder with no covering rule stays white.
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
    <Dialog open={activeId().length > 0} onOpenChange={(open) => { if (!open) void decide("dismiss"); }}>
      <DialogContent class="max-w-2xl">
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
                    class="inline-flex max-w-full flex-wrap items-stretch overflow-hidden rounded border border-border-strong bg-surface-0"
                  >
                    <For each={pathSegments()}>
                      {(seg, i) => {
                        const verdict = () => segmentVerdicts()[i()] ?? { action: null, rulePath: "" };
                        const inSelection = () => selectedIdx() !== null && i() <= selectedIdx()!;
                        const tone = () => {
                          const action = verdict().action;
                          if (action === "include") {
                            return cn(
                              "bg-status-running/20 text-status-running hover:bg-status-running/30",
                              inSelection() && "font-semibold shadow-[inset_0_-2px_0_0_hsl(var(--status-running))]",
                            );
                          }
                          if (action === "exclude") {
                            return cn(
                              "bg-status-error/20 text-status-error hover:bg-status-error/30",
                              inSelection() && "font-semibold shadow-[inset_0_-2px_0_0_hsl(var(--status-error))]",
                            );
                          }
                          return cn(
                            "bg-white text-neutral-950 hover:bg-neutral-100",
                            inSelection() && "font-semibold shadow-[inset_0_-2px_0_0_#171717]",
                          );
                        };
                        const status = () =>
                          verdict().action === "exclude"
                            ? `Excluded by ${verdict().rulePath}`
                            : verdict().action === "include"
                              ? `Included by ${verdict().rulePath}`
                              : "Unaccounted";
                        return (
                          <button
                            type="button"
                            aria-pressed={inSelection()}
                            title={status()}
                            class={cn(
                              "m-0 rounded-none border-0 px-3 py-2 font-mono text-xs leading-none transition-colors focus-visible:z-10 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-inset focus-visible:ring-ring",
                              i() > 0 && "border-l border-border-strong",
                              tone(),
                            )}
                            onClick={() => setSelectedIdx(i())}
                          >
                            {seg}
                          </button>
                        );
                      }}
                    </For>
                  </div>
                </div>
                <div class="flex flex-wrap items-center gap-x-4 gap-y-1 text-[11px] text-muted-foreground">
                  <span class="inline-flex items-center gap-1.5">
                    <span class="inline-block h-2.5 w-2.5 rounded-sm border border-neutral-400 bg-white" />
                    Unaccounted
                  </span>
                  <span class="inline-flex items-center gap-1.5">
                    <span class="inline-block h-2.5 w-2.5 rounded-sm bg-status-running/40" />
                    Included
                  </span>
                  <span class="inline-flex items-center gap-1.5">
                    <span class="inline-block h-2.5 w-2.5 rounded-sm bg-status-error/40" />
                    Excluded
                  </span>
                </div>
              </div>

              <DialogFooter class="mt-2 flex-wrap items-center justify-between gap-2 sm:justify-between">
                <Button variant="quiet" size="sm" disabled={busy()} onClick={() => void decide("dismiss")}>
                  Ignore once
                </Button>
                <div class="flex items-center gap-2">
                  <button
                    type="button"
                    disabled={!canDecide()}
                    title={
                      selectedIdx() === null
                        ? "Select a folder segment above first"
                        : selectedVerdict()?.action
                          ? `Already ${selectedVerdict()!.action}d by ${selectedVerdict()!.rulePath}`
                          : `Auto-detect services under ${selectedPath()}`
                    }
                    class={cn(
                      "inline-flex h-9 items-center justify-center rounded-md border px-4 text-sm font-medium transition-colors focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring focus-visible:ring-offset-2 focus-visible:ring-offset-background",
                      canDecide()
                        ? "border-emerald-700/40 bg-emerald-600 text-white hover:bg-emerald-700"
                        : "cursor-not-allowed border-emerald-600/25 bg-emerald-600/15 text-emerald-700/60 dark:text-emerald-300/50",
                    )}
                    onClick={() => void decide("include")}
                  >
                    Include
                  </button>
                  <button
                    type="button"
                    disabled={!canDecide()}
                    title={
                      selectedIdx() === null
                        ? "Select a folder segment above first"
                        : selectedVerdict()?.action
                          ? `Already ${selectedVerdict()!.action}d by ${selectedVerdict()!.rulePath}`
                          : `Never auto-detect services under ${selectedPath()}`
                    }
                    class={cn(
                      "inline-flex h-9 items-center justify-center rounded-md border px-4 text-sm font-medium transition-colors focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring focus-visible:ring-offset-2 focus-visible:ring-offset-background",
                      canDecide()
                        ? "border-red-700/40 bg-red-600 text-white hover:bg-red-700"
                        : "cursor-not-allowed border-red-600/25 bg-red-600/15 text-red-700/60 dark:text-red-300/50",
                    )}
                    onClick={() => void decide("exclude")}
                  >
                    Exclude
                  </button>
                </div>
              </DialogFooter>
            </>
          )}
        </Show>
      </DialogContent>
    </Dialog>
  );
}
