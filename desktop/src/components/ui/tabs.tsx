import type { Component, JSX, ValidComponent } from "solid-js";
import { createContext, createEffect, createUniqueId, on, onCleanup, onMount, splitProps, useContext } from "solid-js";

import type { PolymorphicProps } from "@kobalte/core/polymorphic";
import * as TabsPrimitive from "@kobalte/core/tabs";

import { outerBlockHeight, useDialogStability } from "~/components/ui/dialog";
import { cn } from "~/lib/utils";

interface TabsStabilityContextValue {
  enabled: () => boolean;
  registerPanel: (value: string, el: HTMLElement) => () => void;
}

const TabsStabilityContext = createContext<TabsStabilityContextValue>();

const TabsStabilityBridge: Component<{ enabled: boolean; scope?: string; children?: JSX.Element }> = (props) => {
  const tabsCtx = TabsPrimitive.useTabsContext();
  const dialogStability = useDialogStability();
  const regionId = createUniqueId();
  const panelEls = new Map<string, HTMLElement>();
  let ro: ResizeObserver | undefined;

  const ctx: TabsStabilityContextValue = {
    enabled: () => props.enabled && dialogStability != null,
    registerPanel(value, el) {
      panelEls.set(value, el);
      ro?.observe(el);
      dialogStability?.notify();
      return () => {
        if (panelEls.get(value) === el) {
          panelEls.delete(value);
          ro?.unobserve(el);
          dialogStability?.notify();
        }
      };
    },
  };

  onMount(() => {
    if (!dialogStability) return;
    ro = new ResizeObserver(() => {
      if (props.enabled) dialogStability.notify();
    });
    for (const el of panelEls.values()) ro.observe(el);

    const unregister = dialogStability.registerRegion({
      id: regionId,
      getSnapshot() {
        const heights: Record<string, number> = {};
        if (props.enabled) {
          for (const [k, el] of panelEls.entries()) {
            heights[k] = outerBlockHeight(el);
          }
        }
        return {
          scope: props.scope ?? regionId,
          activeKey: String(tabsCtx.listState().selectedKey() ?? ""),
          heights,
          vertical: props.enabled,
        };
      },
    });

    onCleanup(() => {
      unregister();
      ro?.disconnect();
      ro = undefined;
    });
  });

  createEffect(
    on(
      () => String(tabsCtx.listState().selectedKey() ?? ""),
      () => {
        if (!props.enabled || !dialogStability) return;
        dialogStability.notify(true);
        dialogStability.resetBodyScroll();
      },
      { defer: true },
    ),
  );

  return <TabsStabilityContext.Provider value={ctx}>{props.children}</TabsStabilityContext.Provider>;
};

type TabsProps<T extends ValidComponent = "div"> = TabsPrimitive.TabsRootProps<T> & {
  class?: string | undefined;
  /** Keep the enclosing dialog at the height of the tallest tab. Defaults to true inside DialogContent. */
  stabilizeHeight?: boolean | undefined;
  /** Optional coupling scope shared with other option-switching regions in the same dialog. */
  stabilityScope?: string | undefined;
  children?: JSX.Element;
};

const Tabs = <T extends ValidComponent = "div">(props: PolymorphicProps<T, TabsProps<T>>) => {
  const [local, others] = splitProps(props as TabsProps, ["class", "stabilizeHeight", "stabilityScope", "children"]);
  const dialogStability = useDialogStability();
  const enabled = () => (local.stabilizeHeight ?? true) && dialogStability != null;

  return (
    <TabsPrimitive.Root class={cn("relative", local.class)} {...others}>
      <TabsStabilityBridge enabled={enabled()} scope={local.stabilityScope}>
        {local.children}
      </TabsStabilityBridge>
    </TabsPrimitive.Root>
  );
};

type TabsListProps<T extends ValidComponent = "div"> = TabsPrimitive.TabsListProps<T> & { class?: string | undefined };

const TabsList = <T extends ValidComponent = "div">(props: PolymorphicProps<T, TabsListProps<T>>) => {
  const [local, others] = splitProps(props as TabsListProps, ["class"]);
  return (
    <TabsPrimitive.List
      class={cn("inline-flex h-10 items-center justify-center rounded-md bg-surface-2 p-1 text-muted-foreground", local.class)}
      {...others}
    />
  );
};

type TabsTriggerProps<T extends ValidComponent = "button"> = TabsPrimitive.TabsTriggerProps<T> & {
  class?: string | undefined;
};

const TabsTrigger = <T extends ValidComponent = "button">(props: PolymorphicProps<T, TabsTriggerProps<T>>) => {
  const [local, others] = splitProps(props as TabsTriggerProps, ["class"]);
  return (
    <TabsPrimitive.Trigger
      class={cn(
        "inline-flex min-h-[32px] items-center justify-center whitespace-nowrap rounded-sm px-3 py-1.5 text-sm font-medium ring-offset-background transition-all hover:text-foreground focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring focus-visible:ring-offset-2 disabled:pointer-events-none disabled:opacity-50 data-[selected]:bg-card data-[selected]:text-foreground data-[selected]:shadow-tile",
        local.class,
      )}
      {...others}
    />
  );
};

type TabsContentProps<T extends ValidComponent = "div"> = TabsPrimitive.TabsContentProps<T> & {
  class?: string | undefined;
  children?: JSX.Element;
};

const TabsContent = <T extends ValidComponent = "div">(props: PolymorphicProps<T, TabsContentProps<T>>) => {
  const [local, others] = splitProps(props as TabsContentProps, ["class", "children", "ref"]);
  const stability = useContext(TabsStabilityContext);

  if (!stability?.enabled()) {
    return (
      <TabsPrimitive.Content
        ref={local.ref}
        class={cn("mt-2 ring-offset-background focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring focus-visible:ring-offset-2", local.class)}
        {...others}
      >
        {local.children}
      </TabsPrimitive.Content>
    );
  }

  const tabsCtx = TabsPrimitive.useTabsContext();
  let outerEl: HTMLElement | undefined;
  let innerEl: HTMLDivElement | undefined;

  const isSelected = () => String(tabsCtx.listState().selectedKey() ?? "") === String(others.value);

  createEffect(() => {
    if (outerEl) outerEl.inert = !isSelected();
  });

  onMount(() => {
    if (!innerEl) return;
    const unregister = stability.registerPanel(String(others.value), innerEl);
    onCleanup(unregister);
  });

  return (
    <TabsPrimitive.Content
      ref={(el: HTMLElement) => {
        outerEl = el;
        if (typeof local.ref === "function") (local.ref as (el: HTMLElement) => void)(el);
      }}
      forceMount
      aria-hidden={isSelected() ? undefined : "true"}
      class={
        isSelected()
          ? "flow-root min-w-0 w-full ring-offset-background focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring focus-visible:ring-offset-2"
          : "pointer-events-none invisible absolute inset-x-0 top-0 h-0 overflow-hidden"
      }
      {...others}
    >
      <div
        ref={(el) => {
          innerEl = el;
        }}
        data-stable-tab={String(others.value)}
        class={cn("flow-root min-w-0 mt-2", local.class)}
      >
        {local.children}
      </div>
    </TabsPrimitive.Content>
  );
};

export { Tabs, TabsList, TabsTrigger, TabsContent };
