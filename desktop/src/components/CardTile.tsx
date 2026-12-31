import { For, Show, createEffect, createSignal, onCleanup } from "solid-js";
import { Portal } from "solid-js/web";
import { Card as CardBox } from "~/components/ui/card";
import { Badge } from "~/components/ui/badge";
import { Tooltip, TooltipContent, TooltipTrigger } from "~/components/ui/tooltip";
import { Card, cardAction, fmtDuration, isBattery, isLive, isRun, openPath, openUrl } from "../api";
import { acknowledgeCardGlow, cardGlowState, liveElapsed, queueRefresh, retainArchived } from "../store";
import { cn } from "~/lib/utils";
import ActionButton from "./ActionButton";
import { CardIcon } from "./Icons";
import { StatusBadge, SubsBadge } from "./Badges";

function FolderGlyph() {
  return (
    <svg viewBox="0 0 24 24" class="size-3.5 shrink-0" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
      <path d="M4 20h16a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.93a2 2 0 0 1-1.66-.9l-.82-1.2A2 2 0 0 0 7.93 3H4a2 2 0 0 0-2 2v13c0 1.1.9 2 2 2Z" />
    </svg>
  );
}

function GlobeGlyph() {
  return (
    <svg viewBox="0 0 24 24" class="size-3.5 shrink-0" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
      <circle cx="12" cy="12" r="10" />
      <path d="M2 12h20" />
      <path d="M12 2a15.3 15.3 0 0 1 4 10 15.3 15.3 0 0 1-4 10 15.3 15.3 0 0 1-4-10 15.3 15.3 0 0 1 4-10Z" />
    </svg>
  );
}

function PlayGlyph() {
  return (
    <svg viewBox="0 0 24 24" class="size-3.5 shrink-0" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
      <polygon points="6 3 20 12 6 21 6 3" />
    </svg>
  );
}

function RerunGlyph() {
  return (
    <svg viewBox="0 0 24 24" class="size-3.5 shrink-0" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
      <path d="M3 12a9 9 0 1 0 3-6.7L3 8" />
      <path d="M3 3v5h5" />
    </svg>
  );
}

