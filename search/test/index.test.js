import assert from "node:assert/strict";
import { test } from "node:test";
import { handle, pickResults, UPSTREAM } from "../src/index.js";

const env = { TINYFISH_API_KEY: "test-key" };

// A TinyFish Search response, shaped as in https://docs.tinyfish.ai/tinysearch/api/search
const upstreamBody = {
  query: "swift concurrency",
  results: [
    { position: 1, site_name: "swift.org", title: "Concurrency", snippet: "Async and await.", url: "https://swift.org/c" },
    { position: 2, site_name: "example.com", title: "Bad scheme", snippet: "x", url: "javascript:alert(1)" },
    { position: 3, site_name: "example.com", title: "Two", snippet: "b", url: "http://example.com/2" },
    { position: 4, site_name: "example.com", title: "Three", url: "https://example.com/3" },
    { position: 5, site_name: "example.com", title: "Four", snippet: "d", url: "https://example.com/4" },
    { position: 6, site_name: "example.com", title: "Five", snippet: "e", url: "https://example.com/5" },
    { position: 7, site_name: "example.com", title: "Six", snippet: "f", url: "https://example.com/6" },
  ],
  total_results: 7,
  page: 0,
};

/** A fetch that records its calls and answers with `respond`. */
function mockFetch(respond) {
  const calls = [];
  const fn = async (url, init) => {
    calls.push({ url, init });
    return respond(url, init);
  };
  fn.calls = calls;
  return fn;
}

const ok = () => new Response(JSON.stringify(upstreamBody), { status: 200 });
const get = (path, init) => new Request(`https://search.heyyappy.com${path}`, init);

test("returns at most five web results with title, url and snippet", async () => {
  const fetch = mockFetch(ok);
  const res = await handle(get("/search?q=swift%20concurrency"), env, { fetch });
  assert.equal(res.status, 200);
  assert.equal(res.headers.get("Cache-Control"), "no-store");
  assert.equal(res.headers.get("Set-Cookie"), null);
  const { results } = await res.json();
  assert.equal(results.length, 5);
  assert.deepEqual(results[0], { title: "Concurrency", url: "https://swift.org/c", snippet: "Async and await." });
  assert.ok(results.every((r) => Object.keys(r).join() === "title,url,snippet"));
  assert.ok(!results.some((r) => r.url.startsWith("javascript:")));
  assert.equal(results[2].snippet, "");
});

test("sends only the query and the key upstream", async () => {
  const fetch = mockFetch(ok);
  const request = get("/search?q=caf%C3%A9%20%26%20tea", {
    headers: { "CF-Connecting-IP": "203.0.113.7", "User-Agent": "Yappy", Cookie: "a=b" },
  });
  await handle(request, env, { fetch });
  assert.equal(fetch.calls.length, 1);
  const { url, init } = fetch.calls[0];
  assert.equal(url, `${UPSTREAM}?query=caf%C3%A9%20%26%20tea`);
  assert.deepEqual(Object.keys(init.headers).sort(), ["Accept", "X-API-Key"]);
  assert.equal(init.headers["X-API-Key"], "test-key");
});

test("rejects empty and over-long queries with 400", async () => {
  const fetch = mockFetch(ok);
  for (const path of ["/search", "/search?q=", "/search?q=%20%20", `/search?q=${"a".repeat(301)}`]) {
    const res = await handle(get(path), env, { fetch });
    assert.equal(res.status, 400, path);
  }
  const atLimit = await handle(get(`/search?q=${"a".repeat(300)}`), env, { fetch });
  assert.equal(atLimit.status, 200);
  assert.equal(fetch.calls.length, 1);
});

test("allows only GET", async () => {
  for (const method of ["POST", "PUT", "DELETE", "HEAD", "OPTIONS"]) {
    const res = await handle(get("/search?q=x", { method }), env, { fetch: mockFetch(ok) });
    assert.equal(res.status, 405, method);
    assert.equal(res.headers.get("Allow"), "GET");
  }
});

test("unknown paths are 404", async () => {
  const res = await handle(get("/?q=x"), env, { fetch: mockFetch(ok) });
  assert.equal(res.status, 404);
});

test("without the key, answers 503 and calls nothing", async () => {
  const fetch = mockFetch(ok);
  const res = await handle(get("/search?q=x"), {}, { fetch });
  assert.equal(res.status, 503);
  assert.deepEqual(await res.json(), { error: "search unavailable" });
  assert.equal(fetch.calls.length, 0);
});

