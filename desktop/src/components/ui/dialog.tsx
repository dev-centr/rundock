import type { Component, ComponentProps, JSX, ValidComponent } from "solid-js";
import { For, createContext, createEffect, createSignal, createUniqueId, on, onCleanup, onMount, splitProps, useContext } from "solid-js";

import * as DialogPrimitive from "@kobalte/core/dialog";
import type { PolymorphicProps } from "@kobalte/core/polymorphic";

import { clampDialogMinHeight, computeStableDialogTarget, type OptionHeightSnapshot } from "~/lib/stable-dialog";
import { cn } from "~/lib/utils";

const Dialog = DialogPrimitive.Root;
const DialogTrigger = DialogPrimitive.Trigger;

interface BodyEntry {
  bodyEl: HTMLElement;
  innerEl: HTMLElement;
}

interface StabilityRegion {
  id: string;
  getSnapshot: () => OptionHeightSnapshot;
}

interface DialogStabilityContextValue {
  registerRegion: (region: StabilityRegion) => () => void;
  registerBody: (bodyEl: HTMLElement, innerEl: HTMLElement) => () => void;
  notify: (sync?: boolean) => void;
  resetBodyScroll: () => void;
}

const DialogStabilityContext = createContext<DialogStabilityContextValue>();

/** Access the surrounding DialogContent's stability coordinator, if mounted inside one. */
function useDialogStability(): DialogStabilityContextValue | undefined {
  return useContext(DialogStabilityContext);
}

function assignRef(ref: unknown, el: HTMLElement) {
  if (typeof ref === "function") {
    (ref as (el: HTMLElement) => void)(el);
  }
}

function mergeStyle(
  base: JSX.CSSProperties,
  extra: JSX.CSSProperties | string | undefined,
): JSX.CSSProperties | string {
  if (typeof extra === "string") {
    const serialized = Object.entries(base)
      .filter(([, v]) => v !== undefined && v !== null && v !== "")
      .map(([k, v]) => `${k}: ${String(v)}`)
      .join("; ");
    if (!serialized) return extra;
    const trimmed = extra.trim();
    return trimmed ? `${serialized}; ${trimmed}` : serialized;
  }
  return { ...base, ...(extra ?? {}) };
}

function parsePx(value: string): number {
  const n = parseFloat(value);
  return Number.isFinite(n) ? n : 0;
}

function verticalMargins(el: HTMLElement): number {
  const cs = getComputedStyle(el);
  return parsePx(cs.marginTop) + parsePx(cs.marginBottom);
}

function verticalChrome(el: HTMLElement): number {
  const cs = getComputedStyle(el);
  return (
    parsePx(cs.borderTopWidth) +
    parsePx(cs.borderBottomWidth) +
    parsePx(cs.paddingTop) +
    parsePx(cs.paddingBottom)
  );
}

/** Pre-transform outer block height (unaffected by open zoom/scale animations). */
export function outerBlockHeight(el: HTMLElement): number {
  return el.offsetHeight + verticalMargins(el);
}

function collectFlowChildren(container: HTMLElement): HTMLElement[] {
  const out: HTMLElement[] = [];
  for (const child of Array.from(container.children)) {
    if (!(child instanceof HTMLElement)) continue;
    if (child.hasAttribute("data-dialog-ignore-measure")) continue;
    const cs = getComputedStyle(child);
    if (cs.display === "none") continue;
    if (cs.position === "absolute" || cs.position === "fixed") continue;
    if (cs.display === "contents") {
      out.push(...collectFlowChildren(child));
      continue;
    }
    out.push(child);
  }
  return out;
}

/**
 * Recursively computes an element's unconstrained natural border-box height by
 * substituting the unstretched `bodyEntry.innerEl` height for `bodyEntry.bodyEl`.
 * This avoids both `min-height` ratcheting and scroll-clipping errors.
 */
