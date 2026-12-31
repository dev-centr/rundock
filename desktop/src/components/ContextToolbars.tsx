import { For, Show, createEffect, createMemo, createSignal, onCleanup } from "solid-js";
import { Badge } from "~/components/ui/badge";
import { Button } from "~/components/ui/button";
import {
  Dialog,
  DialogBody,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
  StableOptionPanel,
  StableOptionPanels,
} from "~/components/ui/dialog";
import { Tooltip, TooltipContent, TooltipTrigger } from "~/components/ui/tooltip";
import {
  Card,
  CardContext,
  ContextItem,
  DockerBrowseResult,
  dockerBrowse,
  openDockerDesktop,
  openInUniConfig,
  openPath,
  revealPath,
  uniconfigStatus,
} from "../api";
import { cn } from "~/lib/utils";

function EnvKindIcon(props: { kind: string; actionId?: string }) {
  const k = () => props.actionId || props.kind;
  return (
    <svg
      class="size-3.5 shrink-0 opacity-80"
      viewBox="0 0 16 16"
      fill="none"
      stroke="currentColor"
      stroke-width="1.5"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      <Show when={k() === "dotenv" || k() === "run-env"}>
        <circle cx="5.5" cy="8" r="2.75" />
        <path d="M8.25 8H14M11.5 8v2.2M13.5 8v1.6" />
      </Show>
      <Show when={k() === "venv"}>
        <path d="M8 2 2.5 5l5.5 3 5.5-3L8 2z" />
        <path d="M2.5 8l5.5 3 5.5-3" />
        <path d="M2.5 11l5.5 3 5.5-3" />
      </Show>
      <Show when={k() === "container" || k() === "docker-browse"}>
        <rect x="2" y="6.5" width="12" height="6" rx="1.5" />
        <path d="M4.5 6.5V4h2.5v2.5M8.5 6.5V4H11v2.5M5 9.5h.01M8 9.5h.01M11 9.5h.01" />
      </Show>
      <Show when={k() === "runtime-pin" || k() === "dev-shell" || k() === "platform-env"}>
        <path d="M3 4.5 6.5 8 3 11.5M8 11.5h5" />
      </Show>
      <Show when={k() === "settings"}>
        <path d="M4 2.5h5.5L13 6v7.5a1 1 0 0 1-1 1H4a1 1 0 0 1-1-1v-10a1 1 0 0 1 1-1z" />
        <path d="M9.5 2.5V6H13M5.5 9h5M5.5 11.5h3.5" />
      </Show>
    </svg>
  );
}

function itemTooltip(item: ContextItem, hasUniConfig: boolean): string {
  const lines: string[] = [];
  lines.push(item.title || item.label);
  if (item.detail) lines.push(item.detail);
  if (item.path) lines.push(item.path);
  if (item.schemaId) lines.push(`Schema: ${item.schemaId}`);
  if (item.reason) lines.push(item.reason);
  if (item.path) {
    lines.push(
      hasUniConfig && item.uniConfigCompatible
        ? "Click to open · Right-click for UniConfig or folder"
        : "Click to open · Right-click for folder or copy path",
    );
  }
  return lines.join("\n");
}

interface MenuState {
  x: number;
  y: number;
  item: ContextItem;
}