test("upstream errors become a generic 502", async () => {
  const cases = [
    () => new Response(JSON.stringify({ error: { code: "INVALID_API_KEY", message: "secret detail" } }), { status: 401 }),
    () => new Response("{}", { status: 429 }),
    () => new Response("not json", { status: 200 }),
    () => {
      throw new TypeError("network down");
    },
  ];
  for (const respond of cases) {
    const res = await handle(get("/search?q=x"), env, { fetch: mockFetch(respond) });
    assert.equal(res.status, 502);
    assert.deepEqual(await res.json(), { error: "search failed" });
  }
});

test("a slow upstream times out with 502", async () => {
  const hang = (_url, init) =>
    new Promise((_resolve, reject) => {
      init.signal.addEventListener("abort", () => reject(init.signal.reason));
    });
  const res = await handle(get("/search?q=x"), env, { fetch: hang, timeoutMs: 20 });
  assert.equal(res.status, 502);
});

test("the rate limiter turns requests away with 429 and a shared key", async () => {
  const keys = [];
  const limiter = { limit: async ({ key }) => (keys.push(key), { success: false }) };
  const fetch = mockFetch(ok);
  const res = await handle(get("/search?q=x"), { ...env, SEARCH_LIMIT: limiter }, { fetch });
  assert.equal(res.status, 429);
  assert.deepEqual(keys, ["search"]);
  assert.equal(fetch.calls.length, 0);
});

test("never writes to the console", async () => {
  const methods = ["log", "info", "warn", "error", "debug"];
  const original = Object.fromEntries(methods.map((m) => [m, console[m]]));
  let written = 0;
  for (const m of methods) console[m] = () => written++;
  try {
    await handle(get("/search?q=private%20thing"), env, { fetch: mockFetch(ok) });
    await handle(get("/search?q=private%20thing"), env, { fetch: mockFetch(() => { throw new Error("x"); }) });
  } finally {
    Object.assign(console, original);
  }
  assert.equal(written, 0);
});

test("pickResults tolerates a missing or odd body", () => {
  assert.deepEqual(pickResults(null), []);
  assert.deepEqual(pickResults({ results: "nope" }), []);
  assert.deepEqual(pickResults({ results: [{ title: 1, url: "https://a.b" }, { title: "t", url: "not a url" }] }), []);
});

/** An in-memory stand-in for an R2 bucket. */
function memoryBucket() {
  const objects = new Map();
  return {
    objects,
    async get(key) {
      const o = objects.get(key);
      return o ? { customMetadata: o.meta, json: async () => JSON.parse(o.body) } : null;
    },
    async put(key, body, { customMetadata }) {
      objects.set(key, { body, meta: customMetadata });
    },
  };
}

test("a repeat search within a day comes from the cache", async () => {
  const CACHE = memoryBucket();
  const fetch = mockFetch(ok);
  const pending = [];
  const options = { fetch, now: () => 1_000, waitUntil: (p) => pending.push(p) };
  const first = await handle(get("/search?q=Swift%20Concurrency"), { ...env, CACHE }, options);
  await Promise.all(pending);
  const again = await handle(get("/search?q=swift%20%20concurrency"), { ...env, CACHE }, options);
  assert.equal(fetch.calls.length, 1);
  assert.deepEqual(await again.json(), await first.json());
  const [key] = CACHE.objects.keys();
  assert.match(key, /^q\/[0-9a-f]{64}$/);  // a hash, never the query
  assert.ok(!JSON.stringify([...CACHE.objects.values()]).includes("Swift Concurrency"));
});

test("a day-old entry is fetched again", async () => {
  const CACHE = memoryBucket();
  const fetch = mockFetch(ok);
  const pending = [];
  let clock = 0;
  const options = { fetch, now: () => clock, waitUntil: (p) => pending.push(p) };
  await handle(get("/search?q=swift"), { ...env, CACHE }, options);
  await Promise.all(pending);
  clock = 24 * 60 * 60 * 1000;
  await handle(get("/search?q=swift"), { ...env, CACHE }, options);
  assert.equal(fetch.calls.length, 2);
});

test("cache hits don't count against the rate limit", async () => {
  const CACHE = memoryBucket();
  const pending = [];
  let limited = 0;
  const SEARCH_LIMIT = { limit: async () => { limited += 1; return { success: true }; } };
  const options = { fetch: mockFetch(ok), now: () => 0, waitUntil: (p) => pending.push(p) };
  await handle(get("/search?q=swift"), { ...env, CACHE, SEARCH_LIMIT }, options);
  await Promise.all(pending);
  await handle(get("/search?q=swift"), { ...env, CACHE, SEARCH_LIMIT }, options);
  assert.equal(limited, 1);
});

test("a broken cache never breaks search", async () => {
  const CACHE = { get: async () => { throw new Error("r2 down"); }, put: async () => { throw new Error("r2 down"); } };
  const res = await handle(get("/search?q=swift"), { ...env, CACHE }, { fetch: mockFetch(ok) });
  assert.equal(res.status, 200);
});
