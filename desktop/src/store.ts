// App state. The engine's /v1/state and /v1/discovery are the sources of truth;
// SSE events (relayed by Rust as `rundock://event`) trigger debounced refetches
// and polite persistent-widget reveal + fullscreen-safe toast notifications.
import { createSignal } from "solid-js";
import { listen } from "@tauri-apps/api/event";
import {
  Card,
  DiscoveryState,
  EngineStatus,
  PendingDiscovery,
  ToastPayload,
  UpdateStatus,
  checkForUpdate,
  ensureEngine,
  getDiscovery,
  getSettings,
  getState,
  getUpdateStatus,
  isFullscreenActive,
  isLive,
  setWidgetPresence,
  NOTICE_MAX_AGE_MS,
  showToastNotice,
  startedInBackground,
  surfaceNotice,
  updateDiscoverySettings,
  updateSettings,
} from "./api";
import { DEFAULT_RETENTION, type RetentionSettings, retentionModeOf } from "./lib/retention";
import {
  UPDATE_REVEAL_COOLDOWN_MS,
  buildUpdateToastPayload,
  shouldNotifyUpdateToast,
  shouldRunUpdateCheck,
} from "./lib/update-check";

export type Conn = "connecting" | "connected" | "reconnecting" | "offline";
export type GlassStyle = "glass" | "frost" | "dark";

const AUTO_HIDE_KEY = "rundock.autoHideWhenEmpty";
const NOTIFY_TOAST_KEY = "rundock.notifyToast";
const NOTIFY_CARD_GLOW_KEY = "rundock.notifyCardGlow";
const NOTIFY_RAISE_KEY = "rundock.notifyRaiseWindow";
const NOTIFY_WINDOW_GLOW_KEY = "rundock.notifyWindowGlow";
const GLASS_STYLE_KEY = "rundock.glassStyle";

function readGlassStyle(): GlassStyle {
  try {
    const v = window.localStorage.getItem(GLASS_STYLE_KEY);
    if (v === "glass" || v === "frost" || v === "dark") return v;
  } catch {
    // ignore storage errors
  }
  return "frost";
}

function readBoolPref(key: string, fallback: boolean): boolean {
  try {
    const v = window.localStorage.getItem(key);
    return v === null ? fallback : v === "true";
  } catch {
    return fallback;
  }
}

function writeBoolPref(key: string, val: boolean) {
  try {
    window.localStorage.setItem(key, val ? "true" : "false");
  } catch {
    // ignore storage errors
  }
}

function readAutoHide(): boolean {
  return readBoolPref(AUTO_HIDE_KEY, true);
}

const [cards, setCards] = createSignal<Card[]>([]);
const [discovery, setDiscoveryRaw] = createSignal<DiscoveryState | null>(null);
const [listenServers, setListenServersSignal] = createSignal<boolean>(true);
const [listenBinaries, setListenBinariesSignal] = createSignal<boolean>(false);
const [retention, setRetentionRaw] = createSignal<RetentionSettings>(DEFAULT_RETENTION);
const [retainStopped, setRetainStoppedSignal] = createSignal<boolean>(false);
const [retainArchived, setRetainArchivedSignal] = createSignal<boolean>(false);

function applyRetention(r: RetentionSettings) {
  const rs = !!r.retainStopped;
  const ra = !!r.retainArchived;
  setRetainStoppedSignal(rs);
  setRetainArchivedSignal(ra);
  setRetentionRaw({ ...r, retainStopped: rs, retainArchived: ra, mode: r.mode ?? retentionModeOf({ retainStopped: rs, retainArchived: ra }) });
}

