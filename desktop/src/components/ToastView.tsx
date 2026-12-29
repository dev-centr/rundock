import { Show, createSignal, onCleanup, onMount } from "solid-js";
import { listen } from "@tauri-apps/api/event";
import { NOTICE_MAX_AGE_MS, ToastPayload, activateToastTarget, dismissToastNotice, getPendingToast } from "../api";
import { RundockMark } from "./Icons";

/** Compact non-activating toast window (`?view=toast`). Click to open Rundock and scroll to the card. */
export default function ToastView() {
  const [payload, setPayload] = createSignal<ToastPayload | null>(null);
  const [hovered, setHovered] = createSignal(false);
  let hideTimer: number | undefined;
  let maxTimer: number | undefined;

  const scheduleMaxExpiry = (p: ToastPayload) => {
    window.clearTimeout(maxTimer);
    const issuedMs = (p.issuedAtUnix && p.issuedAtUnix > 0 ? p.issuedAtUnix * 1000 : Date.now());
    const remaining = Math.max(0, issuedMs + NOTICE_MAX_AGE_MS - Date.now());
    maxTimer = window.setTimeout(() => {
      void dismissToastNotice();
    }, remaining);
  };

  const scheduleAutoDismiss = () => {
    window.clearTimeout(hideTimer);
    hideTimer = window.setTimeout(() => {
      if (!hovered()) void dismissToastNotice();
    }, 8000);
  };

  const showPayload = (p: ToastPayload) => {
    setPayload(p);
    scheduleAutoDismiss();
    scheduleMaxExpiry(p);
  };

  onMount(() => {
    void getPendingToast()
      .then((p) => {
        if (p) {
          showPayload(p);
        }
      })
      .catch(() => {});

    let unlisten: (() => void) | undefined;
    void listen<ToastPayload>("rundock://toast-update", (ev) => {
      if (ev.payload) {
        showPayload(ev.payload);
      }
    }).then((fn) => {
      unlisten = fn;
    });

    onCleanup(() => {
      window.clearTimeout(hideTimer);
      window.clearTimeout(maxTimer);
      unlisten?.();
    });
  });

  const handleOpen = () => {
    const p = payload();
    if (!p) return;
    void activateToastTarget(p.cardKey);
  };

  return (
    <div class="flex h-screen w-screen items-stretch px-3 pb-3.5 pt-2.5">
      <Show when={payload()}>
        {(p) => (
          <div
            role="button"
            tabindex="0"
            data-testid="toast-card"
            class="group flex w-full cursor-pointer items-center gap-3 rounded-xl border border-border-strong/70 bg-card/95 px-3.5 py-2.5 text-foreground shadow-[0_4px_12px_-2px_hsl(var(--shadow-color)/0.28),0_1px_2px_hsl(var(--shadow-color)/0.12)] transition-colors hover:border-primary/70 hover:bg-surface-2 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring"
            onMouseEnter={() => {
              setHovered(true);
              window.clearTimeout(hideTimer);
            }}
            onMouseLeave={() => {
              setHovered(false);
              scheduleAutoDismiss();
            }}
            onClick={handleOpen}
            onKeyDown={(e) => {
              if (e.key === "Enter" || e.key === " ") {
                e.preventDefault();
                handleOpen();
              }
            }}
          >
            <RundockMark size={28} class="shrink-0" />
            <div class="min-w-0 flex-1">
              <div class="flex items-center gap-1.5">
                <span class="truncate font-display text-sm font-semibold">{p().title}</span>
                <Show when={p().badge}>
                  <span class="shrink-0 rounded-full border border-border-subtle bg-surface-2 px-1.5 py-0.5 text-[10px] font-medium text-muted-foreground">
                    {p().badge}
                  </span>
                </Show>
              </div>
              <p class="truncate text-xs text-muted-foreground">{p().body}</p>
            </div>
            <button
              type="button"
              aria-label="Dismiss notification"
              data-testid="toast-dismiss"
              class="inline-flex size-6 shrink-0 items-center justify-center rounded-md text-muted-foreground transition-colors hover:bg-surface-3 hover:text-foreground"
              onClick={(e) => {
                e.stopPropagation();
                void dismissToastNotice();
              }}
            >
              <svg viewBox="0 0 24 24" class="size-3.5" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" aria-hidden="true">
                <path d="M18 6 6 18M6 6l12 12" />
              </svg>
            </button>
          </div>
        )}
      </Show>
    </div>
  );
}