function measureNaturalElementHeight(el: HTMLElement, bodyEntry: BodyEntry | null): number {
  if (!bodyEntry || !el.contains(bodyEntry.bodyEl)) {
    return el.offsetHeight;
  }
  if (el === bodyEntry.bodyEl) {
    return outerBlockHeight(bodyEntry.innerEl) + verticalChrome(el);
  }

  const cs = getComputedStyle(el);
  const children = collectFlowChildren(el);
  const isRowFlex =
    (cs.display === "flex" || cs.display === "inline-flex") &&
    (cs.flexDirection === "row" || cs.flexDirection === "row-reverse");

  if (isRowFlex) {
    let maxH = 0;
    for (const child of children) {
      const h = measureNaturalElementHeight(child, bodyEntry) + verticalMargins(child);
      if (h > maxH) maxH = h;
    }
    return verticalChrome(el) + maxH;
  }

  const isFlexOrGrid =
    cs.display === "flex" ||
    cs.display === "inline-flex" ||
    cs.display === "grid" ||
    cs.display === "inline-grid";
  const gapY = isFlexOrGrid ? parsePx(cs.rowGap !== "normal" ? cs.rowGap : cs.gap) : 0;

  let total = verticalChrome(el);
  for (let i = 0; i < children.length; i++) {
    const child = children[i];
    total += measureNaturalElementHeight(child, bodyEntry) + verticalMargins(child);
    if (i > 0) total += gapY;
  }
  return total;
}

const DialogPortal: Component<DialogPrimitive.DialogPortalProps> = (props) => {
  const [, rest] = splitProps(props, ["children"]);
  return (
    <DialogPrimitive.Portal {...rest}>
      <div class="fixed inset-x-0 bottom-0 top-12 z-50 flex items-start justify-center p-4 sm:items-center">{props.children}</div>
    </DialogPrimitive.Portal>
  );
};

type DialogOverlayProps<T extends ValidComponent = "div"> = DialogPrimitive.DialogOverlayProps<T> & {
  class?: string | undefined;
};

const DialogOverlay = <T extends ValidComponent = "div">(props: PolymorphicProps<T, DialogOverlayProps<T>>) => {
  const [, rest] = splitProps(props as DialogOverlayProps, ["class"]);
  return (
    <DialogPrimitive.Overlay
      class={cn(
        "fixed inset-x-0 bottom-0 top-12 z-50 bg-[hsl(var(--shadow-color)/0.45)] backdrop-blur-[1px] data-[expanded]:animate-in data-[closed]:animate-out data-[closed]:fade-out-0 data-[expanded]:fade-in-0",
        props.class,
      )}
      {...rest}
    />
  );
};

type DialogContentProps<T extends ValidComponent = "div"> = DialogPrimitive.DialogContentProps<T> & {
  class?: string | undefined;
  style?: JSX.CSSProperties | string | undefined;
  /** CSS length controlling the dialog's max-height and min-height clamp (default `calc(100vh - 2rem)`). */
  maxHeight?: string | undefined;
  children?: JSX.Element;
};