function setDiscovery(d: DiscoveryState | null) {
  setDiscoveryRaw(d);
  if (d) {
    if (typeof d.listenServers === "boolean") setListenServersSignal(d.listenServers);
    if (typeof d.listenBinaries === "boolean") setListenBinariesSignal(d.listenBinaries);
  }
}
const [initialLoaded, setInitialLoaded] = createSignal(false);
const [fetchedAt, setFetchedAt] = createSignal(Date.now());
const [conn, setConn] = createSignal<Conn>("connecting");
const [engine, setEngine] = createSignal<EngineStatus | null>(null);
const [lastError, setLastError] = createSignal<string | null>(null);
const [now, setNow] = createSignal(Date.now());
const [eventTick, setEventTick] = createSignal(0);
const [autoHideWhenEmpty, setAutoHideSignal] = createSignal<boolean>(readAutoHide());
const [notifyToast, setNotifyToastSignal] = createSignal<boolean>(readBoolPref(NOTIFY_TOAST_KEY, true));
const [notifyCardGlow, setNotifyCardGlowSignal] = createSignal<boolean>(readBoolPref(NOTIFY_CARD_GLOW_KEY, true));
const [notifyRaiseWindow, setNotifyRaiseWindowSignal] = createSignal<boolean>(readBoolPref(NOTIFY_RAISE_KEY, false));
const [notifyWindowGlow, setNotifyWindowGlowSignal] = createSignal<boolean>(readBoolPref(NOTIFY_WINDOW_GLOW_KEY, false));
const [glassStyle, setGlassStyleSignal] = createSignal<GlassStyle>(readGlassStyle());
if (typeof window !== "undefined") {
  window.addEventListener("storage", (e) => {
    if (e.key === GLASS_STYLE_KEY || e.key === null) {
      setGlassStyleSignal(readGlassStyle());
    }
  });
}
const [windowVisible, setWindowVisible] = createSignal<boolean>(true);
const [noticeGlow, setNoticeGlow] = createSignal(false);
const [glowingCards, setGlowingCards] = createSignal<Record<string, "active" | "fading">>({});
const [updateNotice, setUpdateNotice] = createSignal<UpdateStatus | null>(null);

let lastUpdateCheckAt = 0;
let updateCheckInFlight = false;
let lastNotifiedUpdateVersion: string | null = null;

function applyUpdateNotice(status: UpdateStatus | null) {
  if (!status) return;
  setUpdateNotice(status);
  if (status.storeManaged) return;
  if (shouldNotifyUpdateToast(status, lastNotifiedUpdateVersion)) {
    lastNotifiedUpdateVersion = status.latestVersion ?? null;
    if (notifyToast()) {
      void showToastNotice(buildUpdateToastPayload(status)).catch(() => {});
    }
  }
}

export async function refreshUpdateStatus(): Promise<UpdateStatus | null> {
  try {
    const status = await getUpdateStatus();
    applyUpdateNotice(status);
    return status;
  } catch {
    return null;
  }
}

export async function triggerUpdateCheck(force: boolean): Promise<UpdateStatus | null> {
  if (updateCheckInFlight) return updateNotice();
  if (!force && !shouldRunUpdateCheck(lastUpdateCheckAt, Date.now(), UPDATE_REVEAL_COOLDOWN_MS)) {
    return updateNotice();
  }
  if (!force && retention().autoCheckUpdates === false) {
    return updateNotice();
  }
  updateCheckInFlight = true;
  try {
    lastUpdateCheckAt = Date.now();
    const status = await checkForUpdate();
    applyUpdateNotice(status);
    return status;
  } catch {
    return null;
  } finally {
    updateCheckInFlight = false;
  }
}

export {
  cards,
  discovery,
  fetchedAt,
  conn,
  engine,
  lastError,
  now,
  eventTick,
  autoHideWhenEmpty,
  notifyToast,
  notifyCardGlow,
  notifyRaiseWindow,
  notifyWindowGlow,
  glassStyle,
  windowVisible,
  noticeGlow,
  glowingCards,
  listenServers,
  listenBinaries,
  retention,
  retainStopped,
  retainArchived,
  initialLoaded,
  updateNotice,
};

export async function updateRetentionSettings(patch: {
  retainStopped?: boolean;
  retainArchived?: boolean;
}): Promise<RetentionSettings> {
  const prev = retention();
  const nextLocal: RetentionSettings = {
    ...prev,
    retainStopped: patch.retainStopped ?? prev.retainStopped,
    retainArchived: patch.retainArchived ?? prev.retainArchived,
  };
  applyRetention(nextLocal);
  try {
    const next = await updateSettings(patch);
    applyRetention(next);
    queueRefresh(30);
    return next;
  } catch (e) {
    applyRetention(prev);
    throw e;
  }
}

