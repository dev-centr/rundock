import { createMemo } from "solid-js";
import { Checkbox } from "~/components/ui/checkbox";
import { Tooltip, TooltipContent, TooltipTrigger } from "~/components/ui/tooltip";
import { resolveListeningStatus } from "~/lib/listen-status";
import { cn } from "~/lib/utils";
import {
  conn,
  engine,
  glassStyle,
  lastError,
  listenBinaries,
  listenServers,
  setListenBinaries,
  setListenServers,
} from "../store";

/**
 * Centered floating mini-bar docked above the Active runs section.
 * Holds the Listening status button (moved off the top bar) and two
 * side-by-side checkboxes for choosing Servers and/or Binary runs.
 */
export default function ListenMiniBar(props: {
  scrolled: boolean;
  onOpenEngineStatus: () => void;
  onError: (m: string) => void;
}) {
  const status = createMemo(() => resolveListeningStatus(conn(), listenServers(), listenBinaries()));

  const dotClass = () => {
    switch (status().dotTone) {
      case "running":
        return "bg-status-running shadow-[0_0_0_3px_hsl(var(--status-running)/0.2)]";
      case "push":
        return "bg-status-push animate-pulse-dot";
      case "error":
        return "bg-status-error";
      case "stopped":
      default:
        return "bg-status-stopped";
    }
  };

  const titleText = () => {
    const base = status().tooltip;
    const err = lastError();
    if (conn() !== "connected" && err) return `${err} — click for engine details`;
    const p = engine()?.path;
    return p ? `${base} (${p})` : base;
  };

  const toggleServers = (checked: boolean) => {
    void setListenServers(checked).catch((e) => props.onError(String(e)));
  };

  const toggleBinaries = (checked: boolean) => {
    void setListenBinaries(checked).catch((e) => props.onError(String(e)));
  };

  return (
    <div
      data-testid="listen-mini-bar"
      data-glass-style={glassStyle()}
      data-scrolled={props.scrolled ? "true" : "false"}
      class={cn(
        "rundock-glass-bar pointer-events-auto inline-flex h-10 max-w-full flex-wrap items-center justify-center gap-3 rounded-full border px-2.5 transition-[box-shadow,border-color]",
        props.scrolled ? "border-border-strong/50 shadow-lift" : "shadow-tile",
      )}
      role="region"
      aria-label="Discovery listening controls"
    >
      <Tooltip placement="bottom">
        <TooltipTrigger
          as="button"
          type="button"
          data-testid="listening-status-button"
          class={cn(
            "inline-flex h-7 shrink-0 items-center gap-2 rounded-full border px-2.5 text-xs font-medium transition-colors focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring focus-visible:ring-offset-2 focus-visible:ring-offset-background",
            "border-border-subtle bg-surface-0/75 text-muted-foreground hover:border-border-strong/70 hover:bg-surface-2/85 hover:text-foreground dark:bg-surface-1/75",
          )}
          onClick={props.onOpenEngineStatus}
        >
          <span class={cn("size-2 rounded-full", dotClass())} aria-hidden="true" />
          {status().label}
        </TooltipTrigger>
        <TooltipContent>{titleText()}</TooltipContent>
      </Tooltip>

      <span class="h-4 w-px shrink-0 bg-border-subtle/80" aria-hidden="true" />

      <div class="flex items-center gap-3.5 pr-1">
        <Checkbox
          data-testid="listen-servers-checkbox"
          checked={listenServers()}
          disabled={conn() !== "connected"}
          onChange={toggleServers}
          label="Servers"
          class="whitespace-nowrap"
        />
        <Checkbox
          data-testid="listen-binaries-checkbox"
          checked={listenBinaries()}
          disabled={conn() !== "connected"}
          onChange={toggleBinaries}
          label="Binary runs"
          class="whitespace-nowrap"
        />
      </div>
    </div>
  );
}
