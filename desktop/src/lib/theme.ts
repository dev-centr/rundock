// Light/dark theme. The OS theme (prefers-color-scheme) is the default; the
// header toggle sets a manual override. When the OS theme changes, the override
// is cleared so the app follows the new system theme. There is no "System"
// option: following the system is simply what happens without an override.
// Keep in sync with public/theme-boot.js.
import { createSignal } from "solid-js";

export type Theme = "light" | "dark";
const KEY = "rundock-theme";
const media = window.matchMedia("(prefers-color-scheme: dark)");
const systemTheme = (): Theme => (media.matches ? "dark" : "light");

function readOverride(system: Theme): Theme | null {
  try {
    const saved = JSON.parse(localStorage.getItem(KEY) ?? "null");
    if (saved && saved.system === system && (saved.theme === "light" || saved.theme === "dark")) return saved.theme;
  } catch {
    /* ignore */
  }
  localStorage.removeItem(KEY);
  return null;
}

const [system, setSystem] = createSignal<Theme>(systemTheme());
const [override, setOverride] = createSignal<Theme | null>(readOverride(systemTheme()));

export const theme = (): Theme => override() ?? system();
export const isOverridden = () => override() !== null;

function apply() {
  const t = theme();
  document.documentElement.classList.toggle("dark", t === "dark");
  document.documentElement.style.colorScheme = t;
}

export function toggleTheme() {
  const next: Theme = theme() === "dark" ? "light" : "dark";
  if (next === system()) {
    setOverride(null);
    localStorage.removeItem(KEY);
  } else {
    setOverride(next);
    localStorage.setItem(KEY, JSON.stringify({ theme: next, system: system() }));
  }
  apply();
}

let started = false;
export function initTheme() {
  apply();
  if (started) return;
  started = true;
  media.addEventListener("change", () => {
    setSystem(systemTheme());
    setOverride(null);
    localStorage.removeItem(KEY);
    apply();
  });
}