export async function setListenServers(v: boolean): Promise<void> {
  const prev = listenServers();
  setListenServersSignal(v);
  try {
    const next = await updateDiscoverySettings({ listenServers: v });
    setDiscovery(next);
  } catch (e) {
    setListenServersSignal(prev);
    throw e;
  }
}

export async function setListenBinaries(v: boolean): Promise<void> {
  const prev = listenBinaries();
  setListenBinariesSignal(v);
  try {
    const next = await updateDiscoverySettings({ listenBinaries: v });
    setDiscovery(next);
  } catch (e) {
    setListenBinariesSignal(prev);
    throw e;
  }
}

export function setNotifyToast(v: boolean) {
  setNotifyToastSignal(v);
  writeBoolPref(NOTIFY_TOAST_KEY, v);
}
export function setNotifyCardGlow(v: boolean) {
  setNotifyCardGlowSignal(v);
  writeBoolPref(NOTIFY_CARD_GLOW_KEY, v);
  if (!v) setGlowingCards({});
}
export function setNotifyRaiseWindow(v: boolean) {
  setNotifyRaiseWindowSignal(v);
  writeBoolPref(NOTIFY_RAISE_KEY, v);
}
export function setNotifyWindowGlow(v: boolean) {
  setNotifyWindowGlowSignal(v);
  writeBoolPref(NOTIFY_WINDOW_GLOW_KEY, v);
  if (!v) setNoticeGlow(false);
}
export function setGlassStyle(v: GlassStyle) {
  setGlassStyleSignal(v);
  try {
    window.localStorage.setItem(GLASS_STYLE_KEY, v);
  } catch {
    // ignore storage errors
  }
}

const glowFadeTimers = new Map<string, number>();
const glowExpireTimers = new Map<string, number>();

export function cardGlowState(cardKey: string): "active" | "fading" | null {
  return glowingCards()[cardKey] ?? null;
}

function clearCardGlow(cardKey: string) {
  const fade = glowFadeTimers.get(cardKey);
  if (fade !== undefined) {
    window.clearTimeout(fade);
    glowFadeTimers.delete(cardKey);
  }
  const expire = glowExpireTimers.get(cardKey);
  if (expire !== undefined) {
    window.clearTimeout(expire);
    glowExpireTimers.delete(cardKey);
  }
  setGlowingCards((map) => {
    if (!(cardKey in map)) return map;
    const next = { ...map };
    delete next[cardKey];
    return next;
  });
}

export function markCardGlow(cardKey: string) {
  if (!cardKey) return;
  const prev = glowFadeTimers.get(cardKey);
  if (prev !== undefined) {
    window.clearTimeout(prev);
    glowFadeTimers.delete(cardKey);
  }
  const prevExpire = glowExpireTimers.get(cardKey);
  if (prevExpire !== undefined) window.clearTimeout(prevExpire);
  setGlowingCards((map) => ({ ...map, [cardKey]: "active" }));
  // Card glow is a notice: drop it after five hours even if nobody hovered the card.
  const tid = window.setTimeout(() => clearCardGlow(cardKey), NOTICE_MAX_AGE_MS);
  glowExpireTimers.set(cardKey, tid);
}

export function acknowledgeCardGlow(cardKey: string) {
  const cur = glowingCards()[cardKey];
  if (cur !== "active") return;
  setGlowingCards((map) => ({ ...map, [cardKey]: "fading" }));
  const prev = glowFadeTimers.get(cardKey);
  if (prev !== undefined) window.clearTimeout(prev);
  const tid = window.setTimeout(() => {
    glowFadeTimers.delete(cardKey);
    clearCardGlow(cardKey);
  }, 5000);
  glowFadeTimers.set(cardKey, tid);
}

export const pendingDiscoveries = (): PendingDiscovery[] => discovery()?.pending ?? [];

/** True while connecting to the engine or waiting for the engine's initial boot discovery scan to complete. */
export const bootScanning = (): boolean =>
  conn() === "connecting" || !initialLoaded() || (conn() === "connected" && discovery()?.initialScanDone === false);

