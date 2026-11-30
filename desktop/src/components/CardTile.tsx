import { Show } from "solid-js";
import { Card as CardBox } from "~/components/ui/card";
import { Badge } from "~/components/ui/badge";
import { Separator } from "~/components/ui/separator";
import { Card, cardAction, fmtDuration, isLive, isRun, openUrl } from "../api";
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
  const variantPill = () =>
    [c().variant, c().worktree?.label || c().worktree?.branch].filter((p, i, a) => p && a.indexOf(p) === i).join(" · ");
  const unused = () => c().section === "unused";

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
          <div class="truncate font-display text-[15px] font-semibold" title={c().key}>
            {c().project}
            <Show when={c().name && c().name !== c().project}>
              <span class="font-medium text-muted-foreground"> / {c().name}</span>
            </Show>
          </div>
          <div class="mt-1 flex flex-wrap items-center gap-1.5">
            <Show when={variantPill()}>
              <Badge round variant="outline" class="font-medium">
                {variantPill()}
              </Badge>
            </Show>
            <Badge round variant="subtle">
              {c().id}
            </Badge>
          </div>
        </div>
      </div>

      <div class="flex flex-wrap gap-1.5">
        <StatusBadge card={c()} />
        <SubsBadge card={c()} />
        <Show when={isLive(c()) || c().elapsedSec > 0}>
          <Badge round variant="subtle" class="font-mono" title="Elapsed">
            {fmtDuration(liveElapsed(c()))}
          </Badge>
        </Show>
      </div>

      <div class="mt-auto">
        <Separator class="mb-3 bg-border-subtle" />
        <div class="flex items-center gap-3">
          <span
            class="min-w-0 flex-1 truncate font-mono text-xs text-muted-foreground"
            title={c().url || c().cwd}
            data-view-check-ignore="text-truncation"
            data-view-check-reason="The card footer ellipsizes long URLs and paths by design; the full value is in the title and on the details page."
          >
            {c().url || (isRun(c()) ? c().command?.join(" ") : c().cwd) || "—"}
          </span>
          <Show
            when={isRun(c())}
            fallback={
              <Show
                when={isLive(c()) && c().status !== "frozen"}
                fallback={
                  <ActionButton size="sm" variant="outline" onClick={() => act(() => cardAction(c(), "wake"))}>
                    {c().status === "frozen" ? "Resume" : "Start"}
                  </ActionButton>
                }
              >
                <ActionButton
                  size="sm"
                  reason={!c().url && "This card has no URL"}
                  tip={c().url ? `Open ${c().url} in your browser` : undefined}
                  onClick={() => act(() => openUrl(c().url))}
                >
                  Open
                </ActionButton>
              </Show>
            }
          >
            <ActionButton
              size="sm"
              variant="outline"
              reason={isLive(c()) && "This run is still going"}
              onClick={() => act(() => cardAction(c(), "rerun"))}
            >
              Re-run
            </ActionButton>
          </Show>
        </div>
      </div>
    </CardBox>
  );
}
