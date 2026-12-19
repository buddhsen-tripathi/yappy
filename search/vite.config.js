import { cloudflare } from "@cloudflare/vite-plugin";
import { defineConfig } from "vite";

// Build tool for `cf build` and `cf dev`; the Worker itself has no dependencies.
export default defineConfig({
  plugins: [cloudflare()],
});