export function setAutoHideWhenEmpty(v: boolean) {
  setAutoHideSignal(v);
  try {
    window.localStorage.setItem(AUTO_HIDE_KEY, v ? "true" : "false");
  } catch {
    // ignore storage errors
  }
  if (!v) {
    // Immediately restore taskbar presence when user turns auto-hide off.
    void setWidgetPresence(true, false, false).then((r) => {
      if (r.visible) setWindowVisible(true);
    }).catch(() => {});
  } else {
    void syncIdlePresence();
  }
}

let timer: number | undefined;
let inflight = false;
let again = false;
let deferredReveal = false;
let deferredToast: ToastPayload | null = null;
let deferredToastAt = 0;
let bgMode = false;
let initialPresenceSynced = false;
let lastPresenceKey = "";
let lastSurface = 0;
let lastPulse = 0;
let glowTimer: number | undefined;
const seenNotices = new Set<string>();
let noticesSeeded = false;

function pulseNotice() {
  if (!notifyWindowGlow()) return;
  const t = Date.now();
  if (t - lastPulse < 2000 && noticeGlow()) return;
  lastPulse = t;
  setNoticeGlow(false);
  requestAnimationFrame(() => setNoticeGlow(true));
  window.clearTimeout(glowTimer);
  glowTimer = window.setTimeout(() => setNoticeGlow(false), 9000);
}

function noticeIds(): string[] {
  const ids: string[] = [];
  for (const c of cards()) {
    if (c.archived) continue;
    if (isLive(c) || c.status === "frozen") ids.push(`card:${c.key}`);
  }
  for (const p of pendingDiscoveries()) ids.push(`pending:${p.id}`);
  return ids;
}

/** A server that was not in the last snapshot. The first snapshot only counts when Rundock started hidden. */
function noteNoticedServers() {
  const ids = noticeIds();
  if (!noticesSeeded) {
    noticesSeeded = true;
    for (const id of ids) seenNotices.add(id);
    if (bgMode && ids.length > 0) void surfaceForNotice();
    return;
  }
  const freshIds = ids.filter((id) => !seenNotices.has(id));
  seenNotices.clear();
  for (const id of ids) seenNotices.add(id);
  if (freshIds.length) {
    if (notifyCardGlow()) {
      for (const id of freshIds) {
        if (id.startsWith("card:")) {
          markCardGlow(id.slice(5));
        }
      }
    }
    void surfaceForNotice();
  }
}

async function applyPresence(visible: boolean, skipTaskbar: boolean, activate = false) {
  const key = `${visible ? 1 : 0}:${skipTaskbar ? 1 : 0}`;
  if (!activate && key === lastPresenceKey) return;
  const r = await setWidgetPresence(visible, skipTaskbar, activate);
  if (!r.deferredFullscreen) {
    lastPresenceKey = `${r.visible ? 1 : 0}:${r.skipTaskbar ? 1 : 0}`;
  }
}

async function revealPolite(toast?: ToastPayload) {
  await surfaceForNotice(toast);
}

/** Handle launch/detection notices according to user notification preferences. Never steals focus; fullscreen apps wait. */
async function surfaceForNotice(toast?: ToastPayload) {
  const t = Date.now();
  const shouldRaise = notifyRaiseWindow() && t - lastSurface > 2000;
  try {
    const fs = await isFullscreenActive().catch(() => false);
    if (fs) {
      if (shouldRaise) deferredReveal = true;
      if (toast && notifyToast()) {
        deferredToast = toast;
        deferredToastAt = Date.now();
      }
      return;
    }
    if (shouldRaise) {
      lastSurface = t;
      const res = await surfaceNotice();
      if (res.deferredFullscreen) {
        deferredReveal = true;
        if (toast && notifyToast()) {
          deferredToast = toast;
          deferredToastAt = Date.now();
        }
        return;
      }
      setWindowVisible(true);
      deferredReveal = false;
      lastPresenceKey = "1:0";
    }
    if (notifyWindowGlow()) {
      pulseNotice();
    }
    if (toast && notifyToast()) {
      deferredToast = null;
      deferredToastAt = 0;
      await showToastNotice(toast).catch(() => {});
    }
  } catch {
    // Non-Tauri preview environments simply ignore widget calls.
  }
}

