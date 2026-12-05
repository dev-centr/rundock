/** HSL triplets stored the way the stylesheet uses them: "H S% L%". */

export interface Hsl {
  h: number;
  s: number;
  l: number;
}

export function clamp(n: number, min: number, max: number): number {
  return Math.min(max, Math.max(min, n));
}

export function wrapHue(h: number): number {
  return ((h % 360) + 360) % 360;
}

function round1(n: number): number {
  return Math.round(n * 10) / 10;
}

export function fmt(c: Hsl): string {
  const h = round1(wrapHue(c.h));
  const s = round1(clamp(c.s, 0, 100));
  const l = round1(clamp(c.l, 0, 100));
  const num = (v: number) => (Number.isInteger(v) ? String(v) : v.toFixed(1));
  return `${num(h)} ${num(s)}% ${num(l)}%`;
}

const HSL_RE = /^(-?\d+(?:\.\d+)?)\s+(-?\d+(?:\.\d+)?)%\s+(-?\d+(?:\.\d+)?)%$/;

export function parseHsl(value: string): Hsl {
  const m = value.trim().match(HSL_RE);
  if (!m) return { h: 0, s: 0, l: 50 };
  return { h: Number(m[1]), s: Number(m[2]), l: Number(m[3]) };
}

export function isHslTriplet(value: string): boolean {
  return HSL_RE.test(value.trim());
}

/** `#rgb`, `#rrggbb`, or `#rrggbbaa`. Returns null when the text is not a color. */
export function parseHex(input: string): Hsl | null {
  let h = input.trim().replace(/^#/, "");
  if (h.length === 3) h = h.split("").map((c) => c + c).join("");
  if (h.length === 8) h = h.slice(0, 6);
  if (!/^[0-9a-fA-F]{6}$/.test(h)) return null;
  const r = parseInt(h.slice(0, 2), 16) / 255;
  const g = parseInt(h.slice(2, 4), 16) / 255;
  const b = parseInt(h.slice(4, 6), 16) / 255;
  const max = Math.max(r, g, b);
  const min = Math.min(r, g, b);
  const l = (max + min) / 2;
  if (max === min) return { h: 0, s: 0, l: l * 100 };
  const d = max - min;
  const s = l > 0.5 ? d / (2 - max - min) : d / (max + min);
  let hue: number;
  switch (max) {
    case r:
      hue = (g - b) / d + (g < b ? 6 : 0);
      break;
    case g:
      hue = (b - r) / d + 2;
      break;
    default:
      hue = (r - g) / d + 4;
  }
  return { h: (hue / 6) * 360, s: s * 100, l: l * 100 };
}

export function hslToRgb(c: Hsl): [number, number, number] {
  const h = wrapHue(c.h) / 360;
  const s = clamp(c.s, 0, 100) / 100;
  const l = clamp(c.l, 0, 100) / 100;
  if (s === 0) {
    const v = Math.round(l * 255);
    return [v, v, v];
  }
  const q = l < 0.5 ? l * (1 + s) : l + s - l * s;
  const p = 2 * l - q;
  const hue = (t: number) => {
    let x = t;
    if (x < 0) x += 1;
    if (x > 1) x -= 1;
    if (x < 1 / 6) return p + (q - p) * 6 * x;
    if (x < 1 / 2) return q;
    if (x < 2 / 3) return p + (q - p) * (2 / 3 - x) * 6;
    return p;
  };
  const ch = (t: number) => Math.round(hue(t) * 255);
  return [ch(h + 1 / 3), ch(h), ch(h - 1 / 3)];
}

export function hslToHex(c: Hsl): string {
  return (
    "#" +
    hslToRgb(c)
      .map((n) => n.toString(16).padStart(2, "0"))
      .join("")
  );
}

function channel(v: number): number {
  const s = v / 255;
  return s <= 0.04045 ? s / 12.92 : ((s + 0.055) / 1.055) ** 2.4;
}

export function luminance(c: Hsl): number {
  const [r, g, b] = hslToRgb(c);
  return 0.2126 * channel(r) + 0.7152 * channel(g) + 0.0722 * channel(b);
}

/** WCAG contrast ratio. 1 is identical, 21 is black on white. */
export function contrastRatio(a: Hsl, b: Hsl): number {
  const l1 = luminance(a);
  const l2 = luminance(b);
  const hi = Math.max(l1, l2);
  const lo = Math.min(l1, l2);
  return (hi + 0.05) / (lo + 0.05);
}

/** Walk lightness until every background clears `min`, staying as close to `start` as that allows. */
export function firstPassing(start: Hsl, backgrounds: Hsl[], min: number, toward: "darker" | "lighter"): Hsl {
  const step = toward === "darker" ? -0.4 : 0.4;
  let current: Hsl = { h: wrapHue(start.h), s: clamp(start.s, 0, 100), l: clamp(start.l, 0, 100) };
  for (let i = 0; i < 260; i++) {
    if (backgrounds.every((bg) => contrastRatio(current, bg) >= min)) return current;
    const next = current.l + step;
    if (next < 0 || next > 100) return current;
    current = { ...current, l: next };
  }
  return current;
}

/** Near-white or near-black ink, whichever reads on `bg`, nudged until it clears 4.5:1. */
export function inkFor(bg: Hsl): Hsl {
  const white: Hsl = { h: bg.h, s: Math.min(bg.s, 12), l: 98 };
  const black: Hsl = { h: bg.h, s: Math.min(bg.s, 16), l: 8 };
  const pick = contrastRatio(white, bg) >= contrastRatio(black, bg) ? white : black;
  if (contrastRatio(pick, bg) >= 4.5) return pick;
  return firstPassing(pick, [bg], 4.5, pick === white ? "lighter" : "darker");
}
