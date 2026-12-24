import { createEffect, onCleanup, onMount } from "solid-js";
import { LiquidGlass, type GlassConfig } from "@ybouane/liquidglass";
import { theme, themeVersion, type ThemeMode } from "~/lib/theme";
import { glassStyle, type GlassStyle } from "~/store";

function glassConfig(style: GlassStyle, mode: ThemeMode): Partial<GlassConfig> {
  if (style === "glass") {
    return {
      blurAmount: 0.04,
      refraction: 0.68,
      chromAberration: 0.05,
      edgeHighlight: 0.24,
      specular: 0.22,
      fresnel: 0.85,
      cornerRadius: 0,
      zRadius: 18,
      opacity: 0.72,
      saturation: 0.14,
      tintStrength: 0.12,
      brightness: mode === "dark" ? -0.04 : 0.04,
      shadowOpacity: 0,
      shadowSpread: 0,
      shadowOffsetY: 0,
    };
  }
  if (style === "dark") {
    return {
      blurAmount: 0.34,
      refraction: 0.45,
      chromAberration: 0.03,
      edgeHighlight: 0.14,
      specular: 0.12,
      fresnel: 0.68,
      cornerRadius: 0,
      zRadius: 16,
      opacity: 0.86,
      saturation: 0.06,
      tintStrength: 0.04,
      brightness: -0.34,
      shadowOpacity: 0,
      shadowSpread: 0,
      shadowOffsetY: 0,
    };
  }
  return {
    blurAmount: 0.42,
    refraction: 0.36,
    chromAberration: 0.02,
    edgeHighlight: 0.16,
    specular: 0.1,
    fresnel: 0.55,
    cornerRadius: 0,
    zRadius: 16,
    opacity: 0.78,
    saturation: 0.08,
    tintStrength: 0.08,
    brightness: mode === "dark" ? 0.06 : 0.14,
    shadowOpacity: 0,
    shadowSpread: 0,
    shadowOffsetY: 0,
  };
}

function readHslTriplet(style: CSSStyleDeclaration, name: string, fallback: string): string {
  const raw = style.getPropertyValue(name).trim() || fallback;
  const parts = raw.split(/\s+/);
  if (parts.length >= 3) {
    return `${parts[0]}, ${parts[1]}, ${parts[2]}`;
  }
  return fallback.replace(/\s+/g, ", ");
}

/**
 * Renders a `@ybouane/liquidglass` WebGL refraction/frosted-glass layer inside
 * the top header or bottom footer bar. Falls back seamlessly to `.rundock-glass-bar`
 * CSS backdrop blur if WebGL initialization is unavailable.
 */
