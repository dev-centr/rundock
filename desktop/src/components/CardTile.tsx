import { For, Show } from "solid-js";
import { Card as CardBox } from "~/components/ui/card";
import { Badge } from "~/components/ui/badge";
import { Separator } from "~/components/ui/separator";
import { Card, cardAction, cardKindTag, cardSecondLine, fmtDuration, isBattery, isLive, isRun, openPath, openUrl } from "../api";
import { liveElapsed, queueRefresh } from "../store";
import { cn } from "~/lib/utils";
import ActionButton from "./ActionButton";
import { CardIcon } from "./Icons";
import { StatusBadge, SubsBadge } from "./Badges";

/** A home-grid card. Clicking the body opens details; only the button inside acts. */
export default function CardTile(props: { card: Card; onSelect: (c: Card) => void; onError: (m: string) => void }) {
  const c = () => props.card;
  const act = async (fn: () => Promise<unknown>) => {
    try {
      await fn();
    } catch (err) {
      props.onError(String(err));
    } finally {
      queueRefresh(30);
    }
  };
  const unused = () => c().section === "unused" || !!c().archived;
  const pathLines = () => {
    const lines: { text: string; open?: "url" | "path" }[] = [];
    if (c().url) lines.push({ text: c().url, open: "url" });
    if (isRun(c()) && c().command?.length) lines.push({ text: c().command.join(" ") });
    if (!c().url && c().cwd && !lines.some((line) => line.text === c().cwd)) lines.push({ text: c().cwd, open: "path" });
    return lines.length ? lines : [{ text: "—" }];
  };
  const primaryAction = (): "wake" | "stop" | "rerun" => {
    if (c().status === "frozen") return "wake";
    if (isLive(c())) return "stop";
    if (isRun(c())) return "rerun";
    return "wake";
  };
  const primaryLabel = () => {
    if (c().status === "frozen") return "Resume";
    if (isLive(c())) return "Stop";
    if (isRun(c())) return "Re-run";
    return "Start";
  };
  const elapsedLabel = () => {
    const sec = liveElapsed(c());
    if (!c().startedAt && sec <= 0 && !isLive(c()) && c().status !== "frozen") return "—";
    return fmtDuration(sec);
  };
  const battery = () => isBattery(c());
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

  return (
    <CardBox
      class={cn(
        "group flex min-h-[156px] cursor-pointer flex-col gap-3 p-4 outline-none transition-[border-color,box-shadow,transform] hover:-translate-y-px hover:border-border-strong/60 hover:shadow-lift focus-visible:ring-2 focus-visible:ring-ring focus-visible:ring-offset-2 focus-visible:ring-offset-background",
        unused() && "border-dashed bg-surface-1/70",
      )}
      tabindex="0"
      role="button"
      aria-label={`${c().project} ${c().name}: open details`}
      onClick={() => props.onSelect(c())}
      onKeyDown={(e: KeyboardEvent) => {
        if ((e.key === "Enter" || e.key === " ") && e.target === e.currentTarget) {
          e.preventDefault();
          props.onSelect(c());
        }
      }}
    >
      <div class="flex min-w-0 items-center gap-3">
        <CardIcon card={c()} size={42} />
        <div class="min-w-0 flex-1">
          <div class="flex min-w-0 items-center gap-2">
            <div class="truncate font-display text-[15px] font-semibold" title={c().key}>
              {c().project}
            </div>
            <Show when={c().observed}>
              <Badge round variant="outline" class="shrink-0 font-medium" title="Rundock found this process already running. Take over to capture its output.">
                Detected
              </Badge>
            </Show>
          </div>
          <Show when={cardSecondLine(c())}>
            <div class="truncate text-sm text-muted-foreground" title={cardSecondLine(c())}>
              {cardSecondLine(c())}
            </div>
          </Show>
        </div>
      </div>

      <div class="flex flex-wrap gap-1.5">
        <StatusBadge card={c()} />
        <Show when={cardKindTag(c())}>
          <Badge round variant="outline" class="font-medium">
            {cardKindTag(c())}
          </Badge>
        </Show>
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
      </div>

      <Show when={battery() && c().steps?.length}>
        <div class="flex gap-1" aria-label="Battery step progress">
          <For each={c().steps}>
            {(st) => (
              <span
                class={cn("h-1.5 flex-1 rounded-full transition-colors", stepColor(st.status))}
                title={`${st.index + 1}. ${st.label}: ${st.status}`}
              />
            )}
          </For>
        </div>
      </Show>

      <div class="mt-auto flex flex-col gap-2">
        <Separator class="bg-border-subtle" />
        <For each={pathLines()}>
          {(line) => (
            <Show
              when={line.open}
              fallback={
                <div class="cursor-text select-text break-all font-mono text-xs leading-relaxed text-muted-foreground" title={line.text}>
                  {line.text}
                </div>
              }
            >
              <a
                href={line.open === "url" ? line.text : "#"}
                class="cursor-pointer break-all font-mono text-xs leading-relaxed text-link underline decoration-current/40 underline-offset-2 hover:text-link-hover"
                title={line.open === "url" ? `Open ${line.text}` : `Open ${line.text} on disk`}
                onMouseDown={(e) => e.stopPropagation()}
                onClick={(e) => {
                  e.preventDefault();
                  e.stopPropagation();
                  if (window.getSelection()?.toString()) return;
                  if (line.open === "url") void act(() => openUrl(line.text));
                  else void act(() => openPath(line.text));
                }}
              >
                {line.text}
              </a>
            </Show>
          )}
        </For>
        <div class="flex items-center justify-between gap-3">
          <span
            class="shrink-0 whitespace-nowrap font-mono text-xs tabular-nums text-muted-foreground"
            title="How long it has been running, or how long the last run lasted"
          >
            {elapsedLabel()}
          </span>
          <ActionButton
            size="sm"
            class="shrink-0"
            variant="outline"
            onClick={() => act(() => cardAction(c(), primaryAction()))}
          >
            {primaryLabel()}
          </ActionButton>
        </div>
      </div>
    </CardBox>
  );
}
