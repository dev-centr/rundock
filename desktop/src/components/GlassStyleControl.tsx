import { For } from "solid-js";
import { glassStyle, setGlassStyle, type GlassStyle } from "~/store";
import { cn } from "~/lib/utils";

const OPTIONS: { id: GlassStyle; label: string }[] = [
  { id: "glass", label: "Glass" },
  { id: "frost", label: "Frost" },
  { id: "dark", label: "Dark" },
];

/** Minimal three-option segmented control for the header and footer glass preset. */
export default function GlassStyleControl(props: { class?: string }) {
  return (
    <div class={cn("flex items-center justify-between gap-3", props.class)}>
      <span class="text-sm font-medium text-foreground">Frame glass</span>
      <div
        role="radiogroup"
        aria-label="Frame glass style"
        data-testid="glass-style-control"
        class="inline-flex items-center gap-0.5 rounded-md border border-border-subtle bg-surface-2 p-0.5"
      >
        <For each={OPTIONS}>
          {(opt) => {
            const active = () => glassStyle() === opt.id;
            return (
              <button
                type="button"
                role="radio"
                aria-checked={active()}
                data-glass-option={opt.id}
                class={cn(
                  "inline-flex h-7 items-center justify-center rounded-sm border px-3 text-xs font-medium transition-colors focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring focus-visible:ring-offset-1 focus-visible:ring-offset-background",
                  active()
                    ? "border-border-subtle bg-card text-foreground shadow-tile"
                    : "border-transparent text-muted-foreground hover:text-foreground",
                )}
                onClick={() => setGlassStyle(opt.id)}
              >
                {opt.label}
              </button>
            );
          }}
        </For>
      </div>
    </div>
  );
}
