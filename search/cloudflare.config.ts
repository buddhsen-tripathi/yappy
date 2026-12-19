import { bindings, defineConfig } from "cf/config";

export default defineConfig({
  worker: {
    name: "heyyappy-search",
    compatibilityDate: "2026-12-01",
    entrypoint: "./src/index.js",
    domains: ["search.heyyappy.com"],
    // One way in: the custom domain.
    workersDev: false,
    previewUrls: false,
    // No request logs or traces, so no query string is ever written down.
    observability: { enabled: false },
    logpush: false,
    env: {
      TINYFISH_API_KEY: bindings.secret(),
      // Per Cloudflare location, shared by everyone: 30 searches a minute.
      // Results for a day, under a hash of the query; the bucket's lifecycle rule deletes them after one day.
      CACHE: bindings.r2({ name: "yappy-search-cache" }),
      SEARCH_LIMIT: bindings.rateLimit({ namespace: "1701", simple: { limit: 30, period: 60 } }),
    },
  },
});