/** Level 2 (Environment) and Level 3 (Settings) context toolbars for a card Details page. */
export default function ContextToolbars(props: {
  card: Card;
  context: CardContext | null;
  loading?: boolean;
  onError: (m: string) => void;
}) {
  const [hasUniConfig, setHasUniConfig] = createSignal(false);
  const [menu, setMenu] = createSignal<MenuState | null>(null);
  const [dockerOpen, setDockerOpen] = createSignal(false);
  const [dockerLoading, setDockerLoading] = createSignal(false);
  const [dockerData, setDockerData] = createSignal<DockerBrowseResult | null>(null);
  const [dockerShowAll, setDockerShowAll] = createSignal(false);
  const [envOpen, setEnvOpen] = createSignal(false);
  const [revealedKeys, setRevealedKeys] = createSignal<Record<string, boolean>>({});

  createEffect(() => {
    void uniconfigStatus()
      .then((s) => setHasUniConfig(s.installed))
      .catch(() => setHasUniConfig(false));
  });

  createEffect(() => {
    if (!menu()) return;
    const close = () => setMenu(null);
    const onKey = (e: KeyboardEvent) => {
      if (e.key === "Escape") setMenu(null);
    };
    window.addEventListener("click", close);
    window.addEventListener("keydown", onKey);
    onCleanup(() => {
      window.removeEventListener("click", close);
      window.removeEventListener("keydown", onKey);
    });
  });

  const envItems = () => props.context?.environment ?? [];
  const settingItems = () => props.context?.settings ?? [];
  const activeStacks = () => props.context?.activeStacks ?? [];

  const loadDocker = async () => {
    setDockerLoading(true);
    try {
      const target = props.context?.targetDir || props.card.cwd || "";
      const wt = props.card.worktree?.path || "";
      const res = await dockerBrowse(target, wt);
      setDockerData(res);
    } catch (e) {
      props.onError(String(e));
    } finally {
      setDockerLoading(false);
    }
  };

  const openItem = (item: ContextItem) => {
    if (item.actionId === "docker-browse") {
      setDockerOpen(true);
      void loadDocker();
      return;
    }
    if (item.actionId === "run-env") {
      setRevealedKeys({});
      setEnvOpen(true);
      return;
    }
    if (item.path) {
      void openPath(item.path).catch((e) => props.onError(String(e)));
    }
  };

  const openContextMenu = (e: MouseEvent, item: ContextItem) => {
    if (!item.path) return;
    e.preventDefault();
    setMenu({ x: e.clientX, y: e.clientY, item });
  };

  const visibleContainers = createMemo(() => {
    const all = dockerData()?.containers ?? [];
    if (dockerShowAll()) return all;
    const matching = all.filter((c) => c.matchesCard);
    return matching.length > 0 ? matching : all;
  });

  const matchingContainers = createMemo(
    () => (dockerData()?.containers ?? []).filter((c) => c.matchesCard),
  );

  const matchingContainerCount = createMemo(() => matchingContainers().length);

  const renderContainerList = (containers: DockerBrowseResult["containers"]) => (
    <div class="max-h-[320px] space-y-2 overflow-auto pr-1">
      <For each={containers}>
        {(ct) => (
          <div class="rounded-md border border-border-subtle bg-surface-0 px-3 py-2 text-sm">
            <div class="flex flex-wrap items-center justify-between gap-2">
              <div class="flex min-w-0 items-center gap-2">
                <span class="truncate font-mono text-xs font-semibold">{ct.names || ct.id}</span>
                <Show when={ct.matchesCard}>
                  <Badge round variant="outline" class="text-[10px]">
                    project
                  </Badge>
                </Show>
              </div>
              <Badge round variant={ct.state === "running" ? "running" : "stopped"}>
                {ct.state || "unknown"}
              </Badge>
            </div>
            <div class="mt-1 truncate font-mono text-xs text-muted-foreground">
              {ct.image} · {ct.status}
            </div>
            <Show when={ct.ports}>
              <div class="mt-0.5 truncate font-mono text-[11px] text-muted-foreground">{ct.ports}</div>
            </Show>
          </div>
        )}
      </For>
    </div>
  );

  const envEntries = createMemo(() =>
    Object.entries(props.card.env ?? {}).sort(([a], [b]) => a.localeCompare(b)),
  );

  const isInitialLoading = () => !!props.loading && props.context === null;

  return (
    <>
      <div
        role="toolbar"
        aria-label="Environment"
        class="flex min-h-[46px] flex-wrap items-center gap-1.5 rounded-lg border border-toolbar-2-border bg-toolbar-2 px-2.5 py-2 shadow-tile"
      >
        <span class="mr-1 inline-flex items-center gap-1.5 text-[11px] font-semibold uppercase tracking-wider text-toolbar-2-accent">
          Environment
        </span>
        <Show
          when={!isInitialLoading()}
          fallback={
            <span class="inline-flex items-center gap-2 text-xs text-muted-foreground" role="status" aria-live="polite">
              <span class="inline-block size-3 animate-spin rounded-full border-2 border-toolbar-2-accent/30 border-t-toolbar-2-accent" aria-hidden="true" />
              <span>Detecting environment…</span>
            </span>
          }
        >
          <Show
            when={envItems().length > 0}
            fallback={<span class="text-xs text-muted-foreground">None detected</span>}
          >
            <For each={envItems()}>
              {(item) => (
                <Tooltip>
                  <TooltipTrigger
                    as={Button}
                    size="xs"
                    variant="outline"
                    class={cn(
                      "h-7 border-toolbar-2-border/90 bg-surface-1/85 font-mono text-xs hover:bg-surface-1",
                      !item.activeForRun && "opacity-75 hover:opacity-100",
                      item.actionId === "docker-browse" && "font-sans font-medium",
                      item.actionId === "run-env" && "font-sans font-medium",
                    )}
                    onClick={() => openItem(item)}
                    onContextMenu={(e: MouseEvent) => openContextMenu(e, item)}
                  >
                    <EnvKindIcon kind={item.kind} actionId={item.actionId} />
                    <span>{item.label}</span>
                    <Show when={item.detail && (item.kind === "venv" || item.kind === "runtime-pin")}>
                      <span class="rounded bg-toolbar-2 px-1 py-0.2 text-[10px] font-sans text-muted-foreground">
                        {item.detail}
                      </span>
                    </Show>
                  </TooltipTrigger>
                  <TooltipContent class="max-w-sm whitespace-pre-line font-sans text-xs">
                    {itemTooltip(item, hasUniConfig())}
                  </TooltipContent>
                </Tooltip>
              )}
            </For>
          </Show>
        </Show>
      </div>

      <div
        role="toolbar"
        aria-label="Settings"
        class="flex min-h-[46px] flex-wrap items-center gap-1.5 rounded-lg border border-toolbar-3-border bg-toolbar-3 px-2.5 py-2 shadow-tile"
      >
        <span class="mr-1 inline-flex items-center gap-1.5 text-[11px] font-semibold uppercase tracking-wider text-toolbar-3-accent">
          Settings
        </span>
        <Show
          when={!isInitialLoading()}
          fallback={
            <span class="inline-flex items-center gap-2 text-xs text-muted-foreground" role="status" aria-live="polite">
              <span class="inline-block size-3 animate-spin rounded-full border-2 border-toolbar-3-accent/30 border-t-toolbar-3-accent" aria-hidden="true" />
              <span>Detecting settings…</span>
            </span>
          }
        >
          <Show
            when={settingItems().length > 0}
            fallback={<span class="text-xs text-muted-foreground">None detected</span>}
          >
            <For each={settingItems()}>
              {(item) => (
                <Tooltip>
                  <TooltipTrigger
                    as={Button}
                    size="xs"
                    variant="outline"
                    class={cn(
                      "h-7 border-toolbar-3-border/90 bg-surface-1/85 font-mono text-xs hover:bg-surface-1",
                      !item.activeForRun && "opacity-80 hover:opacity-100",
                    )}
                    onClick={() => openItem(item)}
                    onContextMenu={(e: MouseEvent) => openContextMenu(e, item)}
                  >
                    <EnvKindIcon kind="settings" />
                    <span>{item.label}</span>
                  </TooltipTrigger>
                  <TooltipContent class="max-w-sm whitespace-pre-line font-sans text-xs">
                    {itemTooltip(item, hasUniConfig())}
                  </TooltipContent>
                </Tooltip>
              )}
            </For>
          </Show>
          <Show when={activeStacks().length > 0}>
            <span class="flex-1" />
            <Tooltip>
              <TooltipTrigger as="div" class="flex flex-wrap items-center gap-1">
                <For each={activeStacks().slice(0, 4)}>
                  {(stack) => (
                    <Badge round variant="subtle" class="border-toolbar-3-border/80 bg-surface-1/60 text-[10px] font-medium text-muted-foreground">
                      {stack}
                    </Badge>
                  )}
                </For>
              </TooltipTrigger>
              <TooltipContent>Detected project profiles for this run</TooltipContent>
            </Tooltip>
          </Show>
        </Show>
      </div>

      <Show when={menu()}>
        {(m) => (
          <div
            role="menu"
            class="fixed z-50 min-w-[180px] rounded-md border border-border-subtle bg-popover p-1 text-sm text-popover-foreground shadow-lift"
            style={{ left: `${Math.min(m().x, window.innerWidth - 200)}px`, top: `${Math.min(m().y, window.innerHeight - 160)}px` }}
            onClick={(e) => e.stopPropagation()}
          >
            <button
              type="button"
              role="menuitem"
              class="flex w-full items-center rounded px-2.5 py-1.5 text-left text-xs hover:bg-surface-2"
              onClick={() => {
                const p = m().item.path!;
                setMenu(null);
                void openPath(p).catch((e) => props.onError(String(e)));
              }}
            >
              {m().item.isDirectory ? "Open folder" : "Open file"}
            </button>
            <Show when={hasUniConfig() && m().item.uniConfigCompatible && !m().item.isDirectory}>
              <button
                type="button"
                role="menuitem"
                class="flex w-full items-center rounded px-2.5 py-1.5 text-left text-xs hover:bg-surface-2"
                onClick={() => {
                  const p = m().item.path!;
                  setMenu(null);
                  void openInUniConfig(p).catch((e) => props.onError(String(e)));
                }}
              >
                Open in UniConfig
              </button>
            </Show>
            <button
              type="button"
              role="menuitem"
              class="flex w-full items-center rounded px-2.5 py-1.5 text-left text-xs hover:bg-surface-2"
              onClick={() => {
                const p = m().item.path!;
                setMenu(null);
                void revealPath(p).catch((e) => props.onError(String(e)));
              }}
            >
              Show in folder
            </button>
            <button
              type="button"
              role="menuitem"
              class="flex w-full items-center rounded px-2.5 py-1.5 text-left text-xs hover:bg-surface-2"
              onClick={() => {
                const p = m().item.path!;
                setMenu(null);
                void navigator.clipboard.writeText(p).catch((e) => props.onError(String(e)));
              }}
            >
              Copy path
            </button>
          </div>
        )}
      </Show>

      <Dialog open={dockerOpen()} onOpenChange={setDockerOpen}>
        <DialogContent class="max-w-2xl">
          <DialogHeader class="shrink-0">
            <DialogTitle>Docker containers</DialogTitle>
            <DialogDescription>
              Local containers detected for <strong class="text-foreground">{props.card.project}</strong>.
            </DialogDescription>
          </DialogHeader>
          <DialogBody>
            <Show
              when={!dockerLoading()}
              fallback={<p class="py-4 text-sm text-muted-foreground">Checking local Docker containers…</p>}
            >
              <Show when={dockerData()}>
                {(data) => (
                  <Show
                    when={data().running}
                    fallback={
                      <div class="rounded-md border border-border-subtle bg-surface-2/60 p-4 text-sm">
                        <p class="font-medium text-foreground">
                          {data().installed ? "Docker daemon is not running" : "Docker CLI not found"}
                        </p>
                        <Show when={data().error}>
                          <p class="mt-1 font-mono text-xs text-muted-foreground">{data().error}</p>
                        </Show>
                      </div>
                    }
                  >
                    <div class="flex items-center justify-between gap-2 text-xs text-muted-foreground">
                      <span>
                        {matchingContainerCount() > 0
                          ? `${matchingContainerCount()} container${matchingContainerCount() === 1 ? "" : "s"} matched this project (${data().containers.length} total)`
                          : `${data().containers.length} local container${data().containers.length === 1 ? "" : "s"}`}
                      </span>
                      <Show when={matchingContainerCount() > 0 && data().containers.length > matchingContainerCount()}>
                        <Button variant="link" size="xs" onClick={() => setDockerShowAll((v) => !v)}>
                          {dockerShowAll() ? "Show project only" : "Show all containers"}
                        </Button>
                      </Show>
                    </div>
                    <Show
                      when={visibleContainers().length > 0}
                      fallback={<p class="py-3 text-sm text-muted-foreground">No Docker containers found.</p>}
                    >
                      <Show
                        when={matchingContainerCount() > 0 && data().containers.length > matchingContainerCount()}
                        fallback={renderContainerList(visibleContainers())}
                      >
                        <StableOptionPanels scope="docker-filter" active={dockerShowAll() ? "all" : "project"}>
                          <StableOptionPanel value="project">{renderContainerList(matchingContainers())}</StableOptionPanel>
                          <StableOptionPanel value="all">{renderContainerList(data().containers)}</StableOptionPanel>
                        </StableOptionPanels>
                      </Show>
                    </Show>
                  </Show>
                )}
              </Show>
            </Show>
          </DialogBody>
          <DialogFooter class="shrink-0">
            <Button variant="outline" disabled={dockerLoading()} onClick={() => void loadDocker()}>
              Refresh
            </Button>
            <Show when={dockerData()?.desktopInstalled}>
              <Button
                variant="outline"
                onClick={() => void openDockerDesktop().catch((e) => props.onError(String(e)))}
              >
                Open Docker Desktop
              </Button>
            </Show>
            <Button onClick={() => setDockerOpen(false)}>Close</Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>

      <Dialog open={envOpen()} onOpenChange={setEnvOpen}>
        <DialogContent class="max-w-xl">
          <DialogHeader>
            <DialogTitle>Card environment overrides</DialogTitle>
            <DialogDescription>
              Variables explicitly configured on <strong class="text-foreground">{props.card.key}</strong>. Values are masked until revealed.
            </DialogDescription>
          </DialogHeader>
          <Show
            when={envEntries().length > 0}
            fallback={<p class="text-sm text-muted-foreground">No explicit environment overrides on this card.</p>}
          >
            <div class="max-h-[320px] space-y-1.5 overflow-auto pr-1">
              <For each={envEntries()}>
                {([k, v]) => {
                  const shown = () => !!revealedKeys()[k];
                  return (
                    <div class="flex items-center justify-between gap-2 rounded-md border border-border-subtle bg-surface-0 px-3 py-1.5 font-mono text-xs">
                      <span class="shrink-0 font-semibold text-foreground">{k}</span>
                      <span class="min-w-0 flex-1 truncate text-right text-muted-foreground">
                        {shown() ? v : "••••••••"}
                      </span>
                      <Button
                        variant="link"
                        size="xs"
                        class="font-sans"
                        onClick={() => setRevealedKeys((prev) => ({ ...prev, [k]: !prev[k] }))}
                      >
                        {shown() ? "Hide" : "Show"}
                      </Button>
                    </div>
                  );
                }}
              </For>
            </div>
          </Show>
          <DialogFooter>
            <Button onClick={() => setEnvOpen(false)}>Close</Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>
    </>
  );
}
