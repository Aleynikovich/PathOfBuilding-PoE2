import { defineConfig } from "vite";
import react from "@vitejs/plugin-react";

// The port is the one src-tauri/tauri.conf.json opens in development
export default defineConfig({
  plugins: [react()],
  clearScreen: false,
  server: {
    port: 1420,
    strictPort: true,
    watch: { ignored: ["**/src-tauri/**", "**/engine/**", "**/target/**"] },
  },
  build: { target: "es2022", outDir: "dist", emptyOutDir: true },
});