/** A home-grid card. Vertically centered tight stack with a reserved Detected slot so rows align cleanly. */
export default function CardTile(props: {
  card: Card;
  onSelect: (c: Card) => void;
  onRequestDelete?: (c: Card) => void;
  onError: (m: string) => void;
  selectionMode?: boolean;
  selected?: boolean;
  onToggleSelect?: (c: Card) => void;
}) {
  const c = () => props.card;
  const [menuPos, setMenuPos] = createSignal<{ x: number; y: number } | null>(null);
  let menuEl: HTMLDivElement | undefined;

  const act = async (fn: () => Promise<unknown>) => {
    try {
      await fn();
    } catch (err) {
      props.onError(String(err));
    } finally {
      queueRefresh(30);
    }
  };

  createEffect(() => {
    if (!menuPos()) return;
    const close = () => setMenuPos(null);
    const onPointerDown = (e: PointerEvent) => {
      if (menuEl && e.target instanceof Node && menuEl.contains(e.target)) return;
      close();
    };
    const onKey = (e: KeyboardEvent) => {
      if (e.key === "Escape") {
        e.stopPropagation();
        close();
      }
    };
    window.addEventListener("pointerdown", onPointerDown, true);
    window.addEventListener("scroll", close, true);
    window.addEventListener("resize", close);
    window.addEventListener("keydown", onKey, true);
    onCleanup(() => {
      window.removeEventListener("pointerdown", onPointerDown, true);
      window.removeEventListener("scroll", close, true);
      window.removeEventListener("resize", close);
      window.removeEventListener("keydown", onKey, true);
    });
  });

  const muted = () => !!c().archived;
  const selecting = () => !!props.selectionMode;
  const selected = () => !!props.selected;
  const activate = () => {
    acknowledgeCardGlow(c().key);
    if (selecting()) props.onToggleSelect?.(c());
    else props.onSelect(c());
  };
  const folderPath = () => c().cwd || c().worktree?.path || "";
  const worktreeLine = () => {
    const wt = c().worktree?.label || c().worktree?.branch || "";
    if (wt) return `Worktree: ${wt}`;
    const name = c().name?.trim();
    if (name && name !== c().project && name !== "main") return name;
    return "";
  };
  const openReason = () => {
    if (c().url) return "";
    const reason = c().lastReason || "";
    if (reason.includes("not a web page")) return "This command is an HTTP server, but the port did not return a web page.";
    return reason || "This card has no URL";
  };
  const elapsedLabel = () => {
    const sec = liveElapsed(c());
    if (!c().startedAt && sec <= 0 && !isLive(c()) && c().status !== "frozen") return "—";
    return fmtDuration(sec);
  };
  const battery = () => isBattery(c());
  const glow = () => cardGlowState(c().key);
  const paused = () => c().status === "frozen";

  const stepColor = (status: string) => {
    switch (status) {
      case "succeeded":
        return "bg-status-running";
      case "running":
        return "bg-status-push animate-pulse-dot";
      case "failed":
        return "bg-status-error";
      case "stopped":
        return "bg-status-paused";
      default:
        return "bg-border-subtle";
    }
  };

  const openContextMenu = (e: MouseEvent) => {
    e.preventDefault();
    e.stopPropagation();
    if (selecting()) return;
    const menuW = 200;
    const menuH = 260;
    const x = Math.max(8, Math.min(e.clientX, window.innerWidth - menuW - 8));
    const y = Math.max(8, Math.min(e.clientY, window.innerHeight - menuH - 8));
    setMenuPos({ x, y });
  };

  const menuItemClass =
    "flex w-full items-center gap-2 rounded-sm px-2.5 py-1.5 text-left text-xs font-medium text-foreground transition-colors hover:bg-surface-2 focus-visible:outline-none focus-visible:ring-1 focus-visible:ring-ring disabled:pointer-events-none disabled:opacity-45";

  return (
    <>
      <CardBox
        data-card-key={c().key}
        class={cn(
          "group relative flex min-h-[228px] cursor-pointer flex-col items-center gap-2 overflow-hidden p-5 pb-3.5 text-center outline-none transition-[border-color,box-shadow,transform] hover:-translate-y-px hover:border-border-strong/60 hover:shadow-lift focus-visible:ring-2 focus-visible:ring-ring focus-visible:ring-offset-2 focus-visible:ring-offset-background",
          muted() && "border-dashed bg-surface-1/70",
          glow() === "active" && "card-notice-glow",
          glow() === "fading" && "card-notice-glow-fading",
          selecting() && selected() && "border-primary bg-primary/8 ring-2 ring-primary/50",
        )}
        tabindex="0"
        role="button"
        aria-pressed={selecting() ? selected() : undefined}
        aria-label={selecting() ? `${c().project} ${c().name}: ${selected() ? "deselect" : "select"}` : `${c().project} ${c().name}: open details`}
        onMouseEnter={() => {
          if (typeof document !== "undefined" && document.hasFocus()) {
            acknowledgeCardGlow(c().key);
          }
        }}
        onClick={() => activate()}
        onContextMenu={openContextMenu}
        onKeyDown={(e: KeyboardEvent) => {
          if ((e.key === "Enter" || e.key === " ") && e.target === e.currentTarget) {
            e.preventDefault();
            activate();
          }
        }}
      >
        <Show when={selecting()}>
          <span
            class={cn(
              "absolute left-3 top-3 z-[2] inline-flex size-6 items-center justify-center rounded-[5px] border border-input bg-surface-1 text-primary-foreground shadow-tile",
              selected() && "border-primary bg-primary",
            )}
            aria-hidden="true"
          >
            <Show when={selected()}>
              <svg viewBox="0 0 24 24" class="size-3.5" fill="none" stroke="currentColor" stroke-width="2.5" stroke-linecap="round" stroke-linejoin="round">
                <path d="M5 12l5 5l10 -10" />
              </svg>
            </Show>
          </span>
        </Show>
        {/* Tightly grouped, vertically centered card contents */}
        <div class={cn("relative z-[1] flex w-full flex-1 flex-col items-center justify-center gap-2.5", selecting() && "pointer-events-none")}>
          {/* Icon */}
          <div class="flex items-center justify-center">
            <CardIcon card={c()} size={56} />
          </div>

          {/* Project name */}
          <Tooltip>
            <TooltipTrigger as="div" class="w-full truncate font-display text-base font-semibold leading-tight text-foreground">
              {c().project}
            </TooltipTrigger>
            <TooltipContent>{c().key}</TooltipContent>
          </Tooltip>

          {/* Worktree / instance label */}
          <Show when={worktreeLine()}>
            <Tooltip>
              <TooltipTrigger as="div" class="w-full truncate text-xs text-muted-foreground">
                {worktreeLine()}
              </TooltipTrigger>
              <TooltipContent>{worktreeLine()}</TooltipContent>
            </Tooltip>
          </Show>

          {/* Status badges + elapsed */}
          <div class="flex flex-wrap items-center justify-center gap-1.5">
            <StatusBadge card={c()} />
            <SubsBadge card={c()} />
            <Show when={battery()}>
              <Badge round variant="outline" class="font-mono">
                {c().stepSummary
                  ? `${c().stepSummary!.passed}/${c().stepSummary!.total} steps`
                  : `${c().steps?.length ?? 0} steps`}
              </Badge>
            </Show>
            <Show when={c().archived}>
              <Badge round variant="subtle">
                Archived
              </Badge>
            </Show>
            <Tooltip>
              <TooltipTrigger as="span" class="shrink-0 whitespace-nowrap font-mono text-xs tabular-nums text-muted-foreground">
                {elapsedLabel()}
              </TooltipTrigger>
              <TooltipContent>How long it has been running, or how long the last run lasted</TooltipContent>
            </Tooltip>
          </div>

          {/* Optional battery step progress bar */}
          <Show when={battery() && c().steps?.length}>
            <div class="flex w-full gap-1 pt-0.5" aria-label="Battery step progress">
              <For each={c().steps}>
                {(st) => (
                  <Tooltip>
                    <TooltipTrigger as="span" class={cn("h-1.5 flex-1 rounded-full transition-colors", stepColor(st.status))} />
                    <TooltipContent>{`${st.index + 1}. ${st.label}: ${st.status}`}</TooltipContent>
                  </Tooltip>
                )}
              </For>
            </div>
          </Show>

          {/* Action buttons right on the next line after status tags */}
          <div class="flex flex-wrap items-center justify-center gap-2 pt-0.5">
            <Show
              when={isRun(c())}
              fallback={
                <Show
                  when={isLive(c()) && !paused()}
                  fallback={
                    <ActionButton size="sm" class="shrink-0 gap-1.5" variant="outline" onClick={() => act(() => cardAction(c(), "wake"))}>
                      <PlayGlyph />
                      <span>{paused() ? "Resume" : "Start"}</span>
                    </ActionButton>
                  }
                >
                  <ActionButton
                    size="sm"
                    variant="outline"
                    class="shrink-0 gap-1.5"
                    reason={openReason()}
                    tip={c().url ? `Open ${c().url} in your browser` : undefined}
                    onClick={() => act(() => openUrl(c().url))}
                  >
                    <GlobeGlyph />
                    <span>Open</span>
                  </ActionButton>
                </Show>
              }
            >
              <ActionButton
                size="sm"
                class="shrink-0 gap-1.5"
                variant="outline"
                reason={isLive(c()) && "This run is still going"}
                onClick={() => act(() => cardAction(c(), "rerun"))}
              >
                <RerunGlyph />
                <span>Re-run</span>
              </ActionButton>
            </Show>
            <Show when={folderPath()}>
              <ActionButton
                size="sm"
                variant="outline"
                class="shrink-0 gap-1.5"
                tip={`Open ${folderPath()} on disk`}
                onClick={() => act(() => openPath(folderPath()))}
              >
                <FolderGlyph />
                <span>Folder</span>
              </ActionButton>
            </Show>
          </div>
        </div>

        {/* Reserved footer slot keeps icons & Open|Folder buttons aligned across Detected & managed cards */}
        <div class={cn("relative z-[1] flex h-6 shrink-0 items-center justify-center", selecting() && "pointer-events-none")}>
          <Show when={c().observed}>
            <Tooltip>
              <TooltipTrigger
                as={Badge}
                round
                variant="outline"
                class="shrink-0 font-medium"
              >
                Detected
              </TooltipTrigger>
              <TooltipContent>Rundock found this process already running outside of Rundock.</TooltipContent>
            </Tooltip>
          </Show>
        </div>
      </CardBox>

      <Show when={menuPos()}>
        {(pos) => (
          <Portal>
            <div
              ref={(el) => {
                menuEl = el;
              }}
              role="menu"
              aria-label={`Actions for ${c().project}`}
              class="fixed z-[90] min-w-[184px] rounded-md border border-border-strong bg-popover p-1 text-popover-foreground shadow-lift"
              style={{ left: `${pos().x}px`, top: `${pos().y}px` }}
              onPointerDown={(e) => e.stopPropagation()}
              onClick={(e) => e.stopPropagation()}
              onContextMenu={(e) => e.preventDefault()}
            >
              <button
                type="button"
                role="menuitem"
                class={menuItemClass}
                onClick={() => {
                  setMenuPos(null);
                  props.onSelect(c());
                }}
              >
                Open details
              </button>
              <Show when={c().url}>
                <button
                  type="button"
                  role="menuitem"
                  class={menuItemClass}
                  onClick={() => {
                    setMenuPos(null);
                    void act(() => openUrl(c().url));
                  }}
                >
                  Open in browser
                </button>
              </Show>
              <Show when={folderPath()}>
                <button
                  type="button"
                  role="menuitem"
                  class={menuItemClass}
                  onClick={() => {
                    setMenuPos(null);
                    void act(() => openPath(folderPath()));
                  }}
                >
                  Open folder
                </button>
              </Show>
              <div class="my-1 h-px bg-border-subtle" role="separator" />
              <Show when={isRun(c())}>
                <button
                  type="button"
                  role="menuitem"
                  class={menuItemClass}
                  disabled={isLive(c())}
                  onClick={() => {
                    setMenuPos(null);
                    void act(() => cardAction(c(), "rerun"));
                  }}
                >
                  Re-run
                </button>
              </Show>
              <Show when={!isRun(c()) && !(isLive(c()) && !paused())}>
                <button
                  type="button"
                  role="menuitem"
                  class={menuItemClass}
                  onClick={() => {
                    setMenuPos(null);
                    void act(() => cardAction(c(), "wake"));
                  }}
                >
                  {paused() ? "Resume" : "Start"}
                </button>
              </Show>
              <Show when={isLive(c()) || paused()}>
                <button
                  type="button"
                  role="menuitem"
                  class={menuItemClass}
                  onClick={() => {
                    setMenuPos(null);
                    void act(() => cardAction(c(), "stop"));
                  }}
                >
                  Stop
                </button>
              </Show>
              <Show when={retainArchived() || c().archived}>
                <button
                  type="button"
                  role="menuitem"
                  class={menuItemClass}
                  disabled={!c().archived && isLive(c())}
                  onClick={() => {
                    setMenuPos(null);
                    void act(() => cardAction(c(), c().archived ? "unarchive" : "archive"));
                  }}
                >
                  {c().archived ? "Unarchive" : "Archive"}
                </button>
              </Show>
              <div class="my-1 h-px bg-border-subtle" role="separator" />
              <button
                type="button"
                role="menuitem"
                class={cn(menuItemClass, "text-status-error hover:bg-status-error/10")}
                onClick={() => {
                  setMenuPos(null);
                  props.onRequestDelete?.(c());
                }}
              >
                Delete…
              </button>
            </div>
          </Portal>
        )}
      </Show>
    </>
  );
}
