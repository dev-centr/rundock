import type { JSX, ValidComponent } from "solid-js";
import { splitProps } from "solid-js";

import * as ButtonPrimitive from "@kobalte/core/button";
import type { PolymorphicProps } from "@kobalte/core/polymorphic";
import type { VariantProps } from "class-variance-authority";
import { cva } from "class-variance-authority";

import { cn } from "~/lib/utils";

const buttonVariants = cva(
  "inline-flex items-center justify-center gap-2 whitespace-nowrap rounded-md text-sm font-medium ring-offset-background transition-colors focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring focus-visible:ring-offset-2 disabled:pointer-events-none disabled:opacity-50 aria-disabled:opacity-55 aria-disabled:shadow-none [&_svg]:pointer-events-none [&_svg]:size-4 [&_svg]:shrink-0",
  {
    variants: {
      variant: {
        default:
          "bg-primary text-primary-foreground shadow-tile hover:bg-primary/90 aria-disabled:hover:bg-primary",
        destructive: "bg-destructive text-destructive-foreground hover:bg-destructive/90",
        outline:
          "border border-border-strong/70 bg-surface-1 hover:bg-surface-2 hover:text-foreground aria-disabled:hover:bg-surface-1",
        secondary: "bg-secondary text-secondary-foreground hover:bg-surface-3 aria-disabled:hover:bg-secondary",
        ghost: "hover:bg-surface-2 hover:text-foreground aria-disabled:hover:bg-transparent",
        quiet: "text-muted-foreground hover:bg-surface-2 hover:text-foreground aria-disabled:hover:bg-transparent",
        delete:
          "border border-status-error/50 bg-status-error/10 text-status-error hover:border-status-error/70 hover:bg-status-error/20 hover:text-status-error aria-disabled:hover:bg-status-error/10",
        "delete-confirm":
          "border border-status-error/70 bg-status-error text-destructive-foreground hover:bg-status-error/90",
        link: "h-auto px-0 text-link underline underline-offset-4 hover:text-link-hover",
      },
      size: {
        default: "h-10 px-4 py-2",
        sm: "h-9 px-3",
        xs: "h-7 min-w-[24px] px-2.5 text-xs",
        lg: "h-11 px-8",
        icon: "size-10",
      },
    },
    defaultVariants: {
      variant: "default",
      size: "default",
    },
  },
);

type ButtonProps<T extends ValidComponent = "button"> = ButtonPrimitive.ButtonRootProps<T> &
  VariantProps<typeof buttonVariants> & { class?: string | undefined; children?: JSX.Element };

const Button = <T extends ValidComponent = "button">(props: PolymorphicProps<T, ButtonProps<T>>) => {
  const [local, others] = splitProps(props as ButtonProps, ["variant", "size", "class"]);
  return (
    <ButtonPrimitive.Root
      class={cn(buttonVariants({ variant: local.variant, size: local.size }), local.class)}
      {...others}
    />
  );
};

export { Button, buttonVariants };
export type { ButtonProps };