const DialogContent = <T extends ValidComponent = "div">(props: PolymorphicProps<T, DialogContentProps<T>>) => {
  const [local, rest] = splitProps(props as DialogContentProps, [
    "class",
    "style",
    "maxHeight",
    "children",
    "ref",
    "onPointerDownOutside",
    "onInteractOutside",
  ]);
  const [hasBody, setHasBody] = createSignal(false);
  const [stableHeight, setStableHeight] = createSignal<number | null>(null);

  const regions = new Map<string, StabilityRegion>();
  let dialogEl: HTMLElement | undefined;
  let bodyEntry: BodyEntry | null = null;
  let rafId: number | undefined;
  let ro: ResizeObserver | undefined;

  const observeElements = () => {
    if (!ro) return;
    ro.disconnect();
    if (dialogEl) ro.observe(dialogEl);
    if (bodyEntry?.innerEl) ro.observe(bodyEntry.innerEl);
  };

  const recomputeNow = () => {
    if (!dialogEl || !dialogEl.isConnected || dialogEl.offsetWidth === 0) return;
    if (regions.size === 0) {
      setStableHeight(null);
      return;
    }

    const natural = measureNaturalElementHeight(dialogEl, bodyEntry);
    const snapshots: OptionHeightSnapshot[] = [];
    for (const region of regions.values()) {
      snapshots.push(region.getSnapshot());
    }

    const rawTarget = computeStableDialogTarget(natural, snapshots);
    const rawMax = parseFloat(getComputedStyle(dialogEl).maxHeight);
    const maxHeightPx = Number.isFinite(rawMax) && rawMax > 0 ? rawMax : null;
    setStableHeight(clampDialogMinHeight(rawTarget, maxHeightPx));
  };

  const scheduleRecompute = () => {
    if (rafId !== undefined) return;
    rafId = window.requestAnimationFrame(() => {
      rafId = undefined;
      recomputeNow();
    });
  };

  const stability: DialogStabilityContextValue = {
    registerRegion(region) {
      regions.set(region.id, region);
      recomputeNow();
      scheduleRecompute();
      return () => {
        regions.delete(region.id);
        scheduleRecompute();
      };
    },
    registerBody(bodyEl, innerEl) {
      const entry = { bodyEl, innerEl };
      bodyEntry = entry;
      setHasBody(true);
      observeElements();
      recomputeNow();
      scheduleRecompute();
      return () => {
        if (bodyEntry === entry) {
          bodyEntry = null;
          setHasBody(false);
          observeElements();
          scheduleRecompute();
        }
      };
    },
    notify(sync = false) {
      if (sync) {
        if (rafId !== undefined) {
          window.cancelAnimationFrame(rafId);
          rafId = undefined;
        }
        recomputeNow();
      } else {
        scheduleRecompute();
      }
    },
    resetBodyScroll() {
      if (bodyEntry?.bodyEl) {
        bodyEntry.bodyEl.scrollTop = 0;
      }
    },
  };

  onMount(() => {
    ro = new ResizeObserver(() => scheduleRecompute());
    observeElements();
    const onResize = () => scheduleRecompute();
    window.addEventListener("resize", onResize);
    recomputeNow();
    onCleanup(() => {
      window.removeEventListener("resize", onResize);
      ro?.disconnect();
      ro = undefined;
      if (rafId !== undefined) {
        window.cancelAnimationFrame(rafId);
        rafId = undefined;
      }
    });
  });

  const computedStyle = (): JSX.CSSProperties | string => {
    const maxH = local.maxHeight ?? "calc(100vh - 5rem)";
    const base: JSX.CSSProperties = { "--dialog-max-h": maxH };
    const h = stableHeight();
    if (h != null) {
      base["min-height"] = `min(${h}px, var(--dialog-max-h, calc(100vh - 5rem)))`;
    }
    return mergeStyle(base, local.style);
  };

  const isHeaderInteraction = (event: Event): boolean => {
    const orig = (event as CustomEvent<{ originalEvent?: Event }>).detail?.originalEvent ?? event;
    if ("clientY" in orig && typeof (orig as PointerEvent).clientY === "number" && (orig as PointerEvent).clientY < 48) {
      return true;
    }
    const target = orig.target as HTMLElement | null;
    return !!(target && typeof target.closest === "function" && target.closest("header[data-rundock-titlebar], header[data-tauri-drag-region]"));
  };

  return (
    <DialogPortal>
      <DialogOverlay />
      <DialogStabilityContext.Provider value={stability}>
        <DialogPrimitive.Content
          ref={(el: HTMLElement) => {
            dialogEl = el;
            assignRef(local.ref, el);
          }}
          style={computedStyle()}
          onPointerDownOutside={(e) => {
            if (isHeaderInteraction(e)) {
              e.preventDefault();
              return;
            }
            if (typeof local.onPointerDownOutside === "function") local.onPointerDownOutside(e);
          }}
          onInteractOutside={(e) => {
            if (isHeaderInteraction(e)) {
              e.preventDefault();
              return;
            }
            if (typeof local.onInteractOutside === "function") local.onInteractOutside(e);
          }}
          class={cn(
            "fixed left-1/2 top-[calc(50%+1.5rem)] z-50 flex max-h-[var(--dialog-max-h,calc(100vh-5rem))] w-[calc(100%-2rem)] max-w-lg -translate-x-1/2 -translate-y-1/2 flex-col gap-4 rounded-lg border bg-card p-6 shadow-lift transition-none duration-200 data-[expanded]:animate-in data-[closed]:animate-out data-[closed]:fade-out-0 data-[expanded]:fade-in-0 data-[closed]:zoom-out-95 data-[expanded]:zoom-in-95",
            hasBody() ? "overflow-hidden" : "overflow-y-auto",
            local.class,
          )}
          {...rest}
        >
          {local.children}
          <DialogPrimitive.CloseButton
            data-dialog-ignore-measure=""
            class="absolute right-3 top-3 inline-flex size-8 items-center justify-center rounded-md text-muted-foreground ring-offset-background transition-colors hover:bg-surface-2 hover:text-foreground focus:outline-none focus-visible:ring-2 focus-visible:ring-ring focus-visible:ring-offset-2"
          >
            <svg
              xmlns="http://www.w3.org/2000/svg"
              viewBox="0 0 24 24"
              fill="none"
              stroke="currentColor"
              stroke-width="2"
              stroke-linecap="round"
              stroke-linejoin="round"
              class="size-4"
              aria-hidden="true"
            >
              <path d="M18 6l-12 12" />
              <path d="M6 6l12 12" />
            </svg>
            <span class="sr-only">Close</span>
          </DialogPrimitive.CloseButton>
        </DialogPrimitive.Content>
      </DialogStabilityContext.Provider>
    </DialogPortal>
  );
};

