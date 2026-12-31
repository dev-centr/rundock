import type { JSX, ValidComponent } from "solid-js";
import { Show, splitProps, type Component } from "solid-js";

import type { PolymorphicProps } from "@kobalte/core/polymorphic";
import * as TooltipPrimitive from "@kobalte/core/tooltip";

import { cn } from "~/lib/utils";

const TooltipTrigger = TooltipPrimitive.Trigger;

const Tooltip: Component<TooltipPrimitive.TooltipRootProps> = (props) => {
  return (
    <TooltipPrimitive.Root
      gutter={6}
      openDelay={350}
      closeDelay={80}
      skipDelayDuration={300}
      ignoreSafeArea
      {...props}
    />
  );
};

type TooltipContentProps<T extends ValidComponent = "div"> = TooltipPrimitive.TooltipContentProps<T> & {
  class?: string | undefined;
};

const TooltipContent = <T extends ValidComponent = "div">(props: PolymorphicProps<T, TooltipContentProps<T>>) => {
  const [local, others] = splitProps(props as TooltipContentProps, ["class"]);
  return (
    <TooltipPrimitive.Portal>
      <TooltipPrimitive.Content
        class={cn(
          "pointer-events-none z-[100] max-w-xs origin-[var(--kb-tooltip-content-transform-origin)] select-none overflow-hidden rounded-md border border-border-subtle bg-popover px-3 py-1.5 text-xs text-popover-foreground shadow-lift animate-in fade-in-0 zoom-in-95",
          local.class,
        )}
        {...others}
      />
    </TooltipPrimitive.Portal>
  );
};

type TipProps = {
  text?: JSX.Element | string | null | false;
  placement?: TooltipPrimitive.TooltipRootProps["placement"];
  contentClass?: string;
  class?: string;
  as?: ValidComponent;
  children: JSX.Element;
};

const Tip: Component<TipProps> = (props) => {
  return (
    <Tooltip disabled={!props.text} placement={props.placement}>
      <TooltipTrigger as={props.as ?? "span"} class={props.class ?? "inline-flex"}>
        {props.children}
      </TooltipTrigger>
      <Show when={props.text}>
        <TooltipContent class={props.contentClass}>{props.text}</TooltipContent>
      </Show>
    </Tooltip>
  );
};

export { Tooltip, TooltipTrigger, TooltipContent, Tip };
