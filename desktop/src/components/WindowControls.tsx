import { createSignal, onCleanup, onMount, Show } from "solid-js";
import { invoke } from "@tauri-apps/api/core";
import { getCurrentWindow } from "@tauri-apps/api/window";
import { Tooltip, TooltipContent, TooltipTrigger } from "~/components/ui/tooltip";
import { cn } from "~/lib/utils";

/** Caption buttons for the frameless window. Close hides to the background; the engine keeps running. */
export default function WindowControls() {
  const win = getCurrentWindow();
  const [maximized, setMaximized] = createSignal(false);

  const syncMaximized = () => {
    void invoke<boolean>("window_is_maximized")
      .then(setMaximized)
      .catch(() => win.isMaximized().then(setMaximized).catch(() => {}));
  };

  onMount(() => {
    syncMaximized();
    const listen = win.onResized(() => {
      syncMaximized();
    });
    onCleanup(() => {
      void listen.then((unlisten) => unlisten()).catch(() => {});
    });
  });

  const handleMinimize = () => {
    void invoke("window_minimize").catch(() => win.minimize().catch((e) => console.error("minimize failed:", e)));
  };

  const handleToggleMaximize = () => {
    void invoke<boolean>("window_toggle_maximize")
      .then(setMaximized)
      .catch(() =>
        win
          .toggleMaximize()
          .then(syncMaximized)
          .catch((e) => console.error("toggleMaximize failed:", e)),
      );
  };

  const handleHide = () => {
    void invoke("window_hide").catch(() => win.close().catch((e) => console.error("hide failed:", e)));
  };

  const stopDrag = (e: MouseEvent) => {
    e.stopPropagation();
  };

  // Foreground wash stays visible on the glass title bar.
  const btn =
    "inline-flex h-full w-11 items-center justify-center text-muted-foreground transition-colors hover:bg-foreground/10 hover:text-foreground active:bg-foreground/15 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-inset focus-visible:ring-ring";

  return (
    <div class="relative z-10 flex h-full shrink-0" data-tauri-drag-region="false" data-no-drag="true">
      <button
        type="button"
        class={btn}
        aria-label="Minimize"
        onMouseDown={stopDrag}
        onClick={handleMinimize}
      >
        <svg viewBox="0 0 12 12" class="size-3" aria-hidden="true">
          <path d="M1 6h10" fill="none" stroke="currentColor" stroke-width="1.2" />
        </svg>
      </button>
      <button
        type="button"
        class={btn}
        aria-label={maximized() ? "Restore" : "Maximize"}
        onMouseDown={stopDrag}
        onClick={handleToggleMaximize}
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
      <Tooltip placement="bottom">
        <TooltipTrigger
          as="button"
          type="button"
          class={cn(btn, "hover:bg-[#e81123] hover:text-white active:bg-[#c50f1f] active:text-white")}
          aria-label="Hide"
          onMouseDown={stopDrag}
          onClick={handleHide}
        >
          <svg viewBox="0 0 12 12" class="size-3" aria-hidden="true">
            <path d="M2 2l8 8M10 2L2 10" fill="none" stroke="currentColor" stroke-width="1.2" />
          </svg>
        </TooltipTrigger>
        <TooltipContent>Hide to the background. Rundock keeps running.</TooltipContent>
      </Tooltip>
    </div>
  );
}
