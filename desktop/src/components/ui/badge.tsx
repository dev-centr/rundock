import type { Component, ComponentProps } from "solid-js";
import { splitProps } from "solid-js";

import type { VariantProps } from "class-variance-authority";
import { cva } from "class-variance-authority";

import { cn } from "~/lib/utils";

const badgeVariants = cva(
  "inline-flex items-center gap-1.5 whitespace-nowrap rounded-md border px-2 py-0.5 text-xs font-semibold transition-colors",
  {
    variants: {
      variant: {
        default: "border-transparent bg-primary text-primary-foreground",
        secondary: "border-transparent bg-secondary text-secondary-foreground",
        outline: "border-border-subtle text-foreground",
        subtle: "border-border-subtle bg-surface-2 font-medium text-muted-foreground",
        running: "border-status-running/30 bg-status-running/10 text-status-running",
        paused: "border-status-paused/30 bg-status-paused/10 text-status-paused",
        stopped: "border-status-stopped/30 bg-status-stopped/10 text-status-stopped",
        push: "border-status-push/35 bg-status-push/10 text-status-push",
        error: "border-status-error/35 bg-status-error/10 text-status-error",
      },
    },
    defaultVariants: {
      variant: "default",
    },
  },
);

type BadgeProps = ComponentProps<"div"> &
  VariantProps<typeof badgeVariants> & {
    round?: boolean;
  };

const Badge: Component<BadgeProps> = (props) => {
  const [local, others] = splitProps(props, ["class", "variant", "round"]);
  return <div class={cn(badgeVariants({ variant: local.variant }), local.round && "rounded-full", local.class)} {...others} />;
};

export type { BadgeProps };
export { Badge, badgeVariants };
