import animate from "tailwindcss-animate";

const hsl = (v) => `hsl(var(--${v}) / <alpha-value>)`;

/** @type {import('tailwindcss').Config} */
export default {
  darkMode: ["class"],
  content: ["./index.html", "./src/**/*.{js,ts,jsx,tsx}"],
  theme: {
    extend: {
      fontFamily: {
        sans: ['"Segoe UI Variable Text"', '"Segoe UI"', "system-ui", "-apple-system", "sans-serif"],
        display: ['"Segoe UI Variable Display"', '"Segoe UI"', "system-ui", "sans-serif"],
        mono: ['"Cascadia Mono"', '"Cascadia Code"', "Consolas", "ui-monospace", "monospace"],
      },
      colors: {
        border: hsl("border"),
        input: hsl("input"),
        ring: hsl("ring"),
        background: hsl("background"),
        foreground: hsl("foreground"),
        primary: { DEFAULT: hsl("primary"), foreground: hsl("primary-foreground") },
        secondary: { DEFAULT: hsl("secondary"), foreground: hsl("secondary-foreground") },
        destructive: { DEFAULT: hsl("destructive"), foreground: hsl("destructive-foreground") },
        muted: { DEFAULT: hsl("muted"), foreground: hsl("muted-foreground") },
        accent: { DEFAULT: hsl("accent"), foreground: hsl("accent-foreground") },
        popover: { DEFAULT: hsl("popover"), foreground: hsl("popover-foreground") },
        card: { DEFAULT: hsl("card"), foreground: hsl("card-foreground") },
        surface: { 0: hsl("surface-0"), 1: hsl("surface-1"), 2: hsl("surface-2"), 3: hsl("surface-3") },
        toolbar: {
          1: hsl("toolbar-1"),
          "1-border": hsl("toolbar-1-border"),
          2: hsl("toolbar-2"),
          "2-border": hsl("toolbar-2-border"),
          "2-accent": hsl("toolbar-2-accent"),
          3: hsl("toolbar-3"),
          "3-border": hsl("toolbar-3-border"),
          "3-accent": hsl("toolbar-3-accent"),
        },
        "border-subtle": hsl("border-subtle"),
        "border-strong": hsl("border-strong"),
        link: { DEFAULT: hsl("link"), hover: hsl("link-hover") },
        status: {
          running: hsl("status-running"),
          paused: hsl("status-paused"),
          stopped: hsl("status-stopped"),
          push: hsl("status-push"),
          error: hsl("status-error"),
        },
        kind: {
          server: hsl("kind-server"),
          folder: hsl("kind-folder"),
          gui: hsl("kind-gui"),
          run: hsl("kind-run"),
        },
        terminal: { DEFAULT: hsl("terminal"), foreground: hsl("terminal-foreground"), muted: hsl("terminal-muted") },
      },
      borderRadius: {
        lg: "var(--radius)",
        md: "calc(var(--radius) - 2px)",
        sm: "calc(var(--radius) - 4px)",
      },
      boxShadow: {
        tile: "0 1px 0 hsl(var(--shadow-color) / 0.06), 0 1px 3px hsl(var(--shadow-color) / 0.08)",
        lift: "0 2px 0 hsl(var(--shadow-color) / 0.05), 0 8px 24px -8px hsl(var(--shadow-color) / 0.22)",
      },
      keyframes: {
        pulse_dot: { "50%": { opacity: "0.35" } },
      },
      animation: {
        "pulse-dot": "pulse_dot 1.2s ease-in-out infinite",
      },
    },
  },
  plugins: [animate],
};
