import { defineConfig } from "astro/config";

// Static output: plain HTML and CSS, served by Cloudflare at heyyappy.com.
export default defineConfig({
  site: "https://heyyappy.com",
  output: "static",
  build: { inlineStylesheets: "auto" },
});