interface DialogBodyProps extends ComponentProps<"div"> {
  innerClass?: string | undefined;
}

/**
 * Scrollable body region inside `DialogContent`. Keeps headers, option switchers,
 * and footers pinned while exposing an unstretched inner wrapper for exact height measurement.
 */
const DialogBody: Component<DialogBodyProps> = (props) => {
  const [local, rest] = splitProps(props, ["class", "innerClass", "children", "ref"]);
  const stability = useDialogStability();
  let bodyEl: HTMLDivElement | undefined;
  let innerEl: HTMLDivElement | undefined;

  onMount(() => {
    if (!stability || !bodyEl || !innerEl) return;
    const unregister = stability.registerBody(bodyEl, innerEl);
    onCleanup(unregister);
  });

  return (
    <div
      ref={(el) => {
        bodyEl = el;
        assignRef(local.ref, el);
      }}
      data-dialog-body=""
      class={cn("-mx-6 min-h-0 flex-1 overflow-y-auto px-6 py-0.5", local.class)}
      {...rest}
    >
      <div
        ref={(el) => {
          innerEl = el;
        }}
        data-dialog-body-inner=""
        class={cn("relative flex min-w-0 flex-col gap-4", local.innerClass)}
      >
        {local.children}
      </div>
    </div>
  );
};

interface StablePanelsContextValue {
  active: () => string;
  registerPanel: (key: string, el: HTMLElement) => () => void;
}

const StablePanelsContext = createContext<StablePanelsContextValue>();

/**
 * Coordinates mutually exclusive option panels inside a dialog so inactive panels
 * remain measurable at the dialog's live width without contributing to scroll height.
 */
