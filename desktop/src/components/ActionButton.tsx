import { ComponentProps, JSX, Show, createSignal, createUniqueId, onCleanup, splitProps } from "solid-js";
import { Button, type ButtonProps } from "~/components/ui/button";
import { Tooltip, TooltipContent, TooltipTrigger } from "~/components/ui/tooltip";
import { cn } from "~/lib/utils";

type Props = Omit<ButtonProps, "onClick"> & {
  /** When set, the action is unavailable: the button stays focusable (aria-disabled), the reason shows as a tooltip, and a click announces it. */
  reason?: string | null | false;
  /** Tooltip for an available action. */
  tip?: string;
  placement?: ComponentProps<typeof Tooltip>["placement"];
  onClick?: (e: MouseEvent) => void;
  children?: JSX.Element;
  "aria-label"?: string;
};

/** A solid-ui Button that explains itself when it can't act (view-conformance: muted controls). */
export default function ActionButton(props: Props) {
  const [local, rest] = splitProps(props, ["reason", "tip", "placement", "onClick", "children", "class"]);
  const [flash, setFlash] = createSignal<string | null>(null);
  const reasonId = createUniqueId();
  let timer: number | undefined;
  onCleanup(() => window.clearTimeout(timer));

  const click = (e: MouseEvent) => {
    e.stopPropagation();
    if (local.reason) {
      e.preventDefault();
      setFlash(local.reason);
      window.clearTimeout(timer);
      timer = window.setTimeout(() => setFlash(null), 2800);
      return;
    }
    local.onClick?.(e);
  };
  const tipText = () => local.reason || local.tip;

  return (
    <span class="relative inline-flex">
      <Tooltip disabled={!tipText()} placement={local.placement}>
        <TooltipTrigger
          as={Button}
          {...(rest as any)}
          class={cn(local.class)}
          aria-disabled={local.reason ? "true" : undefined}
          aria-describedby={local.reason ? reasonId : undefined}
          onClick={click}
        >
          {local.children}
        </TooltipTrigger>
        <Show when={tipText()}>
          <TooltipContent>{tipText()}</TooltipContent>
        </Show>
      </Tooltip>
      {/* The reason stays available to screen readers (and checkers) without a hover. */}
      <Show when={local.reason}>
        <span id={reasonId} role="tooltip" class="sr-only">
          {local.reason}
        </span>
      </Show>
      <span
        role="status"
        aria-live="polite"
        class={cn(
          "pointer-events-none absolute left-1/2 top-full z-40 mt-1.5 w-max max-w-[16rem] -translate-x-1/2 rounded-md border border-border-subtle bg-popover px-2.5 py-1 text-xs text-popover-foreground shadow-lift transition-opacity",
          flash() ? "opacity-100" : "sr-only opacity-0",
        )}
      >
        {flash() ?? ""}
      </span>
    </span>
  );
}
