import { For, Show, createEffect, createMemo, createSignal } from "solid-js";
import { Button } from "~/components/ui/button";
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle } from "~/components/ui/dialog";
import { Tooltip, TooltipContent, TooltipTrigger } from "~/components/ui/tooltip";
import { Card, decideDiscovery } from "../api";
import { verdictForPrefix, type PrefixVerdict } from "~/lib/discovery-prefix";
import { discovery, refresh } from "../store";
import { cn } from "~/lib/utils";

function splitSegments(rawPath: string): string[] {
  const segs: string[] = [];
  let p = (rawPath || "").trim().replace(/\\/g, "/");
  if (!p) return segs;
  if (p.startsWith("/")) {
    segs.push("/");
    p = p.slice(1);
  }
  for (const part of p.split("/")) {
    if (part.length) segs.push(part);
  }
  return segs;
}

function buildPrefixPath(segments: string[], upToIndex: number, originalPath: string): string {
  const slice = segments.slice(0, upToIndex + 1);
  if (!slice.length) return "";
  const isWin = originalPath.includes("\\") || (slice[0].length === 2 && slice[0][1] === ":");
  if (slice[0] === "/") {
    return slice.length === 1 ? "/" : "/" + slice.slice(1).join("/");
  }
  const sep = isWin ? "\\" : "/";
  const joined = slice.join(sep);
  if (isWin && slice.length === 1 && slice[0].endsWith(":")) {
    return `${slice[0]}\\`;
  }
  return joined;
}

/**
 * Interactive folder-prefix exclusion dialog launched from Details `Exclude…`.
 * Reuses the flat 2D conjoined folder-segment selector from DiscoveryDialog.
 */
export default function ExcludeDialog(props: {
  open: boolean;
  onOpenChange: (open: boolean) => void;
  card: Card;
  onExcluded?: () => void;
  onError: (m: string) => void;
}) {
  const basisPath = createMemo(() => props.card.cwd || props.card.worktree?.path || props.card.exePath || "");
  const pathSegments = createMemo(() => splitSegments(basisPath()));
  const [selectedIdx, setSelectedIdx] = createSignal<number | null>(null);
  const [busy, setBusy] = createSignal(false);

  createEffect(() => {
    if (props.open) {
      const len = pathSegments().length;
      setSelectedIdx(len > 0 ? len - 1 : null);
    }
  });

  const selectedPath = createMemo(() => {
    const idx = selectedIdx();
    if (idx === null) return "";
    return buildPrefixPath(pathSegments(), idx, basisPath());
  });

  const segmentVerdicts = createMemo<PrefixVerdict[]>(() => {
    const segs = pathSegments();
    const rules = discovery()?.rules ?? [];
    const basis = basisPath();
    return segs.map((_, i) => verdictForPrefix(buildPrefixPath(segs, i, basis), rules));
  });

  const selectedVerdict = createMemo<PrefixVerdict | null>(() => {
    const idx = selectedIdx();
    if (idx === null) return null;
    return segmentVerdicts()[idx] ?? { action: null, rulePath: "" };
  });

  const canExclude = createMemo(() => selectedIdx() !== null && !busy() && selectedVerdict()?.action !== "exclude");

  const confirmExclude = async () => {
    const prefix = selectedPath();
    if (!prefix) return;
    setBusy(true);
    try {
      await decideDiscovery("", "exclude", prefix);
      await refresh();
      props.onOpenChange(false);
      props.onExcluded?.();
    } catch (e) {
      props.onError(String(e));
    } finally {
      setBusy(false);
    }
  };

  return (
    <Dialog open={props.open} onOpenChange={props.onOpenChange}>
      <DialogContent class="max-w-2xl">
        <DialogHeader>
          <DialogTitle class="font-display">Exclude folder from auto-detection</DialogTitle>
          <DialogDescription>
            Choose how broad the exclusion rule should be. Rundock will ignore future listening processes under the selected folder prefix.
          </DialogDescription>
        </DialogHeader>

        <div class="flex flex-col gap-3">
          <div class="flex flex-col gap-1.5">
            <div class="flex items-center justify-between gap-2 text-xs">
              <span class="font-medium text-muted-foreground" role="status">
                {selectedIdx() === null
                  ? "Select a folder segment below"
                  : selectedVerdict()?.action === "exclude"
                    ? `Already excluded by ${selectedVerdict()!.rulePath}`
                    : selectedVerdict()?.action === "include"
                      ? `Overrides include rule ${selectedVerdict()!.rulePath} (longest prefix wins)`
                      : "Everything inside this folder will be ignored by discovery"}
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

          <div class="overflow-x-auto pb-1">
            <div role="group" aria-label="Exclude folder path segments" class="inline-flex max-w-full flex-wrap items-stretch">
              <For each={pathSegments()}>
                {(seg, i) => {
                  const verdict = () => segmentVerdicts()[i()] ?? { action: null, rulePath: "" };
                  const inSelection = () => selectedIdx() !== null && i() <= selectedIdx()!;
                  const tone = () => {
                    const action = verdict().action;
                    if (action === "include") return "border-status-running text-status-running";
                    if (action === "exclude") return "border-status-error text-status-error";
                    return "border-border-strong text-foreground";
                  };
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
                      <TooltipContent>
                        {verdict().action === "exclude"
                          ? `Already excluded by ${verdict().rulePath}`
                          : verdict().action === "include"
                            ? `Included by ${verdict().rulePath}`
                            : "No rule"}
                      </TooltipContent>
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

        <DialogFooter class="mt-2">
          <Button variant="outline" disabled={busy()} onClick={() => props.onOpenChange(false)}>
            Cancel
          </Button>
          <Button variant="delete-confirm" disabled={!canExclude()} onClick={() => void confirmExclude()}>
            {busy() ? "Excluding…" : "Exclude prefix"}
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}