export default function LiquidGlassBar(props: { edge: "top" | "bottom" }) {
  let hostEl: HTMLDivElement | undefined;
  let bgCanvas: HTMLCanvasElement | undefined;
  let glassEl: HTMLDivElement | undefined;
  let instance: LiquidGlass | null = null;
  let disposed = false;
  let resizeRaf = 0;

  const paintBackdrop = (style: GlassStyle, mode: ThemeMode) => {
    if (!hostEl || !bgCanvas) return;
    const rect = hostEl.getBoundingClientRect();
    const cssW = Math.max(1, Math.round(rect.width || window.innerWidth || 1200));
    const cssH = Math.max(1, Math.round(rect.height || 48));
    const dpr = Math.min(window.devicePixelRatio || 1, 2);
    const pxW = Math.max(1, Math.round(cssW * dpr));
    const pxH = Math.max(1, Math.round(cssH * dpr));
    if (bgCanvas.width !== pxW || bgCanvas.height !== pxH) {
      bgCanvas.width = pxW;
      bgCanvas.height = pxH;
    }

    const ctx = bgCanvas.getContext("2d");
    if (!ctx) return;

    const styles = getComputedStyle(document.documentElement);
    const effectiveDark = style === "dark" || mode === "dark";
    const s0 = style === "dark" ? "25, 14%, 10%" : readHslTriplet(styles, "--surface-0", mode === "dark" ? "25 12% 8%" : "40 33% 95%");
    const s1 = style === "dark" ? "26, 12%, 14%" : readHslTriplet(styles, "--surface-1", mode === "dark" ? "26 11% 11.5%" : "40 40% 98.5%");
    const s2 = style === "dark" ? "26, 10%, 19%" : readHslTriplet(styles, "--surface-2", mode === "dark" ? "26 10% 16%" : "38 24% 91%");
    const copper = readHslTriplet(styles, "--copper", effectiveDark ? "22 72% 60%" : "18 62% 38%");
    const paused = readHslTriplet(styles, "--status-paused", effectiveDark ? "210 52% 74%" : "212 40% 36%");

    const winH = Math.max(cssH, window.innerHeight || 800);
    const offsetY = props.edge === "bottom" ? winH - cssH : 0;

    ctx.save();
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    ctx.clearRect(0, 0, cssW, cssH);

    // Base fill tuned per glass preset.
    const baseAlpha =
      style === "dark" ? 0.72 : style === "glass" ? (mode === "dark" ? 0.32 : 0.34) : mode === "dark" ? 0.56 : 0.64;
    ctx.fillStyle = `hsla(${s0}, ${baseAlpha})`;
    ctx.fillRect(0, 0, cssW, cssH);

    // Matching top-left radial gradient slice projected into window coordinates.
    const tlRadius = Math.max(cssW * 0.72, winH * 0.62);
    const tl = ctx.createRadialGradient(0, -offsetY, 0, 0, -offsetY, tlRadius);
    if (effectiveDark) {
      tl.addColorStop(0, `hsla(${copper}, ${style === "glass" ? 0.28 : style === "dark" ? 0.2 : 0.22})`);
      tl.addColorStop(0.38, `hsla(${s2}, ${style === "glass" ? 0.3 : 0.42})`);
      tl.addColorStop(0.7, `hsla(${s0}, 0)`);
    } else {
      tl.addColorStop(0, `hsla(${copper}, ${style === "glass" ? 0.18 : 0.14})`);
      tl.addColorStop(0.38, `hsla(${s1}, ${style === "glass" ? 0.36 : 0.58})`);
      tl.addColorStop(0.7, `hsla(${s0}, 0)`);
    }
    ctx.fillStyle = tl;
    ctx.fillRect(0, 0, cssW, cssH);

    // Matching bottom-right atmospheric depth slice.
    const brRadius = Math.max(cssW * 0.68, winH * 0.58);
    const br = ctx.createRadialGradient(cssW, winH - offsetY, 0, cssW, winH - offsetY, brRadius);
    if (effectiveDark) {
      br.addColorStop(0, `hsla(${paused}, ${style === "glass" ? 0.18 : 0.14})`);
      br.addColorStop(0.72, `hsla(${s0}, 0)`);
    } else {
      br.addColorStop(0, `hsla(${s2}, ${style === "glass" ? 0.36 : 0.58})`);
      br.addColorStop(0.72, `hsla(${s0}, 0)`);
    }
    ctx.fillStyle = br;
    ctx.fillRect(0, 0, cssW, cssH);

    // Subtle soft horizontal sheen ribbon so bevel refraction and Fresnel remain visible.
    const ribbon = ctx.createLinearGradient(0, 0, cssW, cssH);
    if (style === "glass") {
      if (effectiveDark) {
        ribbon.addColorStop(0, "rgba(255, 255, 255, 0.12)");
        ribbon.addColorStop(0.35, "rgba(255, 255, 255, 0.03)");
        ribbon.addColorStop(0.65, `hsla(${copper}, 0.09)`);
        ribbon.addColorStop(1, "rgba(255, 255, 255, 0.08)");
      } else {
        ribbon.addColorStop(0, "rgba(255, 255, 255, 0.54)");
        ribbon.addColorStop(0.4, "rgba(255, 255, 255, 0.16)");
        ribbon.addColorStop(0.72, `hsla(${copper}, 0.07)`);
        ribbon.addColorStop(1, "rgba(255, 255, 255, 0.38)");
      }
    } else if (effectiveDark) {
      ribbon.addColorStop(0, "rgba(255, 255, 255, 0.05)");
      ribbon.addColorStop(0.35, "rgba(255, 255, 255, 0.015)");
      ribbon.addColorStop(0.65, `hsla(${copper}, 0.05)`);
      ribbon.addColorStop(1, "rgba(255, 255, 255, 0.035)");
    } else {
      ribbon.addColorStop(0, "rgba(255, 255, 255, 0.42)");
      ribbon.addColorStop(0.4, "rgba(255, 255, 255, 0.12)");
      ribbon.addColorStop(0.72, `hsla(${copper}, 0.05)`);
      ribbon.addColorStop(1, "rgba(255, 255, 255, 0.28)");
    }
    ctx.fillStyle = ribbon;
    ctx.fillRect(0, 0, cssW, cssH);

    ctx.restore();
  };

  const syncVisuals = (style: GlassStyle, mode: ThemeMode) => {
    paintBackdrop(style, mode);
    if (glassEl) {
      glassEl.dataset.config = JSON.stringify(glassConfig(style, mode));
    }
    if (instance && bgCanvas) {
      instance.markChanged(bgCanvas);
    }
  };

  onMount(() => {
    if (!hostEl || !bgCanvas || !glassEl) return;
    syncVisuals(glassStyle(), theme());

    const ro = new ResizeObserver(() => {
      if (resizeRaf) window.cancelAnimationFrame(resizeRaf);
      resizeRaf = window.requestAnimationFrame(() => {
        resizeRaf = 0;
        syncVisuals(glassStyle(), theme());
      });
    });
    ro.observe(hostEl);

    void LiquidGlass.init({
      root: hostEl,
      glassElements: [glassEl],
    })
      .then((inst) => {
        if (disposed) {
          inst.destroy();
          return;
        }
        instance = inst;
        if (bgCanvas) inst.markChanged(bgCanvas);
      })
      .catch(() => {
        // Headless or software-disabled WebGL falls back cleanly to CSS frosted/dark glass.
      });

    onCleanup(() => {
      disposed = true;
      ro.disconnect();
      if (resizeRaf) window.cancelAnimationFrame(resizeRaf);
      instance?.destroy();
      instance = null;
    });
  });

  createEffect(() => {
    themeVersion();
    const style = glassStyle();
    const mode = theme();
    if (hostEl && bgCanvas && glassEl) {
      syncVisuals(style, mode);
    }
  });

  return (
    <div
      ref={(el) => (hostEl = el)}
      class="pointer-events-none absolute inset-0 -z-10 overflow-hidden"
      data-testid={`liquid-glass-${props.edge}`}
      aria-hidden="true"
    >
      <canvas ref={(el) => (bgCanvas = el)} class="pointer-events-none absolute inset-0 h-full w-full" aria-hidden="true" />
      <div ref={(el) => (glassEl = el)} class="pointer-events-none absolute inset-0" />
    </div>
  );
}
