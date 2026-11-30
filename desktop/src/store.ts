// App state. The engine's /v1/state is the source of truth; SSE events (relayed
// by the Rust side as `rundock://event`) only trigger a debounced refetch.
import { createSignal } from "solid-js";
import { listen } from "@tauri-apps/api/event";
import { Card, EngineStatus, ensureEngine, getState } from "./api";

export type Conn = "connecting" | "connected" | "reconnecting" | "offline";

const [cards, setCards] = createSignal<Card[]>([]);
const [fetchedAt, setFetchedAt] = createSignal(Date.now());
const [conn, setConn] = createSignal<Conn>("connecting");
const [engine, setEngine] = createSignal<EngineStatus | null>(null);
const [lastError, setLastError] = createSignal<string | null>(null);
const [now, setNow] = createSignal(Date.now());
const [eventTick, setEventTick] = createSignal(0);

export { cards, fetchedAt, conn, engine, lastError, now, eventTick };

let timer: number | undefined;
let inflight = false;
let again = false;

export async function refresh(): Promise<void> {
  if (inflight) {
    again = true;
    return;
  }
  inflight = true;
  try {
    const s = await getState();
    setCards(s.cards ?? []);
    setFetchedAt(Date.now());
    setConn("connected");
    setLastError(null);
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

// While the window is open the user wants the dock: if the engine went away
// (stopped, crashed, updated), start it again after a short grace period.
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

export async function startLive(): Promise<void> {
  if (started) return;
  started = true;
  window.setInterval(() => setNow(Date.now()), 1000);
  await listen<unknown>("rundock://event", () => {
    setEventTick((n) => n + 1);
    queueRefresh();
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
