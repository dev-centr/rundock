import { For, Match, Show, Switch, createEffect, createMemo, createSignal, onCleanup, onMount } from "solid-js";
import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import { Button } from "~/components/ui/button";
import { Dialog, DialogContent, DialogDescription, DialogFooter, DialogHeader, DialogTitle } from "~/components/ui/dialog";
import { TextField, TextFieldInput, TextFieldLabel } from "~/components/ui/text-field";
import { cn } from "~/lib/utils";
import { Card, UpdateStatus, applyUpdate, cardSubtitle, checkForUpdate, destroyCard, isDockLive, openUrl, showToastNotice } from "./api";
import {
  acknowledgeCardGlow,
  bootScanning,
  cards,
  conn,
  connect,
  glassStyle,
  glowingCards,
  initialLoaded,
  lastError,
  markCardGlow,
  noticeGlow,
  notifyToast,
  queueRefresh,
  refresh,
  retainArchived,
  retainStopped,
  startLive,
  updateRetentionSettings,
} from "./store";
import CardTile from "./components/CardTile";
import Details from "./components/Details";
import DiscoveryDialog from "./components/DiscoveryDialog";
import DockModal from "./components/DockModal";
import AgentSetupModal from "./components/AgentSetupModal";
import EngineStatusPage from "./components/EngineStatus";
import ListenMiniBar from "./components/ListenMiniBar";
import SettingsPage from "./components/SettingsPage";
import ThemePage from "./components/ThemePage";
import ThemeToggle from "./components/ThemeToggle";
import { RundockMark } from "./components/Icons";
import ActionButton from "./components/ActionButton";
import KeyComboView from "./components/KeyCombo";
import { ariaKeyshortcuts, captureShortcutEvent, eventMatches, keycapRowWidth, shortcuts } from "./lib/shortcuts";
import { allKeysSelected, pruneSelected, selectAllKeys, selectedLiveCount, toggleKey } from "./lib/archive-selection";
import { showArchivedSection, showStoppedSection } from "./lib/retention";
import {
  UPDATE_POLL_INTERVAL_MS,
  UPDATE_REVEAL_COOLDOWN_MS,
  UPDATE_TOAST_TARGET,
  buildUpdateToastPayload,
  shouldNotifyUpdateToast,
  shouldRunUpdateCheck,
} from "./lib/update-check";
import { initZoom, resetZoom, zoomIn, zoomOut } from "./lib/zoom";
import FrameGlassBar from "./components/FrameGlassBar";
import WindowControls from "./components/WindowControls";

type PageView =
  | { kind: "home" }
  | { kind: "card"; key: string }
  | { kind: "engine" }
  | { kind: "settings" }
  | { kind: "themes" };

/** Fixed columns. A growing `1fr` track shrinks every card when the next column fits. */
const cardGrid = "grid grid-cols-[repeat(auto-fill,340px)] justify-start gap-3.5";

function BackIcon() {
  return (
    <svg viewBox="0 0 24 24" class="size-4" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
      <path d="M15 18l-6-6 6-6" />
    </svg>
  );
}

function focusFind() {
  const el = document.getElementById("rundock-find");
  const input = el instanceof HTMLInputElement ? el : el?.querySelector("input");
  if (input instanceof HTMLInputElement) {
    input.focus();
    input.select();
  }
}

function SectionHead(props: { title: string; count: number; note?: string }) {
  return (
    <div class="mb-3 flex flex-wrap items-baseline gap-x-2.5 gap-y-1">
      <h2 class="text-xs font-semibold uppercase tracking-wider text-muted-foreground">{props.title}</h2>
      <span class="rounded-full border border-border-subtle bg-surface-2 px-2 text-xs text-muted-foreground">{props.count}</span>
      <Show when={props.note}>
        <span class="text-xs text-muted-foreground">{props.note}</span>
      </Show>
    </div>
  );
}

function SectionSelectBar(props: {
  active: boolean;
  selectedCount: number;
  allSelected: boolean;
  deleting: boolean;
  testid: string;
  onEnter: () => void;
  onToggleAll: () => void;
  onDelete: () => void;
  onDone: () => void;
}) {
  return (
    <div class="ml-auto flex flex-wrap items-center gap-1.5">
      <Show
        when={props.active}
        fallback={
          <Button size="xs" variant="outline" data-testid={`${props.testid}-select`} onClick={props.onEnter}>
            Select
          </Button>
        }
      >
        <span class="px-1 text-xs tabular-nums text-muted-foreground" data-testid={`${props.testid}-selected-count`}>
          {props.selectedCount} selected
        </span>
        <Button size="xs" variant="outline" data-testid={`${props.testid}-select-all`} onClick={props.onToggleAll}>
          {props.allSelected ? "Deselect all" : "Select all"}
        </Button>
        <Button
          size="xs"
          variant="delete"
          data-testid={`${props.testid}-delete-selected`}
          disabled={!props.selectedCount || props.deleting}
          onClick={props.onDelete}
        >
          Delete
        </Button>
        <Button size="xs" variant="quiet" data-testid={`${props.testid}-select-done`} onClick={props.onDone}>
          Done
        </Button>
      </Show>
    </div>
  );
}

