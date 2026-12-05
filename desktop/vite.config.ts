import path from "node:path";
import { defineConfig } from "vite";
import solid from "vite-plugin-solid";

// Tauri expects a fixed dev port and its own error output.
export default defineConfig({
  plugins: [solid()],
  clearScreen: false,
  resolve: {
    alias: {
      "~": path.resolve(__dirname, "./src"),
      "@devcentr/theme-engine": path.resolve(__dirname, "../theme-engine/src/index.ts"),
    },
  },
  optimizeDeps: { exclude: ["@devcentr/theme-engine"] },
  server: { port: 1420, strictPort: true },
  build: { target: "es2021", outDir: "dist", emptyOutDir: true },
});
