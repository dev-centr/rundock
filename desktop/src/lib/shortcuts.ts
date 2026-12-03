import { createSignal } from "solid-js";

/** One key plus the modifiers held with it. Stored and matched, then drawn as keycaps. */
export type KeyCombo = {
  key: string;
  ctrl?: boolean;
  alt?: boolean;
  shift?: boolean;
  meta?: boolean;
};

export type ShortcutId = "find" | "back" | "forward";

export const shortcutDefs: { id: ShortcutId; label: string; detail: string }[] = [
  { id: "find", label: "Find", detail: "Focus the find field and select its text." },
  { id: "back", label: "Back", detail: "Go up to the home page." },
  { id: "forward", label: "Forward", detail: "Return to the card or Engine page you stepped up from." },
];

const defaults: Record<ShortcutId, KeyCombo> = {
  find: { ctrl: true, key: "f" },
  back: { alt: true, key: "ArrowLeft" },
  forward: { alt: true, key: "ArrowRight" },
};

const STORAGE = "rundock-shortcuts";

const namedKey: Record<string, string> = {
  ArrowLeft: "←",
  ArrowRight: "→",
  ArrowUp: "↑",
  ArrowDown: "↓",
  Escape: "Esc",
  Enter: "Enter",
  " ": "Space",
  Tab: "Tab",
  Backspace: "⌫",
  Delete: "Del",
  Home: "Home",
  End: "End",
  PageUp: "PgUp",
  PageDown: "PgDn",
};

function isCombo(value: unknown): value is KeyCombo {
  if (!value || typeof value !== "object") return false;
  const key = (value as KeyCombo).key;
  return typeof key === "string" && key.length > 0 && !["Control", "Alt", "Shift", "Meta"].includes(key);
}

function normalize(combo: KeyCombo): KeyCombo {
  const key = combo.key.length === 1 ? combo.key.toLowerCase() : combo.key;
  return {
    key,
    ctrl: combo.ctrl || undefined,
    alt: combo.alt || undefined,
    shift: combo.shift || undefined,
    meta: combo.meta || undefined,
  };
}

function load(): Record<ShortcutId, KeyCombo> {
  try {
    const raw = JSON.parse(localStorage.getItem(STORAGE) ?? "null") as unknown;
    if (!raw || typeof raw !== "object") return { ...defaults };
    const next = { ...defaults };
    for (const id of Object.keys(defaults) as ShortcutId[]) {
      const saved = (raw as Record<string, unknown>)[id];
      if (isCombo(saved)) next[id] = normalize(saved);
    }
    return next;
  } catch {
    return { ...defaults };
  }
}

const [shortcuts, setShortcuts] = createSignal<Record<ShortcutId, KeyCombo>>(load());
const [recording, setRecording] = createSignal<ShortcutId | null>(null);
const [shortcutNotice, setShortcutNotice] = createSignal<string | null>(null);

export { shortcuts, recording, shortcutNotice };

function persist(next: Record<ShortcutId, KeyCombo>) {
  setShortcuts(next);
  localStorage.setItem(STORAGE, JSON.stringify(next));
}

export function sameCombo(a: KeyCombo, b: KeyCombo): boolean {
  return a.key === b.key && !!a.ctrl === !!b.ctrl && !!a.alt === !!b.alt && !!a.shift === !!b.shift && !!a.meta === !!b.meta;
}

export function keycapLabels(combo: KeyCombo): string[] {
  const parts: string[] = [];
  if (combo.ctrl) parts.push("Ctrl");
  if (combo.alt) parts.push("Alt");
  if (combo.shift) parts.push("Shift");
  if (combo.meta) parts.push("Win");
  parts.push(combo.key.length === 1 ? combo.key.toUpperCase() : (namedKey[combo.key] ?? combo.key));
  return parts;
}

/** Rough width of the keycap row, so the find field can pad past it. */
export function keycapRowWidth(combo: KeyCombo): number {
  let width = 8;
  for (const label of keycapLabels(combo)) {
    width += Math.max(24, 14 + label.length * 7) + 4;
  }
  return width;
}

/** Value for aria-keyshortcuts. */
export function ariaKeyshortcuts(combo: KeyCombo): string {
  const parts: string[] = [];
  if (combo.ctrl) parts.push("Control");
  if (combo.alt) parts.push("Alt");
  if (combo.shift) parts.push("Shift");
  if (combo.meta) parts.push("Meta");
  parts.push(combo.key.length === 1 ? combo.key.toUpperCase() : combo.key);
  return parts.join("+");
}

export function eventMatches(e: KeyboardEvent, combo: KeyCombo): boolean {
  const key = e.key.length === 1 ? e.key.toLowerCase() : e.key;
  if (key !== combo.key) return false;
  return !!e.ctrlKey === !!combo.ctrl && !!e.altKey === !!combo.alt && !!e.shiftKey === !!combo.shift && !!e.metaKey === !!combo.meta;
}

export function beginRecording(id: ShortcutId) {
  setShortcutNotice(null);
  setRecording(id);
}

export function cancelRecording() {
  setRecording(null);
  setShortcutNotice(null);
}

export function resetShortcuts() {
  setShortcuts({ ...defaults });
  localStorage.removeItem(STORAGE);
  setRecording(null);
  setShortcutNotice(null);
}

function comboFromEvent(e: KeyboardEvent): KeyCombo | null {
  if (["Control", "Alt", "Shift", "Meta"].includes(e.key)) return null;
  return normalize({
    key: e.key,
    ctrl: e.ctrlKey,
    alt: e.altKey,
    shift: e.shiftKey,
    meta: e.metaKey,
  });
}

function assignShortcut(id: ShortcutId, combo: KeyCombo): string | null {
  if (!combo.ctrl && !combo.alt && !combo.shift && !combo.meta) {
    return "Include Ctrl, Alt, Shift, or the Windows key.";
  }
  const current = shortcuts();
  for (const other of Object.keys(current) as ShortcutId[]) {
    if (other !== id && sameCombo(current[other], combo)) {
      const label = shortcutDefs.find((d) => d.id === other)?.label ?? other;
      return `That combination is already ${label}.`;
    }
  }
  persist({ ...current, [id]: combo });
  return null;
}

/**
 * While a shortcut is being redefined, swallow the next combination.
 * "wait" means keep listening (a modifier, or a rejected combo). "handled" means the edit ended or Esc cancelled it.
 */
export function captureShortcutEvent(e: KeyboardEvent): "handled" | "wait" | "none" {
  const id = recording();
  if (!id) return "none";
  if (e.repeat) return "wait";
  if (e.key === "Escape" && !e.ctrlKey && !e.altKey && !e.shiftKey && !e.metaKey) {
    cancelRecording();
    return "handled";
  }
  const combo = comboFromEvent(e);
  if (!combo) return "wait";
  const err = assignShortcut(id, combo);
  if (err) {
    setShortcutNotice(err);
    return "wait";
  }
  setShortcutNotice(null);
  setRecording(null);
  return "handled";
}
