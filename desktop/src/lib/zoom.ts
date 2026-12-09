import { createSignal } from "solid-js";
import { setZoom } from "../api";

const STORAGE = "rundock-zoom";
const MIN_ZOOM = 0.5;
const MAX_ZOOM = 2.0;
const STEP = 0.1;

function clampZoom(value: number): number {
  if (!Number.isFinite(value)) return 1;
  const rounded = Math.round(value * 10) / 10;
  return Math.min(MAX_ZOOM, Math.max(MIN_ZOOM, rounded));
}

function loadZoom(): number {
  try {
    const raw = window.localStorage.getItem(STORAGE);
    return raw ? clampZoom(Number(raw)) : 1;
  } catch {
    return 1;
  }
}

const [zoom, setZoomSignal] = createSignal<number>(loadZoom());

export { zoom };

function apply(next: number) {
  const clamped = clampZoom(next);
  setZoomSignal(clamped);
  try {
    if (clamped === 1) window.localStorage.removeItem(STORAGE);
    else window.localStorage.setItem(STORAGE, String(clamped));
  } catch {
    // ignore storage errors
  }
  void setZoom(clamped).catch(() => {});
}

export function initZoom() {
  const current = zoom();
  if (current !== 1) {
    void setZoom(current).catch(() => {});
  }
}

export function zoomIn() {
  apply(zoom() + STEP);
}

export function zoomOut() {
  apply(zoom() - STEP);
}

export function resetZoom() {
  apply(1);
}