async function syncIdlePresence() {
  if (bootScanning()) return;
  const hasLive = cards().some((c) => !c.archived && (isLive(c) || c.status === "frozen"));
  const hasPending = pendingDiscoveries().length > 0;
  try {
    if (hasLive || hasPending) {
      // Stay hidden until a newly noticed server asks to surface. A live card
      // alone must not pull the window back every refresh.
      if (windowVisible()) await applyPresence(true, false, false);
    } else if (autoHideWhenEmpty()) {
      // Nothing active: drop from taskbar when idle/backgrounded; if launched explicitly
      // by the user on a visible desktop, only hide from taskbar once closed or started with --background.
      if (bgMode || !windowVisible()) {
        await applyPresence(false, true, false);
        setWindowVisible(false);
      } else {
        await applyPresence(true, true, false);
      }
    }
    initialPresenceSynced = true;
  } catch {
    // Ignore outside Tauri runtime.
  }
}

export async function refreshDiscovery(): Promise<void> {
  try {
    const d = await getDiscovery();
    setDiscovery(d);
  } catch {
    // Older engines omit /v1/discovery; ignore cleanly.
  }
}

export async function refresh(): Promise<void> {
  if (inflight) {
    again = true;
    return;
  }
  inflight = true;
  try {
    const [s, d, cfg, upd] = await Promise.all([
      getState(),
      getDiscovery().catch(() => null),
      getSettings().catch(() => null),
      getUpdateStatus().catch(() => null),
    ]);
    setCards(s.cards ?? []);
    if (d) setDiscovery(d);
    if (cfg) applyRetention(cfg);
    else if (s.retention) applyRetention(s.retention);
    else applyRetention({ retainStopped: true, retainArchived: true, mode: "full" });
    if (upd) applyUpdateNotice(upd);
    setInitialLoaded(true);
    setFetchedAt(Date.now());
    setConn("connected");
    setLastError(null);
    noteNoticedServers();
    if (d && d.initialScanDone === false) {
      queueRefresh(400);
    }
    void syncIdlePresence();
  } catch (e) {
    setLastError(String(e));
    setConn((c) => (c === "connected" ? "reconnecting" : c === "connecting" ? "offline" : c));
  } finally {
    inflight = false;
    if (again) {
      again = false;
      queueRefresh(50);
    }
  }
}

export function queueRefresh(ms = 120) {
  if (timer !== undefined) window.clearTimeout(timer);
  timer = window.setTimeout(() => {
    timer = undefined;
    void refresh();
  }, ms);
}

/** Make sure the engine runs (starting the bundled one when needed), then load state. */
export async function connect(): Promise<void> {
  setConn((c) => (c === "reconnecting" ? c : "connecting"));
  try {
    const st = await ensureEngine();
    setEngine(st);
    if (!st.running) {
      setConn("offline");
      setLastError(st.error ?? "The Rundock engine is not running.");
      return;
    }
    await refresh();
  } catch (e) {
    setConn("offline");
    setLastError(String(e));
  }
}

// While Rundock is running, keep the engine alive if it stopped, crashed, or updated.
let reviveTimer: number | undefined;
function scheduleRevive() {
  if (reviveTimer !== undefined) return;
  reviveTimer = window.setTimeout(async () => {
    reviveTimer = undefined;
    if (conn() === "connected") return;
    await connect();
    if (conn() !== "connected") scheduleRevive();
  }, 3000);
}

let started = false;

interface EngineEventPayload {
  type?: string;
  card?: string;
  cardId?: string;
  data?: Record<string, any>;
}