const StableOptionPanels: Component<{
  active: string;
  scope?: string;
  vertical?: () => boolean;
  class?: string;
  children: JSX.Element;
}> = (props) => {
  const stability = useDialogStability();
  const regionId = createUniqueId();
  const panelEls = new Map<string, HTMLElement>();
  let ro: ResizeObserver | undefined;

  const panelCtx: StablePanelsContextValue = {
    active: () => props.active,
    registerPanel(key, el) {
      panelEls.set(key, el);
      ro?.observe(el);
      stability?.notify();
      return () => {
        if (panelEls.get(key) === el) {
          panelEls.delete(key);
          ro?.unobserve(el);
          stability?.notify();
        }
      };
    },
  };

  onMount(() => {
    if (!stability) return;
    ro = new ResizeObserver(() => stability.notify());
    for (const el of panelEls.values()) ro.observe(el);

    const unregister = stability.registerRegion({
      id: regionId,
      getSnapshot() {
        const heights: Record<string, number> = {};
        for (const [k, el] of panelEls.entries()) {
          heights[k] = outerBlockHeight(el);
        }
        return {
          scope: props.scope ?? regionId,
          activeKey: props.active,
          heights,
          vertical: props.vertical ? props.vertical() : true,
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
      () => props.active,
      () => {
        stability?.notify(true);
        stability?.resetBodyScroll();
      },
      { defer: true },
    ),
  );

  return (
    <StablePanelsContext.Provider value={panelCtx}>
      <div class={cn("relative min-w-0 w-full", props.class)}>{props.children}</div>
    </StablePanelsContext.Provider>
  );
};

/** One mutually exclusive option panel registered inside `StableOptionPanels`. */
const StableOptionPanel: Component<{
  value: string;
  class?: string;
  children?: JSX.Element;
}> = (props) => {
  const ctx = useContext(StablePanelsContext);
  let outerEl: HTMLDivElement | undefined;
  let innerEl: HTMLDivElement | undefined;

  const isActive = () => (ctx ? ctx.active() === props.value : true);

  createEffect(() => {
    if (outerEl) outerEl.inert = !isActive();
  });

  onMount(() => {
    if (!ctx || !innerEl) return;
    const unregister = ctx.registerPanel(props.value, innerEl);
    onCleanup(unregister);
  });

  return (
    <div
      ref={(el) => {
        outerEl = el;
      }}
      aria-hidden={isActive() ? undefined : "true"}
      class={
        isActive()
          ? "flow-root min-w-0 w-full"
          : "pointer-events-none invisible absolute inset-x-0 top-0 h-0 overflow-hidden"
      }
    >
      <div
        ref={(el) => {
          innerEl = el;
        }}
        data-stable-panel={props.value}
        class={cn("flow-root min-w-0 w-full", props.class)}
      >
        {props.children}
      </div>
    </div>
  );
};

/**
 * Reserves the height of the tallest variant across mutually exclusive text or chrome
 * elements (such as a per-tab dialog description) by stacking them in one CSS Grid cell.
 */
function StableHeightSlot<T>(props: {
  items: readonly T[];
  activeKey: string;
  keyOf: (item: T) => string;
  render: (item: T) => JSX.Element;
  class?: string;
}) {
  return (
    <span class={cn("grid", props.class)}>
      <For each={props.items}>
        {(item) => {
          const active = () => props.keyOf(item) === props.activeKey;
          return (
            <span
              aria-hidden={active() ? undefined : "true"}
              class={cn(
                "col-start-1 row-start-1",
                !active() && "pointer-events-none invisible select-none",
              )}
            >
              {props.render(item)}
            </span>
          );
        }}
      </For>
    </span>
  );
}

const DialogHeader: Component<ComponentProps<"div">> = (props) => {
  const [, rest] = splitProps(props, ["class"]);
  return <div class={cn("flex flex-col space-y-1.5 pr-8 text-left", props.class)} {...rest} />;
};

const DialogFooter: Component<ComponentProps<"div">> = (props) => {
  const [, rest] = splitProps(props, ["class"]);
  return <div class={cn("flex flex-col-reverse gap-2 sm:flex-row sm:justify-end", props.class)} {...rest} />;
};

type DialogTitleProps<T extends ValidComponent = "h2"> = DialogPrimitive.DialogTitleProps<T> & {
  class?: string | undefined;
};

const DialogTitle = <T extends ValidComponent = "h2">(props: PolymorphicProps<T, DialogTitleProps<T>>) => {
  const [, rest] = splitProps(props as DialogTitleProps, ["class"]);
  return <DialogPrimitive.Title class={cn("font-display text-lg font-semibold leading-none tracking-tight", props.class)} {...rest} />;
};

type DialogDescriptionProps<T extends ValidComponent = "p"> = DialogPrimitive.DialogDescriptionProps<T> & {
  class?: string | undefined;
};

const DialogDescription = <T extends ValidComponent = "p">(props: PolymorphicProps<T, DialogDescriptionProps<T>>) => {
  const [, rest] = splitProps(props as DialogDescriptionProps, ["class"]);
  return <DialogPrimitive.Description class={cn("text-sm text-muted-foreground", props.class)} {...rest} />;
};

export {
  Dialog,
  DialogTrigger,
  DialogContent,
  DialogBody,
  DialogHeader,
  DialogFooter,
  DialogTitle,
  DialogDescription,
  StableOptionPanels,
  StableOptionPanel,
  StableHeightSlot,
  useDialogStability,
};
