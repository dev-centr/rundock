import { createSignal, onCleanup, onMount, Show } from "solid-js";
import { getCurrentWindow } from "@tauri-apps/api/window";
import { cn } from "~/lib/utils";

/** Caption buttons for the frameless window. Close hides to the background; the engine keeps running. */
export default function WindowControls() {
  const win = getCurrentWindow();
  const [maximized, setMaximized] = createSignal(false);

  onMount(() => {
    void win.isMaximized().then(setMaximized);
    const listen = win.onResized(() => {
      void win.isMaximized().then(setMaximized);
    });
    onCleanup(() => {
      void listen.then((unlisten) => unlisten());
    });
  });

  const btn =
    "inline-flex h-full w-11 items-center justify-center text-muted-foreground transition-colors duration-100 hover:bg-surface-3 hover:text-foreground focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-inset focus-visible:ring-ring";

  return (
    <div class="flex h-full shrink-0">
      <button type="button" class={btn} aria-label="Minimize" onClick={() => void win.minimize()}>
        <svg viewBox="0 0 12 12" class="size-3" aria-hidden="true">
          <path d="M1 6h10" fill="none" stroke="currentColor" stroke-width="1.2" />
        </svg>
      </button>
      <button
        type="button"
        class={btn}
        aria-label={maximized() ? "Restore" : "Maximize"}
        onClick={() => void win.toggleMaximize()}
      >
        <Show
          when={maximized()}
          fallback={
            <svg viewBox="0 0 12 12" class="size-3" aria-hidden="true">
              <rect x="1.5" y="1.5" width="9" height="9" fill="none" stroke="currentColor" stroke-width="1.2" />
            </svg>
          }
        >
          <svg viewBox="0 0 12 12" class="size-3" aria-hidden="true">
            <path d="M3.5 4.5V2.5h6v6h-2" fill="none" stroke="currentColor" stroke-width="1.2" />
            <rect x="2" y="4" width="6" height="6" fill="none" stroke="currentColor" stroke-width="1.2" />
          </svg>
        </Show>
      </button>
      <button
        type="button"
        class={cn(btn, "hover:bg-[#e81123] hover:text-white active:bg-[#c50f1f] active:text-white")}
        aria-label="Hide"
        title="Hide to the background. Rundock keeps running."
        onClick={() => void win.close()}
      >
        <svg viewBox="0 0 12 12" class="size-3" aria-hidden="true">
          <path d="M2 2l8 8M10 2L2 10" fill="none" stroke="currentColor" stroke-width="1.2" />
        </svg>
      </button>
    </div>
  );
}