export default function App() {
  const [view, setView] = createSignal<PageView>({ kind: "home" });
  /** Child page to return to with Forward. Back goes up; this is not a visit history. */
  const [forwardPage, setForwardPage] = createSignal<PageView | null>(null);
  const [query, setQuery] = createSignal("");
  const [showArchived, setShowArchived] = createSignal(false);
  const [justEnabledStopped, setJustEnabledStopped] = createSignal(false);
  const [justEnabledArchived, setJustEnabledArchived] = createSignal(false);
  const [retentionBusy, setRetentionBusy] = createSignal(false);
  const [selectScope, setSelectScope] = createSignal<"stopped" | "archived" | null>(null);
  const [selectedKeys, setSelectedKeys] = createSignal<ReadonlySet<string>>(new Set());
  const [bulkDeleteOpen, setBulkDeleteOpen] = createSignal(false);
  const [dockOpen, setDockOpen] = createSignal(false);
  const [agentSetupOpen, setAgentSetupOpen] = createSignal(false);
  const [deleteTarget, setDeleteTarget] = createSignal<Card | null>(null);
  const [deleting, setDeleting] = createSignal(false);
  const [toast, setToast] = createSignal<string | null>(null);
  const [updateNotice, setUpdateNotice] = createSignal<UpdateStatus | null>(null);
  const [updating, setUpdating] = createSignal(false);
  const [mainWidth, setMainWidth] = createSignal(1200);
  const [homeScrolled, setHomeScrolled] = createSignal(false);
  let mainEl: HTMLElement | undefined;
  let toastTimer: number | undefined;

  const showError = (m: string) => {
    setToast(m);
    window.clearTimeout(toastTimer);
    toastTimer = window.setTimeout(() => setToast(null), 7000);
  };

  let lastUpdateCheckAt = 0;
  let updateCheckInFlight = false;
  let lastNotifiedUpdateVersion: string | null = null;

  const runUpdateCheck = async (force: boolean) => {
    if (updateCheckInFlight) return;
    if (!force && !shouldRunUpdateCheck(lastUpdateCheckAt, Date.now(), UPDATE_REVEAL_COOLDOWN_MS)) return;
    updateCheckInFlight = true;
    try {
      const snap = await invoke<{ autoCheckEnabled?: boolean }>("app_essentials_get_snapshot").catch(() => null);
      if (snap && snap.autoCheckEnabled === false) return;
      lastUpdateCheckAt = Date.now();
      const status = await checkForUpdate();
      setUpdateNotice(status);
      void invoke("app_essentials_check_for_updates").catch(() => {});
      if (shouldNotifyUpdateToast(status, lastNotifiedUpdateVersion)) {
        lastNotifiedUpdateVersion = status.latestVersion ?? null;
        if (notifyToast()) {
          void showToastNotice(buildUpdateToastPayload(status)).catch(() => {});
        }
      }
    } catch {
      // Keep quiet on transient network failures during background checks.
    } finally {
      updateCheckInFlight = false;
    }
  };

  onMount(() => {
    initZoom();
    void startLive();
    void runUpdateCheck(true);
    const updatePollTimer = window.setInterval(() => {
      void runUpdateCheck(false);
    }, UPDATE_POLL_INTERVAL_MS);
    // Reveal the native window only after the first themed frame has painted.
    const revealRaf1 = window.requestAnimationFrame(() => {
      window.requestAnimationFrame(() => {
        if ("__TAURI_INTERNALS__" in window) {
          void invoke("show_main_ready").catch(() => {});
        }
      });
    });
    const onKey = (e: KeyboardEvent) => {
      const captured = captureShortcutEvent(e);
      if (captured !== "none") {
        e.preventDefault();
        e.stopPropagation();
        return;
      }
      if ((e.ctrlKey || e.metaKey) && !e.altKey) {
        if (e.key === "=" || e.key === "+" || e.code === "Equal" || e.code === "NumpadAdd") {
          e.preventDefault();
          e.stopPropagation();
          zoomIn();
          return;
        }
        if (e.key === "-" || e.key === "_" || e.code === "Minus" || e.code === "NumpadSubtract") {
          e.preventDefault();
          e.stopPropagation();
          zoomOut();
          return;
        }
        if (e.key === "0" || e.code === "Digit0" || e.code === "Numpad0") {
          e.preventDefault();
          e.stopPropagation();
          resetZoom();
          return;
        }
      }
      const map = shortcuts();
      if (eventMatches(e, map.find)) {
        e.preventDefault();
        e.stopPropagation();
        focusFind();
        return;
      }
      if (e.key === "Escape" && selectScope() && !bulkDeleteOpen() && deleteTarget() === null) {
        e.preventDefault();
        exitSelect();
        return;
      }
      if (eventMatches(e, map.back)) {
        e.preventDefault();
        goUp();
      } else if (eventMatches(e, map.forward)) {
        e.preventDefault();
        goForward();
      }
    };
    window.addEventListener("keydown", onKey, true);
    const scrollToCard = (cardKey: string) => {
      if (!cardKey) return;
      setView({ kind: "home" });
      if (query().trim() && !filtered().some((c) => c.key === cardKey)) {
        setQuery("");
      }
      const target = cards().find((c) => c.key === cardKey);
      if (target?.archived) setShowArchived(true);
      markCardGlow(cardKey);
      window.setTimeout(() => {
        const el = document.querySelector(`[data-card-key="${CSS.escape(cardKey)}"]`);
        el?.scrollIntoView({ behavior: "smooth", block: "center" });
      }, 60);
    };
    const onWinFocus = () => {
      const hovered = document.querySelector("[data-card-key]:hover");
      const key = hovered?.getAttribute("data-card-key");
      if (key && glowingCards()[key] === "active") {
        acknowledgeCardGlow(key);
      }
      void runUpdateCheck(false);
    };
    window.addEventListener("focus", onWinFocus);
    let mainRo: ResizeObserver | undefined;
    if (mainEl) {
      setMainWidth(mainEl.clientWidth || 1200);
      mainRo = new ResizeObserver((entries) => {
        const w = entries[0]?.contentRect.width;
        if (w && w > 0) setMainWidth(w);
      });
      mainRo.observe(mainEl);
    }
    let unlistenFocus: (() => void) | undefined;
    void listen<{ cardKey?: string }>("rundock://focus-card", (ev) => {
      const key = ev.payload?.cardKey;
      if (key === UPDATE_TOAST_TARGET) {
        setView({ kind: "home" });
        queueMicrotask(() => mainEl?.scrollTo({ top: 0, behavior: "smooth" }));
        return;
      }
      if (key) scrollToCard(key);
    })
      .then((fn) => {
        unlistenFocus = fn;
      })
      .catch(() => {});
    let unlistenRevealed: (() => void) | undefined;
    void listen("rundock://revealed", () => {
      void runUpdateCheck(false);
    })
      .then((fn) => {
        unlistenRevealed = fn;
      })
      .catch(() => {});
    onCleanup(() => {
      window.cancelAnimationFrame(revealRaf1);
      window.clearInterval(updatePollTimer);
      window.removeEventListener("keydown", onKey, true);
      window.removeEventListener("focus", onWinFocus);
      mainRo?.disconnect();
      unlistenFocus?.();
      unlistenRevealed?.();
    });
  });

  const confirmDeleteCard = async () => {
    const target = deleteTarget();
    if (!target) return;
    setDeleting(true);
    try {
      await destroyCard(target);
      setDeleteTarget(null);
      const curView = view();
      if (curView.kind === "card" && curView.key === target.key) {
        goUp();
      }
      queueRefresh(30);
    } catch (e) {
      showError(String(e));
    } finally {
      setDeleting(false);
    }
  };

  const confirmBulkDelete = async () => {
    const scope = selectScope();
    const targets = cards().filter((c) => {
      if (!selectedKeys().has(c.key)) return false;
      if (scope === "archived") return !!c.archived;
      if (scope === "stopped") return !c.archived && !isDockLive(c);
      return false;
    });
    if (!targets.length) {
      setBulkDeleteOpen(false);
      return;
    }
    setDeleting(true);
    const failed: string[] = [];
    const noun = scope === "stopped" ? "stopped" : "archived";
    try {
      for (const target of targets) {
        try {
          await destroyCard(target);
        } catch (e) {
          failed.push(`${target.key}: ${e}`);
        }
      }
      setBulkDeleteOpen(false);
      setSelectedKeys(new Set<string>());
      queueRefresh(30);
      if (failed.length) showError(`Could not delete ${failed.length} ${noun} card${failed.length === 1 ? "" : "s"}.\n${failed.join("\n")}`);
      else exitSelect();
    } finally {
      setDeleting(false);
    }
  };

  const installUpdate = async () => {
    setUpdating(true);
    try {
      await applyUpdate();
    } catch (e) {
      setUpdating(false);
      showError(String(e));
    }
  };

  const filtered = createMemo(() => {
    const q = query().trim().toLowerCase();
    const list = [...cards()].sort((a, b) => (a.groupId || a.project).localeCompare(b.groupId || b.project) || a.num - b.num);
    if (!q) return list;
    return list.filter((c) =>
      [c.key, c.id, c.url, c.kind, c.status, c.worktree?.branch, c.cwd].some((v) => v && String(v).toLowerCase().includes(q)),
    );
  });
  const active = () => filtered().filter((c) => !c.archived && isDockLive(c));
  const stopped = () => filtered().filter((c) => !c.archived && !isDockLive(c));
  const archived = () => filtered().filter((c) => !!c.archived);
  const archivedVisible = () => showArchived() || (query().trim().length > 0 && archived().length > 0);
  const archivedKeys = () => archived().map((c) => c.key);
  const stoppedKeys = () => stopped().map((c) => c.key);
  const liveArchivedKeys = () => cards().filter((c) => !!c.archived).map((c) => c.key);
  const liveStoppedKeys = () => cards().filter((c) => !c.archived && !isDockLive(c)).map((c) => c.key);
  const scopedLiveKeys = () => (selectScope() === "stopped" ? liveStoppedKeys() : liveArchivedKeys());
  const scopedVisibleKeys = () => (selectScope() === "stopped" ? stoppedKeys() : archivedKeys());
  const selectedCount = () => selectedLiveCount(selectedKeys(), scopedLiveKeys());
  const allVisibleSelected = () => allKeysSelected(scopedVisibleKeys(), selectedKeys());
  const selectingStopped = () => selectScope() === "stopped";
  const selectingArchived = () => selectScope() === "archived";

  const exitSelect = () => {
    setSelectScope(null);
    setSelectedKeys(new Set<string>());
    setBulkDeleteOpen(false);
  };
  const enterSelect = (scope: "stopped" | "archived") => {
    if (scope === "archived") setShowArchived(true);
    setSelectedKeys(new Set<string>());
    setSelectScope(scope);
  };
  const toggleSelectedCard = (c: Card) => {
    setSelectedKeys((prev) => toggleKey(prev, c.key));
  };
  const toggleSelectAllVisible = () => {
    if (allVisibleSelected()) setSelectedKeys(new Set<string>());
    else setSelectedKeys(selectAllKeys(scopedVisibleKeys()));
  };

  createEffect(() => {
    const scope = selectScope();
    if (!scope) return;
    const live = scope === "stopped" ? liveStoppedKeys() : liveArchivedKeys();
    setSelectedKeys((prev) => {
      const next = pruneSelected(prev, live);
      return next.size === prev.size ? prev : next;
    });
    if (view().kind !== "home" || live.length === 0 || (scope === "archived" && !archivedVisible())) {
      exitSelect();
    }
  });
  const homeGroupWidth = createMemo(() => {
    const colW = 340;
    const gap = 14;
    const padX = mainWidth() >= 640 ? 48 : 32;
    const inner = Math.max(colW, mainWidth() - padX);
    const maxPossible = Math.max(1, Math.floor((inner + gap) / (colW + gap)));
    const maxSectionCards = Math.max(active().length, stopped().length, archivedVisible() ? archived().length : 0, 1);
    const cols = Math.min(maxPossible, maxSectionCards);
    return cols * colW + (cols - 1) * gap;
  });

  const currentCard = createMemo(() => {
    const v = view();
    if (v.kind !== "card") return null;
    return cards().find((c) => c.key === v.key) ?? null;
  });

  const goUp = () => {
    const current = view();
    if (current.kind === "home") return;
    setForwardPage(current);
    setView({ kind: "home" });
    setHomeScrolled(false);
  };
  const goForward = () => {
    const next = forwardPage();
    if (!next || view().kind !== "home") return;
    setForwardPage(null);
    setView(next);
    setHomeScrolled(false);
  };
  const openChild = (next: PageView) => {
    setForwardPage(null);
    setView(next);
    setHomeScrolled(false);
  };
  const selectCard = (c: Card) => openChild({ kind: "card", key: c.key });
  const openEngineStatus = () => openChild({ kind: "engine" });
  const openSettings = () => openChild({ kind: "settings" });
  const openThemes = () => openChild({ kind: "themes" });

  const stoppedVisible = () =>
    showStoppedSection({
      retainStopped: retainStopped(),
      stoppedCount: stopped().length,
      hasQuery: query().trim().length > 0,
      justEnabled: justEnabledStopped(),
      ready: initialLoaded() && !bootScanning(),
    });
  const archivedSectionVisible = () =>
    showArchivedSection({
      retainArchived: retainArchived(),
      archivedCount: archived().length,
      showArchived: showArchived(),
      hasQuery: query().trim().length > 0,
      justEnabled: justEnabledArchived(),
      ready: initialLoaded() && !bootScanning(),
    });

  createEffect(() => {
    if (!retainStopped()) setJustEnabledStopped(false);
    if (!retainArchived()) setJustEnabledArchived(false);
  });

  const enableStoppedHistory = async () => {
    setRetentionBusy(true);
    try {
      await updateRetentionSettings({ retainStopped: true });
      setJustEnabledStopped(true);
    } catch (e) {
      showError(String(e));
    } finally {
      setRetentionBusy(false);
    }
  };

  const enableArchiveHistory = async () => {
    setRetentionBusy(true);
    try {
      await updateRetentionSettings({ retainArchived: true });
      setJustEnabledArchived(true);
      setShowArchived(true);
    } catch (e) {
      showError(String(e));
    } finally {
      setRetentionBusy(false);
    }
  };

  const openArchive = () => {
    if (view().kind !== "home") goUp();
    if (retainArchived()) setShowArchived(true);
    queueMicrotask(() => document.getElementById("archived-runs")?.scrollIntoView({ behavior: "smooth", block: "start" }));
  };

  const onFilterChange = (val: string) => {
    setQuery(val);
    if (val.trim().length > 0 && view().kind !== "home") {
      goUp();
    }
  };

  const onTitlebarMouseDown = (e: MouseEvent) => {
    if (e.button !== 0) return;
    const target = e.target as Element | null;
    if (target && typeof target.closest === "function") {
      if (target.closest('button, input, a, select, textarea, [role="button"], [data-no-drag="true"]')) {
        return;
      }
    }
    if (e.detail === 2) {
      e.preventDefault();
      void invoke("window_toggle_maximize").catch((err) => console.error("window_toggle_maximize failed:", err));
    } else if (e.detail === 1) {
      e.preventDefault();
      void invoke("window_start_dragging").catch((err) => console.error("window_start_dragging failed:", err));
    }
  };

  return (
    <div class={cn("rundock-bg-gradient relative h-full overflow-hidden", noticeGlow() && "notice-glow")} data-view-check-page="workspace">
      <header
        data-rundock-titlebar
        data-glass-style={glassStyle()}
        class="rundock-frame-bar pointer-events-auto absolute inset-x-0 top-0 z-[60] grid h-12 shrink-0 select-none grid-cols-[1fr_auto_1fr] items-stretch"
        onMouseDown={onTitlebarMouseDown}
      >
        <FrameGlassBar edge="top" />
        <div class="relative z-10 flex min-w-0 items-center self-stretch pl-4">
          <RundockMark size={22} class="pointer-events-none mr-2 shrink-0" />
          <span class="font-display text-base font-semibold tracking-tight text-foreground">
            Rundock
          </span>
        </div>

        <div class="relative z-10 flex items-center justify-center gap-2 px-2" data-testid="topbar-center-group">
          <div class="relative w-52 shrink sm:w-56" data-no-drag="true">
            <TextField class="w-full select-text" value={query()} onChange={onFilterChange}>
              <TextFieldLabel class="sr-only">Find</TextFieldLabel>
              <TextFieldInput
                id="rundock-find"
                type="search"
                placeholder="Find…"
                class="h-9 bg-surface-0/75 dark:bg-surface-1/75 [&::-webkit-search-cancel-button]:hidden"
                style={!query().trim() ? { "padding-right": `${keycapRowWidth(shortcuts().find)}px` } : undefined}
                aria-keyshortcuts={ariaKeyshortcuts(shortcuts().find)}
              />
            </TextField>
            <Show when={!query().trim()}>
              <span class="pointer-events-none absolute inset-y-0 right-1.5 flex items-center">
                <KeyComboView combo={shortcuts().find} decorative />
              </span>
            </Show>
          </div>
        </div>

        <div class="relative z-10 flex min-w-0 items-stretch justify-end">
          <div class="min-w-0 flex-1" />
          <WindowControls />
        </div>
      </header>

      <main
        ref={(el) => (mainEl = el)}
        class="h-full overflow-auto px-4 sm:px-6"
        onScroll={(e) => {
          if (view().kind === "home") setHomeScrolled(e.currentTarget.scrollTop > 4);
        }}
      >
        <div class={cn("min-h-full pb-20", view().kind === "home" ? "pt-[60px]" : "pt-[68px]")}>
        <Show when={updateNotice()?.updateAvailable}>
          <div
            role="status"
            data-testid="update-banner"
            class="mb-4 flex flex-wrap items-center justify-between gap-3 rounded-lg border border-primary/40 bg-surface-1 px-4 py-3 text-sm shadow-tile"
          >
            <p class="min-w-0">{updateNotice()!.message}</p>
            <div class="flex shrink-0 flex-wrap items-center gap-2">
              <Show when={updateNotice()!.notesUrl}>
                <Button size="sm" variant="outline" onClick={() => void openUrl(updateNotice()!.notesUrl!)}>
                  Release notes
                </Button>
              </Show>
              <Show when={updateNotice()!.canApply}>
                <Button size="sm" disabled={updating()} onClick={() => void installUpdate()}>
                  {updating() ? "Installing…" : "Install and restart"}
                </Button>
              </Show>
            </div>
          </div>
        </Show>
        <Show when={view().kind !== "home"}>
          <nav aria-label="Breadcrumb" class="mb-4 flex min-w-0 items-center gap-1.5 text-sm">
            <Button variant="quiet" size="icon" class="size-8 p-0" aria-label="Back" onClick={goUp}>
              <BackIcon />
            </Button>
            <span class="text-muted-foreground/70" aria-hidden="true">
              /
            </span>
            <Switch>
              <Match when={view().kind === "engine"}>
                <span class="truncate font-medium text-foreground">Engine</span>
              </Match>
              <Match when={view().kind === "settings"}>
                <span class="truncate font-medium text-foreground">Settings</span>
              </Match>
              <Match when={view().kind === "themes"}>
                <span class="truncate font-medium text-foreground">Themes</span>
              </Match>
              <Match when={view().kind === "card" && currentCard()}>
                <span class="truncate font-medium text-foreground" title={currentCard()!.key}>
                  {currentCard()!.project}
                  <span class="text-muted-foreground"> / {cardSubtitle(currentCard()!)}</span>
                </span>
              </Match>
              <Match when={view().kind === "card"}>
                <span class="truncate font-medium text-muted-foreground">Missing card</span>
              </Match>
            </Switch>
          </nav>
        </Show>
        <Switch>
          <Match when={view().kind === "engine"}>
            <EngineStatusPage
              onSelectCard={selectCard}
              onOpenAgentSetup={() => setAgentSetupOpen(true)}
              onOpenSettings={openSettings}
              onError={showError}
            />
          </Match>
          <Match when={view().kind === "settings"}>
            <SettingsPage onOpenThemes={openThemes} onOpenEngineStatus={openEngineStatus} onError={showError} />
          </Match>
          <Match when={view().kind === "themes"}>
            <ThemePage onError={showError} />
          </Match>
          <Match when={view().kind === "card" && currentCard()}>
            <Details card={currentCard()!} onBack={goUp} onError={showError} />
          </Match>
          <Match when={view().kind === "card" && !currentCard()}>
            <div class="flex min-h-[60vh] flex-col items-center justify-center gap-3 text-center">
              <p>That card is gone (deleted, or the engine forgot it).</p>
              <Button variant="outline" onClick={goUp}>
                Back to Rundock
              </Button>
            </div>
          </Match>
          <Match when={conn() === "offline" && !cards().length}>
            <div class="flex min-h-[60vh] flex-col items-center justify-center gap-3 text-center">
              <RundockMark size={56} />
              <h2 class="font-display text-xl font-semibold">The Rundock engine isn't reachable</h2>
              <p class="max-w-md text-sm text-muted-foreground">{lastError()}</p>
              <div class="flex items-center gap-2">
                <Button onClick={() => void connect()}>Retry</Button>
                <Button variant="outline" onClick={openEngineStatus}>
                  Engine details
                </Button>
              </div>
            </div>
          </Match>
          <Match when={true}>
            <div
              class="pointer-events-none sticky top-[60px] z-[40] mb-5 flex justify-center"
              data-testid="listen-mini-bar-dock"
            >
              <ListenMiniBar
                scrolled={homeScrolled()}
                onOpenEngineStatus={openEngineStatus}
                onError={showError}
              />
            </div>
            <div
              class={cn("mx-auto max-w-full", cards().length === 0 && "max-w-4xl")}
              style={cards().length > 0 ? { width: `${homeGroupWidth()}px` } : undefined}
              data-testid="home-group"
            >
            <h1 class="sr-only">Rundock runs</h1>
            <section>
              <SectionHead title="Active" count={active().length} note="Running or paused." />
              <Show
                when={active().length}
                fallback={
                  <Show
                    when={cards().length}
                    fallback={
                      <Show
                        when={!bootScanning()}
                        fallback={
                          <div
                            class="rounded-lg border border-border-subtle bg-surface-1 p-6 shadow-tile"
                            data-testid="boot-scanning"
                          >
                            <div class="flex items-center gap-4">
                              <div class="grid size-12 flex-none place-items-center rounded-[12px] border border-border-subtle bg-surface-2">
                                <RundockMark size={30} />
                              </div>
                              <div class="min-w-0 space-y-1">
                                <h3 class="font-display text-base font-semibold text-foreground">
                                  Scanning for running services…
                                </h3>
                                <p class="max-w-xl text-sm text-muted-foreground">
                                  Checking existing sessions and local listening ports before showing an empty dock.
                                </p>
                              </div>
                            </div>
                          </div>
                        }
                      >
                        <div class="rounded-lg border border-border-subtle bg-surface-1 p-6 shadow-tile">
                          <div class="flex flex-col gap-4 sm:flex-row sm:items-center sm:justify-between">
                            <div class="flex items-start gap-4">
                              <div class="grid size-12 flex-none place-items-center rounded-[12px] border border-border-subtle bg-surface-2">
                                <RundockMark size={30} />
                              </div>
                              <div class="min-w-0 space-y-1">
                                <h3 class="font-display text-base font-semibold text-foreground">Nothing is docked yet</h3>
                                <p class="max-w-xl text-sm text-muted-foreground">
                                  Connect your coding agent via <strong class="font-medium text-foreground">MCP</strong> so it docks
                                  dev servers, static builds, and CLI runs here automatically — and follows Rundock's{" "}
                                  <code class="font-mono text-xs">.devcentr.kdl</code> format — instead of leaving stray terminals
                                  behind.
                                </p>
                              </div>
                            </div>
                            <div class="flex shrink-0 flex-wrap items-center gap-2 sm:pl-4">
                              <Button size="sm" onClick={() => setAgentSetupOpen(true)}>
                                Connect an agent
                              </Button>
                              <Button
                                size="sm"
                                variant="outline"
                                aria-disabled={conn() !== "connected" ? "true" : undefined}
                                title={conn() !== "connected" ? "Waiting for the engine" : "Start a server, folder, GUI app, or CLI run"}
                                onClick={() => conn() === "connected" && setDockOpen(true)}
                              >
                                Dock manually
                              </Button>
                            </div>
                          </div>
                        </div>
                      </Show>
                    }
                  >
                    <div class="rounded-lg border border-dashed border-border-strong/50 px-5 py-6 text-sm text-muted-foreground">
                      No active runs{query() ? " match this filter" : ""}.
                    </div>
                  </Show>
                }
              >
                <div class={cardGrid}>
                  <For each={active()}>
                    {(c) => <CardTile card={c} onSelect={selectCard} onRequestDelete={setDeleteTarget} onError={showError} />}
                  </For>
                </div>
              </Show>
            </section>

            <Show when={stoppedVisible()}>
              <section class="mt-8" data-testid="stopped-section">
                <Show
                  when={retainStopped()}
                  fallback={
                    <div class="flex flex-wrap items-center gap-x-2.5 gap-y-2 rounded-lg border border-dashed border-border-subtle bg-surface-1/40 px-4 py-2.5">
                      <h2 class="text-xs font-semibold uppercase tracking-wider text-muted-foreground">Stopped</h2>
                      <span class="text-xs text-muted-foreground">
                        History is off. Stopped and finished runs clear automatically.
                      </span>
                      <div class="ml-auto flex shrink-0 items-center gap-2">
                        <Button
                          size="xs"
                          variant="outline"
                          data-testid="enable-stopped-history"
                          disabled={conn() !== "connected" || retentionBusy()}
                          onClick={() => void enableStoppedHistory()}
                        >
                          Enable history
                        </Button>
                      </div>
                    </div>
                  }
                >
                  <div class="mb-3 flex flex-wrap items-center gap-x-2.5 gap-y-1">
                    <h2 class="text-xs font-semibold uppercase tracking-wider text-muted-foreground">Stopped</h2>
                    <span class="rounded-full border border-border-subtle bg-surface-2 px-2 text-xs text-muted-foreground">{stopped().length}</span>
                    <span class="text-xs text-muted-foreground">
                      Not running. Stopped, exited, and finished cards stay on the dock until you start, archive, or delete them.
                    </span>
                    <Show when={stopped().length}>
                      <SectionSelectBar
                        active={selectingStopped()}
                        selectedCount={selectedCount()}
                        allSelected={allVisibleSelected()}
                        deleting={deleting()}
                        testid="stopped"
                        onEnter={() => enterSelect("stopped")}
                        onToggleAll={toggleSelectAllVisible}
                        onDelete={() => setBulkDeleteOpen(true)}
                        onDone={exitSelect}
                      />
                    </Show>
                  </div>
                  <Show
                    when={stopped().length}
                    fallback={
                      <p class="flex flex-wrap items-center gap-1.5 rounded-lg border border-dashed border-border-subtle px-4 py-3 text-xs text-muted-foreground">
                        <span>Stopped history is on. Stopped and finished runs will appear here.</span>
                        <Button size="xs" variant="link" class="h-auto px-0 text-xs" onClick={openSettings}>
                          Turn off in Settings
                        </Button>
                      </p>
                    }
                  >
                    <div class={cardGrid}>
                      <For each={stopped()}>
                        {(c) => (
                          <CardTile
                            card={c}
                            onSelect={selectCard}
                            onRequestDelete={setDeleteTarget}
                            onError={showError}
                            selectionMode={selectingStopped()}
                            selected={selectedKeys().has(c.key)}
                            onToggleSelect={toggleSelectedCard}
                          />
                        )}
                      </For>
                    </div>
                  </Show>
                </Show>
              </section>
            </Show>

            <Show when={archivedSectionVisible()}>
              <section id="archived-runs" class="mt-8 scroll-mt-[116px]" data-testid="archived-section">
                <Show
                  when={retainArchived()}
                  fallback={
                    <div class="flex flex-wrap items-center gap-x-2.5 gap-y-2 rounded-lg border border-dashed border-border-subtle bg-surface-1/40 px-4 py-2.5">
                      <h2 class="text-xs font-semibold uppercase tracking-wider text-muted-foreground">Archived</h2>
                      <span class="text-xs text-muted-foreground">
                        History is off. Completed runs clear instead of being archived.
                      </span>
                      <div class="ml-auto flex shrink-0 items-center gap-2">
                        <Button
                          size="xs"
                          variant="outline"
                          data-testid="enable-archive-history"
                          disabled={conn() !== "connected" || retentionBusy()}
                          onClick={() => void enableArchiveHistory()}
                        >
                          Enable history
                        </Button>
                      </div>
                    </div>
                  }
                >
                  <div class="mb-3 flex flex-wrap items-center gap-x-2.5 gap-y-1">
                    <button
                      type="button"
                      class="inline-flex items-center gap-2 rounded-md px-1.5 py-1 -ml-1.5 text-xs font-semibold uppercase tracking-wider text-muted-foreground transition-colors hover:bg-surface-2 hover:text-foreground focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring"
                      aria-expanded={archivedVisible()}
                      onClick={() => setShowArchived((v) => !v)}
                    >
                      <svg
                        class={cn("size-3.5 transition-transform", archivedVisible() && "rotate-90")}
                        viewBox="0 0 24 24"
                        fill="none"
                        stroke="currentColor"
                        stroke-width="2.2"
                        stroke-linecap="round"
                        stroke-linejoin="round"
                        aria-hidden="true"
                      >
                        <path d="M9 18l6-6-6-6" />
                      </svg>
                      Archived
                      <span class="rounded-full border border-border-subtle bg-surface-2 px-2 font-normal text-muted-foreground">
                        {archived().length}
                      </span>
                    </button>
                    <span class="text-xs text-muted-foreground">
                      Completed one-off and archived runs kept out of your active dock. Logs stay available.
                    </span>
                    <Show when={archived().length}>
                      <SectionSelectBar
                        active={selectingArchived()}
                        selectedCount={selectedCount()}
                        allSelected={allVisibleSelected()}
                        deleting={deleting()}
                        testid="archive"
                        onEnter={() => enterSelect("archived")}
                        onToggleAll={toggleSelectAllVisible}
                        onDelete={() => setBulkDeleteOpen(true)}
                        onDone={exitSelect}
                      />
                    </Show>
                  </div>
                  <Show when={archivedVisible()}>
                    <Show
                      when={archived().length}
                      fallback={
                        <p class="flex flex-wrap items-center gap-1.5 rounded-lg border border-dashed border-border-subtle px-4 py-3 text-xs text-muted-foreground">
                          <span>No archived runs yet.</span>
                          <Button size="xs" variant="link" class="h-auto px-0 text-xs" onClick={openSettings}>
                            Disable in Settings
                          </Button>
                        </p>
                      }
                    >
                      <div class={cardGrid}>
                        <For each={archived()}>
                          {(c) => (
                            <CardTile
                              card={c}
                              onSelect={selectCard}
                              onRequestDelete={setDeleteTarget}
                              onError={showError}
                              selectionMode={selectingArchived()}
                              selected={selectedKeys().has(c.key)}
                              onToggleSelect={toggleSelectedCard}
                            />
                          )}
                        </For>
                      </div>
                    </Show>
                  </Show>
                </Show>
              </section>
            </Show>
            </div>
          </Match>
        </Switch>
        </div>
      </main>

      <footer
        data-glass-style={glassStyle()}
        class="rundock-frame-bar absolute inset-x-0 bottom-0 z-[30] flex h-12 shrink-0 items-center px-4"
      >
        <FrameGlassBar edge="bottom" />
        <div class="relative z-10 flex w-full items-center gap-2">
        <Button
          variant="outline"
          size="sm"
          class="h-9"
          title="Connect a coding agent via MCP (Claude Code, Cursor, Codex, Antigravity, VS Code)"
          onClick={() => setAgentSetupOpen(true)}
        >
          <svg
            viewBox="0 0 24 24"
            fill="none"
            stroke="currentColor"
            stroke-width="2"
            stroke-linecap="round"
            stroke-linejoin="round"
            aria-hidden="true"
          >
            <path d="M12 22v-5" />
            <path d="M9 8V2" />
            <path d="M15 8V2" />
            <path d="M18 8v5a4 4 0 0 1-4 4h-4a4 4 0 0 1-4-4V8Z" />
          </svg>
          Connect agent
        </Button>
        <ActionButton
          size="icon"
          variant="outline"
          class="size-9 shrink-0 p-0"
          aria-label="Start a run"
          reason={conn() !== "connected" ? "Waiting for the engine" : undefined}
          tip="Start a server, folder, GUI app, or CLI run"
          onClick={() => setDockOpen(true)}
        >
          <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" aria-hidden="true">
            <path d="M12 5v14M5 12h14" />
          </svg>
        </ActionButton>
        <div class="flex-1" />
        <Show when={updateNotice()?.updateAvailable}>
          <Button
            size="sm"
            class="h-9 shrink-0"
            title={updateNotice()!.message}
            disabled={updating()}
            onClick={() => (updateNotice()!.canApply ? void installUpdate() : showError(updateNotice()!.message))}
          >
            {updating() ? "Installing…" : "Update"}
          </Button>
        </Show>
        <Button
          variant="quiet"
          size="icon"
          class="size-9 shrink-0 p-0"
          aria-label="Archived runs"
          title="Show archived runs"
          onClick={openArchive}
        >
          <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
            <rect x="2" y="3" width="20" height="5" rx="1" />
            <path d="M4 8v11a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V8" />
            <path d="M10 12h4" />
          </svg>
        </Button>
        <Button
          variant="quiet"
          size="icon"
          class="size-9 shrink-0 p-0"
          aria-label="Themes"
          aria-current={view().kind === "themes" ? "page" : undefined}
          title="Themes"
          onClick={openThemes}
        >
          <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
            <rect x="3" y="3" width="7.5" height="7.5" rx="1.5" />
            <rect x="13.5" y="3" width="7.5" height="7.5" rx="1.5" />
            <rect x="3" y="13.5" width="7.5" height="7.5" rx="1.5" />
            <rect x="13.5" y="13.5" width="7.5" height="7.5" rx="1.5" />
          </svg>
        </Button>
        <Button
          variant="quiet"
          size="icon"
          class="size-9 shrink-0 p-0"
          aria-label="Settings"
          aria-current={view().kind === "settings" ? "page" : undefined}
          title="Settings"
          onClick={openSettings}
        >
          <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
            <path d="M12.22 2h-.44a2 2 0 0 0-2 2v.18a2 2 0 0 1-1 1.73l-.43.25a2 2 0 0 1-2 0l-.15-.08a2 2 0 0 0-2.73.73l-.22.38a2 2 0 0 0 .73 2.73l.15.1a2 2 0 0 1 1 1.72v.51a2 2 0 0 1-1 1.74l-.15.09a2 2 0 0 0-.73 2.73l.22.38a2 2 0 0 0 2.73.73l.15-.08a2 2 0 0 1 2 0l.43.25a2 2 0 0 1 1 1.73V20a2 2 0 0 0 2 2h.44a2 2 0 0 0 2-2v-.18a2 2 0 0 1 1-1.73l.43-.25a2 2 0 0 1 2 0l.15.08a2 2 0 0 0 2.73-.73l.22-.39a2 2 0 0 0-.73-2.73l-.15-.08a2 2 0 0 1-1-1.74v-.5a2 2 0 0 1 1-1.74l.15-.09a2 2 0 0 0 .73-2.73l-.22-.38a2 2 0 0 0-2.73-.73l-.15.08a2 2 0 0 1-2 0l-.43-.25a2 2 0 0 1-1-1.73V4a2 2 0 0 0-2-2z" />
            <circle cx="12" cy="12" r="3" />
          </svg>
        </Button>
        <ThemeToggle />
        </div>
      </footer>

      <DockModal
        open={dockOpen()}
        onOpenChange={setDockOpen}
        onDocked={async (c) => {
          await refresh();
          setDockOpen(false);
          selectCard(c);
        }}
      />

      <DiscoveryDialog onError={showError} />

      <AgentSetupModal open={agentSetupOpen()} onOpenChange={setAgentSetupOpen} onError={showError} />

      <Dialog open={bulkDeleteOpen()} onOpenChange={(o) => !o && !deleting() && setBulkDeleteOpen(false)}>
        <DialogContent>
          <DialogHeader>
            <DialogTitle>
              Delete {selectedCount()} {selectScope() === "stopped" ? "stopped" : "archived"} card{selectedCount() === 1 ? "" : "s"}?
            </DialogTitle>
            <DialogDescription>
              This removes the selected {selectScope() === "stopped" ? "stopped" : "archived"} cards and their subscriber lists from Rundock.
            </DialogDescription>
          </DialogHeader>
          <p class="text-sm text-muted-foreground">Log files and worktree files stay on disk. You can dock those runs again any time.</p>
          <DialogFooter>
            <Button variant="outline" disabled={deleting()} onClick={() => setBulkDeleteOpen(false)}>
              Keep them
            </Button>
            <Button variant="delete-confirm" disabled={deleting() || !selectedCount()} onClick={() => void confirmBulkDelete()}>
              {deleting() ? "Deleting…" : "Delete"}
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>

      <Dialog open={deleteTarget() !== null} onOpenChange={(o) => !o && setDeleteTarget(null)}>
        <DialogContent>
          <DialogHeader>
            <DialogTitle>Delete card?</DialogTitle>
            <DialogDescription>
              Deleting <strong class="text-foreground">{deleteTarget()?.key}</strong> stops its process if it is running, then removes the card
              and its subscriber list from Rundock.
            </DialogDescription>
          </DialogHeader>
          <p class="text-sm text-muted-foreground">Log files and the worktree's files are left untouched. You can dock it again any time.</p>
          <DialogFooter>
            <Button variant="outline" disabled={deleting()} onClick={() => setDeleteTarget(null)}>
              Keep it
            </Button>
            <Button variant="delete-confirm" disabled={deleting()} onClick={() => void confirmDeleteCard()}>
              {deleting() ? "Deleting…" : "Delete"}
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>

      <Show when={toast()}>
        <div
          role="alert"
          class="fixed bottom-16 right-4 z-[60] max-w-md cursor-pointer whitespace-pre-wrap rounded-lg border border-status-error/40 bg-card px-4 py-3 text-sm shadow-lift"
          onClick={() => setToast(null)}
        >
          {toast()}
        </div>
      </Show>
    </div>
  );
}
