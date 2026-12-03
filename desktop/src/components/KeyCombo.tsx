import { For } from "solid-js";
import { cn } from "~/lib/utils";
import { type KeyCombo, keycapLabels } from "~/lib/shortcuts";

/**
 * A key combination drawn as a row of virtual keys, in the order they are pressed.
 * Display only. Settings changes the combo with a separate control.
 */
export default function KeyComboView(props: { combo: KeyCombo; class?: string; decorative?: boolean }) {
  return (
    <span class={cn("inline-flex items-center gap-1", props.class)} aria-hidden={props.decorative ? "true" : undefined}>
      <For each={keycapLabels(props.combo)}>
        {(label) => (
          <kbd class="inline-flex h-6 min-w-6 items-center justify-center rounded-[5px] border border-border-strong/70 bg-surface-2 px-1.5 font-sans text-[11px] font-medium leading-none text-foreground shadow-[0_1px_0_hsl(var(--border-strong)/0.55)]">
            {label}
          </kbd>
        )}
      </For>
    </span>
  );
}
