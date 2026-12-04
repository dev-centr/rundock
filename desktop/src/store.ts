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
  ensureEngine,
  getDiscovery,
  getState,
  isFullscreenActive,
  isLive,
  notifyService,
  setWidgetPresence,
  startedInBackground,
  surfaceNotice,
} from "./api";

export type Conn = "connecting" | "connected" | "reconnecting" | "offline";

const AUTO_HIDE_KEY = "rundock.autoHideWhenEmpty";

function readAutoHide(): boolean {
  try {
    const v = window.localStorage.getItem(AUTO_HIDE_KEY);
    return v === null ? true : v === "true";
  } catch {
    return true;
  }
}

const [cards, setCards] = createSignal<Card[]>([]);
const [discovery, setDiscovery] = createSignal<DiscoveryState | null>(null);
const [initialLoaded, setInitialLoaded] = createSignal(false);
const [fetchedAt, setFetchedAt] = createSignal(Date.now());
const [conn, setConn] = createSignal<Conn>("connecting");
const [engine, setEngine] = createSignal<EngineStatus | null>(null);
const [lastError, setLastError] = createSignal<string | null>(null);
const [now, setNow] = createSignal(Date.now());
const [eventTick, setEventTick] = createSignal(0);
const [autoHideWhenEmpty, setAutoHideSignal] = createSignal<boolean>(readAutoHide());
const [windowVisible, setWindowVisible] = createSignal<boolean>(true);
const [noticeGlow, setNoticeGlow] = createSignal(false);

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
  windowVisible,
  noticeGlow,
};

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
let deferredToast: { title: string; body: string } | null = null;
let bgMode = false;
let initialPresenceSynced = false;
let lastPresenceKey = "";
let lastSurface = 0;
let lastPulse = 0;
let glowTimer: number | undefined;
const seenNotices = new Set<string>();
let noticesSeeded = false;

function pulseNotice() {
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
  const fresh = ids.some((id) => !seenNotices.has(id));
  seenNotices.clear();
  for (const id of ids) seenNotices.add(id);
  if (fresh) void surfaceForNotice();
}

async function applyPresence(visible: boolean, skipTaskbar: boolean, activate = false) {
  const key = `${visible ? 1 : 0}:${skipTaskbar ? 1 : 0}`;
  if (!activate && key === lastPresenceKey) return;
  const r = await setWidgetPresence(visible, skipTaskbar, activate);
  if (!r.deferredFullscreen) {
    lastPresenceKey = `${r.visible ? 1 : 0}:${r.skipTaskbar ? 1 : 0}`;
  }
}

async function revealPolite(toast?: { title: string; body: string }) {
  await surfaceForNotice(toast);
}

/** Bring the window forward and play the slow glow. Fullscreen apps wait. */
async function surfaceForNotice(toast?: { title: string; body: string }) {
  const t = Date.now();
  const raise = t - lastSurface > 2000;
  if (raise) lastSurface = t;
  try {
    if (raise) {
      const fs = await isFullscreenActive();
      if (fs) {
        deferredReveal = true;
        if (toast) deferredToast = toast;
        return;
      }
      const res = await surfaceNotice();
      if (res.deferredFullscreen) {
        deferredReveal = true;
        if (toast) deferredToast = toast;
        return;
      }
      setWindowVisible(true);
      deferredReveal = false;
      lastPresenceKey = "1:0";
    }
    pulseNotice();
    if (toast) {
      deferredToast = null;
      await notifyService(toast.title, toast.body).catch(() => {});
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
    const [s, d] = await Promise.all([
      getState(),
      getDiscovery().catch(() => null),
    ]);
    setCards(s.cards ?? []);
    if (d) setDiscovery(d);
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
    if (!deferredReveal) return;
    const fs = await isFullscreenActive().catch(() => false);
    if (!fs) {
      const t = deferredToast ?? undefined;
      deferredReveal = false;
      deferredToast = null;
      await revealPolite(t);
    }
  }, 3000);

  await listen<EngineEventPayload>("rundock://event", (ev) => {
    setEventTick((n) => n + 1);
    queueRefresh();
    const p = ev.payload;
    if (!p || typeof p !== "object") return;
    if (p.type === "discovery.pending") {
      const exe = String(p.data?.exeName || "Local service");
      const port = p.data?.port ? `:${p.data.port}` : "";
      const cwd = String(p.data?.cwd || "");
      void surfaceForNotice({
        title: `New service detected (${exe}${port})`,
        body: cwd ? `Choose whether to include or exclude ${cwd} in Rundock.` : "Open Rundock to include or exclude this folder.",
      });
    } else if (p.type === "card.discovered") {
      const exe = String(p.data?.exe || "service");
      const port = p.data?.port ? ` on port ${p.data.port}` : "";
      void surfaceForNotice({
        title: "Service auto-detected",
        body: `Rundock attached to ${exe}${port} (${p.cardId || "server"}).`,
      });
    } else if (p.type === "card.added") {
      const observed = !!p.data?.observed;
      if (!observed) {
        const proj = String(p.data?.project || p.cardId || "Service");
        const name = p.data?.name && p.data.name !== proj ? ` / ${p.data.name}` : "";
        const url = p.data?.url ? ` · ${p.data.url}` : "";
        void surfaceForNotice({
          title: "Service docked",
          body: `${proj}${name}${url}`,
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
