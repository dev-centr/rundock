import { JSX, Show, createResource } from "solid-js";
import { Card, isLive, loadIcon } from "../api";
import { cn } from "~/lib/utils";

/** The Rundock mark in the palette's copper (the app icon itself lives in src-tauri/icons). */
export function RundockMark(props: { size?: number; class?: string }) {
  const s = () => props.size ?? 28;
  return (
    <svg width={s()} height={s()} viewBox="0 0 1024 1024" aria-hidden="true" class={props.class}>
      <rect x="64" y="64" width="896" height="896" rx="208" fill="hsl(var(--copper))" />
      <path d="M440 290 L660 420 L440 550 Z" fill="hsl(var(--copper-ink))" stroke="hsl(var(--copper-ink))" stroke-width="40" stroke-linejoin="round" />
      <path
        d="M260 560 V676 Q260 740 324 740 H700 Q764 740 764 676 V560"
        fill="none"
        stroke="hsl(var(--copper-ink))"
        stroke-width="72"
        stroke-linecap="round"
        stroke-linejoin="round"
      />
    </svg>
  );
}

/** DevCentr's small mark: a hub with six satellites. From the DevCentr favicon. */
export function DevCentrMark(props: { class?: string }) {
  return (
    <svg viewBox="0 0 128 128" class={props.class} aria-hidden="true">
      <defs>
        <linearGradient id="devcentr-hub" x1="36" y1="36" x2="92" y2="92" gradientUnits="userSpaceOnUse">
          <stop offset="0%" stop-color="#5EEAD4" />
          <stop offset="100%" stop-color="#2DD4BF" />
        </linearGradient>
      </defs>
      <circle cx="64" cy="64" r="40" fill="none" stroke="#0F766E" stroke-width="4" opacity="0.4" />
      <circle cx="64" cy="20" r="12" fill="#2DD4BF" />
      <circle cx="98.78" cy="42" r="12" fill="#0F766E" />
      <circle cx="98.78" cy="86" r="12" fill="#2DD4BF" />
      <circle cx="64" cy="108" r="12" fill="#0F766E" />
      <circle cx="29.22" cy="86" r="12" fill="#2DD4BF" />
      <circle cx="29.22" cy="42" r="12" fill="#0F766E" />
      <circle cx="64" cy="64" r="12" fill="url(#devcentr-hub)" />
    </svg>
  );
}

const glyphs: Record<string, () => JSX.Element> = {
  server: () => (
    <>
      <rect x="5" y="5" width="22" height="9" rx="2.5" />
      <rect x="5" y="18" width="22" height="9" rx="2.5" />
      <circle cx="10" cy="9.5" r="1.4" fill="currentColor" stroke="none" />
      <circle cx="10" cy="22.5" r="1.4" fill="currentColor" stroke="none" />
      <path d="M15 9.5h8M15 22.5h8" />
    </>
  ),
  "folder-server": () => (
    <>
      <path d="M4 10.5a2.5 2.5 0 0 1 2.5-2.5h6l2.5 3h10.5a2.5 2.5 0 0 1 2.5 2.5v10a2.5 2.5 0 0 1-2.5 2.5h-19A2.5 2.5 0 0 1 4 23.5z" />
      <circle cx="16" cy="18.5" r="4.2" />
      <path d="M11.8 18.5h8.4M16 14.3c1.4 1.3 1.4 7.1 0 8.4M16 14.3c-1.4 1.3-1.4 7.1 0 8.4" />
    </>
  ),
  gui: () => (
    <>
      <rect x="4" y="6" width="24" height="20" rx="3" />
      <path d="M4 11.5h24" />
      <circle cx="8" cy="8.8" r="0.9" fill="currentColor" stroke="none" />
      <circle cx="11" cy="8.8" r="0.9" fill="currentColor" stroke="none" />
      <rect x="8" y="15" width="7" height="7" rx="1.2" />
      <path d="M18.5 16h5.5M18.5 19h5.5M18.5 22h3.5" />
    </>
  ),
  "cli-run": () => (
    <>
      <rect x="4" y="6" width="24" height="20" rx="3" />
      <path d="M9 13l4 3.5-4 3.5M15.5 21h7" />
    </>
  ),
};

const kindColor: Record<string, string> = {
  server: "text-kind-server",
  "folder-server": "text-kind-folder",
  gui: "text-kind-gui",
  "cli-run": "text-kind-run",
};

export function KindGlyph(props: { kind: string; size?: number }) {
  const g = () => glyphs[props.kind] ?? glyphs.server;
  return (
    <svg
      width={props.size ?? 28}
      height={props.size ?? 28}
      viewBox="0 0 32 32"
      fill="none"
      stroke="currentColor"
      stroke-width="1.8"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      {g()()}
    </svg>
  );
}

const iconCache = new Map<string, string | null>();

/** The card's own icon (file or URL), else the live site's favicon, else a local project favicon, else a kind glyph. */
export function CardIcon(props: { card: Card; size?: number }) {
  const size = () => props.size ?? 40;
  const [src] = createResource(
    () => {
      const c = props.card;
      const ready = c.status === "running";
      return {
        key: `${c.key}|${c.icon}|${c.cwd}|${c.worktree?.path ?? ""}|${isLive(c) ? c.url : ""}|${ready ? "ready" : c.status}`,
        c,
      };
    },
    async ({ key, c }) => {
      if (iconCache.has(key)) return iconCache.get(key) ?? null;
      let v: string | null = null;
      try {
        v = await loadIcon(c.icon ?? "", c.cwd ?? "", c.worktree?.path ?? "", c.url ?? "", isLive(c));
      } catch {
        v = null;
      }
      if (v !== null || c.status !== "starting") {
        iconCache.set(key, v);
      }
      return v;
    },
  );
  return (
    <div
      class={cn(
        "grid flex-none place-items-center rounded-[10px] border border-border-subtle bg-surface-2",
        kindColor[props.card.kind] ?? "text-kind-server",
      )}
      style={{ width: `${size()}px`, height: `${size()}px` }}
    >
      <Show when={src()} fallback={<KindGlyph kind={props.card.kind} size={Math.round(size() * 0.6)} />}>
        <img src={src()!} alt="" class="object-contain" width={Math.round(size() * 0.66)} height={Math.round(size() * 0.66)} />
      </Show>
    </div>
  );
}
