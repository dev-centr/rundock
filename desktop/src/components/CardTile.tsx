import { Show } from "solid-js";
import { Card, cardAction, isLive, isRun, openUrl } from "../api";
import { queueRefresh, liveElapsed } from "../store";
import { fmtDuration } from "../api";
import { CardIcon } from "./Icons";
import { StatusBadge, SubsBadge } from "./Badges";

/** A home-grid card. Clicking the body opens details; only the Open button launches the site. */
export default function CardTile(props: { card: Card; onSelect: (c: Card) => void; onError: (m: string) => void }) {
  const c = () => props.card;
  const act = async (e: MouseEvent, fn: () => Promise<unknown>) => {
    e.stopPropagation();
    try {
      await fn();
    } catch (err) {
      props.onError(String(err));
    } finally {
      queueRefresh(30);
    }
  };
  const variantPill = () => {
    const parts = [c().variant, c().worktree?.label || c().worktree?.branch].filter(
      (p, i, a) => p && a.indexOf(p) === i,
    );
    return parts.join(" · ");
  };

  return (
    <article
      class={`tile ${c().section === "unused" ? "tile-unused" : ""}`}
      tabindex="0"
      role="button"
      aria-label={`${c().project} ${c().name} details`}
      onClick={() => props.onSelect(c())}
      onKeyDown={(e) => {
        if (e.key === "Enter" || e.key === " ") {
          e.preventDefault();
          props.onSelect(c());
        }
      }}
    >
      <header class="tile-head">
        <CardIcon card={c()} size={42} />
        <div class="tile-title">
          <div class="tile-name" title={c().key}>
            {c().project}
            <Show when={c().name && c().name !== c().project}>
              <span class="tile-sub"> / {c().name}</span>
            </Show>
          </div>
          <div class="tile-pills">
            <Show when={variantPill()}>
              <span class="pill">{variantPill()}</span>
            </Show>
            <span class="pill pill-id">{c().id}</span>
          </div>
        </div>
      </header>

      <div class="tile-badges">
        <StatusBadge card={c()} />
        <SubsBadge card={c()} />
        <Show when={isLive(c()) || c().elapsedSec > 0}>
          <span class="badge muted" title="elapsed">
            {fmtDuration(liveElapsed(c()))}
          </span>
        </Show>
      </div>

      <footer class="tile-foot">
        <span class="tile-url" title={c().url || c().cwd}>
          {c().url || (isRun(c()) ? c().command?.join(" ") : c().cwd) || "—"}
        </span>
        <Show
          when={isRun(c())}
          fallback={
            <Show
              when={isLive(c()) && c().status !== "frozen"}
              fallback={
                <button class="btn btn-small" onClick={(e) => act(e, () => cardAction(c(), "wake"))}>
                  {c().status === "frozen" ? "Resume" : "Start"}
                </button>
              }
            >
              <button
                class="btn btn-small btn-primary"
                disabled={!c().url}
                onClick={(e) => act(e, () => openUrl(c().url))}
              >
                Open
              </button>
            </Show>
          }
        >
          <button
            class="btn btn-small"
            disabled={isLive(c())}
            onClick={(e) => act(e, () => cardAction(c(), "rerun"))}
          >
            Re-run
          </button>
        </Show>
      </footer>
    </article>
  );
}
