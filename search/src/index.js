// search.heyyappy.com: GET /search?q=<query> returns {"results":[{"title","url","snippet"}]}.
// The query goes to TinyFish Search with our key and nothing else.
// Results are kept for a day in R2 under a hash of the query, so a repeat search costs nothing upstream.
// Nothing here logs the query or the caller's IP, and nothing about the caller is stored.

export const UPSTREAM = "https://api.search.tinyfish.ai";
export const MAX_QUERY_LENGTH = 300;
export const MAX_RESULTS = 5;
export const UPSTREAM_TIMEOUT_MS = 8000;
export const CACHE_TTL_MS = 24 * 60 * 60 * 1000;

// One shared rate-limit key, so the limiter never sees who is asking.
const RATE_LIMIT_KEY = "search";

export default {
  async fetch(request, env, ctx) {
    return handle(request, env, { waitUntil: (p) => ctx.waitUntil(p) });
  },
};

/**
 * Answers one request. `options.fetch` and `options.timeoutMs` exist for tests.
 * @param {Request} request
 * @param {{ TINYFISH_API_KEY?: string, SEARCH_LIMIT?: { limit(o: { key: string }): Promise<{ success: boolean }> }, CACHE?: R2Bucket }} env
 * @param {{ fetch?: typeof fetch, timeoutMs?: number, now?: () => number, waitUntil?: (p: Promise<unknown>) => void }} [options]
 */
export async function handle(request, env, options = {}) {
  const upstreamFetch = options.fetch ?? fetch;
  const timeoutMs = options.timeoutMs ?? UPSTREAM_TIMEOUT_MS;
  const now = options.now ?? Date.now;
  const waitUntil = options.waitUntil ?? (() => {});

  if (request.method !== "GET") {
    return json({ error: "method not allowed" }, 405, { Allow: "GET" });
  }
  const url = new URL(request.url);
  if (url.pathname !== "/search") {
    return json({ error: "not found" }, 404);
  }

  const query = (url.searchParams.get("q") ?? "").trim();
  if (query.length === 0) {
    return json({ error: "empty query" }, 400);
  }
  // Counted in Unicode code points, the same way the app counts.
  if ([...query].length > MAX_QUERY_LENGTH) {
    return json({ error: "query too long" }, 400);
  }

  const cacheKey = env?.CACHE ? await cacheKeyFor(query) : null;
  if (cacheKey) {
    const cached = await readCache(env.CACHE, cacheKey, now());
    if (cached) return json({ results: cached }, 200);
  }

  const key = env?.TINYFISH_API_KEY;
  if (!key) {
    return json({ error: "search unavailable" }, 503);
  }

  if (env.SEARCH_LIMIT) {
    const { success } = await env.SEARCH_LIMIT.limit({ key: RATE_LIMIT_KEY });
    if (!success) {
      return json({ error: "too many searches" }, 429, { "Retry-After": "60" });
    }
  }

  let body;
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  try {
    // A new request with only these headers: nothing from the caller is forwarded.
    const upstream = await upstreamFetch(`${UPSTREAM}?query=${encodeURIComponent(query)}`, {
      method: "GET",
      headers: { "X-API-Key": key, Accept: "application/json" },
      signal: controller.signal,
    });
    if (upstream.status !== 200) {
      return json({ error: "search failed" }, 502);
    }
    body = await upstream.json();
  } catch {
    return json({ error: "search failed" }, 502);
  } finally {
    clearTimeout(timer);
  }

  const results = pickResults(body);
  if (cacheKey) {
    const stored = env.CACHE.put(cacheKey, JSON.stringify(results), {
      customMetadata: { at: String(now()) },
    }).catch(() => {});
    waitUntil(stored);
  }
  return json({ results }, 200);
}

/** Same query, same entry: case and spacing don't matter. Hashed, so no query is readable in the bucket. */
export async function cacheKeyFor(query) {
  const normalized = query.toLowerCase().split(/\s+/).filter(Boolean).join(" ");
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(normalized));
  return "q/" + [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

/** Cached results younger than a day, or null. The bucket also deletes them after a day. */
async function readCache(bucket, cacheKey, nowMs) {
  try {
    const object = await bucket.get(cacheKey);
    if (!object) return null;
    const at = Number(object.customMetadata?.at);
    if (!Number.isFinite(at) || nowMs - at >= CACHE_TTL_MS) return null;
    const results = await object.json();
    return Array.isArray(results) ? results : null;
  } catch {
    return null;
  }
}

/** The first five results with a title and an http(s) URL, reduced to title, url and snippet. */
export function pickResults(body) {
  const raw = Array.isArray(body?.results) ? body.results : [];
  const results = [];
  for (const item of raw) {
    if (results.length === MAX_RESULTS) break;
    if (typeof item?.title !== "string" || typeof item?.url !== "string") continue;
    if (!isWebURL(item.url)) continue;
    results.push({
      title: item.title,
      url: item.url,
      snippet: typeof item.snippet === "string" ? item.snippet : "",
    });
  }
  return results;
}

function isWebURL(value) {
  try {
    const { protocol } = new URL(value);
    return protocol === "https:" || protocol === "http:";
  } catch {
    return false;
  }
}

function json(value, status, headers = {}) {
  return new Response(JSON.stringify(value), {
    status,
    headers: {
      "Content-Type": "application/json; charset=utf-8",
      "Cache-Control": "no-store",
      "X-Content-Type-Options": "nosniff",
      ...headers,
    },
  });
}