export async function startLive(): Promise<void> {
  if (started) return;
  started = true;
  bgMode = await startedInBackground().catch(() => false);
  if (bgMode) setWindowVisible(false);

  window.setInterval(() => setNow(Date.now()), 1000);

  // If a reveal/toast was deferred during a fullscreen app, deliver it politely once fullscreen ends.
  window.setInterval(async () => {
    if (!deferredReveal && !deferredToast) return;
    if (deferredToast && deferredToastAt > 0 && Date.now() - deferredToastAt >= NOTICE_MAX_AGE_MS) {
      deferredToast = null;
      deferredToastAt = 0;
      if (!deferredReveal) return;
    }
    const fs = await isFullscreenActive().catch(() => false);
    if (!fs) {
      const t = deferredToast ?? undefined;
      deferredReveal = false;
      deferredToast = null;
      deferredToastAt = 0;
      await revealPolite(t);
    }
  }, 3000);

  await listen<EngineEventPayload>("rundock://event", (ev) => {
    setEventTick((n) => n + 1);
    queueRefresh();
    const p = ev.payload;
    if (!p || typeof p !== "object") return;
    const cardKey = String(p.card || p.data?.key || "");
    if (p.type === "update.available" || p.type === "update.updated") {
      if (p.data && typeof p.data === "object" && "currentVersion" in p.data) {
        applyUpdateNotice(p.data as UpdateStatus);
      } else {
        void refreshUpdateStatus();
      }
      return;
    }
    if (p.type === "discovery.pending") {
      const exe = String(p.data?.exeName || "Local service");
      const port = p.data?.port ? Number(p.data.port) : 0;
      const cwd = String(p.data?.cwd || "");
      void surfaceForNotice({
        id: `pending:${Date.now()}`,
        title: `New service detected (${exe}${port ? `:${port}` : ""})`,
        body: cwd ? `Choose whether to include or exclude ${cwd}.` : "Click to include or exclude this folder.",
        cardKey: "",
        kind: "server",
        project: exe,
        port,
        badge: "Pending",
      });
    } else if (p.type === "card.discovered") {
      const exe = String(p.data?.exe || "service");
      const port = p.data?.port ? Number(p.data.port) : 0;
      const kind = String(p.data?.kind || "server");
      if (cardKey && notifyCardGlow()) markCardGlow(cardKey);
      const discDetail =
        port > 0
          ? `Listening on port ${port} · `
          : kind === "gui"
            ? "App binary detected · "
            : "Binary run detected · ";
      void surfaceForNotice({
        id: `disc:${cardKey}:${Date.now()}`,
        title: `Detected: ${exe}`,
        body: `${discDetail}${p.cardId || kind} · click to locate`,
        cardKey,
        kind,
        project: exe,
        port,
        badge: "Detected",
      });
    } else if (p.type === "card.added") {
      const observed = !!p.data?.observed;
      if (!observed) {
        const proj = String(p.data?.project || p.cardId || "Service");
        const name = p.data?.name && p.data.name !== proj ? ` / ${p.data.name}` : "";
        const port = p.data?.port ? Number(p.data.port) : 0;
        const url = p.data?.url ? ` · ${p.data.url}` : "";
        if (cardKey && notifyCardGlow()) markCardGlow(cardKey);
        void surfaceForNotice({
          id: `add:${cardKey}:${Date.now()}`,
          title: `Started: ${proj}${name}`,
          body: `${p.cardId || "docked"}${url} · click to locate`,
          cardKey,
          kind: String(p.data?.kind || "server"),
          project: proj,
          port,
          badge: "Started",
        });
      }
    }
  });

  await listen("rundock://hidden", () => {
    setWindowVisible(false);
    lastPresenceKey = "0:1";
  });

  await listen("rundock://revealed", () => {
    setWindowVisible(true);
    deferredReveal = false;
    lastPresenceKey = "1:0";
  });

  await listen<{ connected: boolean; error?: string }>("rundock://connection", (e) => {
    if (e.payload.connected) {
      queueRefresh(10);
    } else {
      setConn((c) => (c === "connected" ? "reconnecting" : c));
      if (e.payload.error) setLastError(e.payload.error);
      scheduleRevive();
    }
  });

  // A slow safety net in case an event stream silently stalls.
  window.setInterval(() => queueRefresh(0), 10_000);
  await connect();
}

/** Seconds elapsed for a card, ticking locally between refetches. */
export function liveElapsed(c: Card): number {
  const base = c.elapsedSec ?? 0;
  if (c.status === "running" || c.status === "starting") return base + (now() - fetchedAt()) / 1000;
  return base;
}
