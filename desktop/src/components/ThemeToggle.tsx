import { Show } from "solid-js";
import { Button } from "~/components/ui/button";
import { Tooltip, TooltipContent, TooltipTrigger } from "~/components/ui/tooltip";
import { isOverridden, theme, toggleTheme } from "~/lib/theme";

/** One iconified light/dark switch. It follows the OS theme until clicked; an OS theme change clears the choice. */
export default function ThemeToggle() {
  const next = () => (theme() === "dark" ? "light" : "dark");
  const label = () => `Switch to ${next()} theme`;
  return (
    <Tooltip placement="top">
      <TooltipTrigger
        as={Button}
        variant="quiet"
        size="icon"
        class="size-9 shrink-0 p-0"
        aria-label={label()}
        aria-pressed={theme() === "dark"}
        onClick={toggleTheme}
      >
        <Show
          when={theme() === "dark"}
          fallback={
            <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
              <path d="M12 3a6 6 0 0 0 9 9 9 9 0 1 1-9-9Z" />
            </svg>
          }
        >
          <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
            <circle cx="12" cy="12" r="4" />
            <path d="M12 2v2M12 20v2M4.93 4.93l1.41 1.41M17.66 17.66l1.41 1.41M2 12h2M20 12h2M6.34 17.66l-1.41 1.41M19.07 4.93l-1.41 1.41" />
          </svg>
        </Show>
      </TooltipTrigger>
      <TooltipContent>
        {label()}
        {isOverridden() ? " (follows your system again when its theme changes)" : ""}
      </TooltipContent>
    </Tooltip>
  );
}
