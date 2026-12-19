# search.heyyappy.com

A Cloudflare Worker that answers "Yappy, search …" with web results.

```
GET /search?q=<query>  →  {"results":[{"title":"…","url":"https://…","snippet":"…"}]}
```

- It returns at most 5 results.
- Results come from [TinyFish Search](https://docs.tinyfish.ai/tinysearch/api/search), called with our key.
- Only results with an `http` or `https` URL are returned.
- The app writes the answer on the Mac from these results (`app/Sources/Yappy/Engine/WebSearch.swift`).

| status | body | when |
|---|---|---|
| 200 | `{"results":[…]}` | the search worked, even with no results |
| 400 | `{"error":"empty query"}` or `{"error":"query too long"}` | `q` is missing, blank, or over 300 characters |
| 404 | `{"error":"not found"}` | any path other than `/search` |
| 405 | `{"error":"method not allowed"}` | any method other than GET |
| 429 | `{"error":"too many searches"}` | the rate limit was reached |
| 502 | `{"error":"search failed"}` | TinyFish failed, refused, or took over 8 s |
| 503 | `{"error":"search unavailable"}` | the `TINYFISH_API_KEY` secret is not set |

## Privacy

- The Worker never logs the query, the caller's IP, or the results.
- Request logs and traces are off in `cloudflare.config.ts` (`observability.enabled: false`, `logpush: false`).
- Results are kept for a day in the R2 bucket `yappy-search-cache`, under the SHA-256 of the query
  (lowercased, spaces collapsed), so a repeat search doesn't go to TinyFish or count against the limit.
  The object name is the hash, never the query, and nothing about the caller is stored with it.
  The Worker ignores entries a day old, and the bucket's lifecycle rule deletes them.
- Responses carry `Cache-Control: no-store` and set no cookies.
- TinyFish gets the query and our API key, in a new request.
- No header from the caller is forwarded, so TinyFish gets no IP, user agent or cookie from the app.
- The app sends only the query: no account, device ID or other identifier.
- TinyFish keeps a record of each search made with our key, including the query text ([Runs](https://docs.tinyfish.ai/tinysearch/api/runs)).
- Those records are tied to our key, not to the person who searched.
- There are no CORS headers, so web pages can't call the Worker from a browser.

## Rate limit

- The Worker uses Cloudflare's [rate limiting binding](https://developers.cloudflare.com/workers/runtime-apis/bindings/rate-limit/) (`SEARCH_LIMIT`).
- The limit is 30 searches a minute in each Cloudflare location.
- Every request counts against the same key, so the limiter never sees who is asking.
- One heavy user can use up the limit for everyone in the same location.
- The limit is approximate, as Cloudflare's docs describe.
- TinyFish's free plan also allows 30 searches a minute, across all locations.
- `namespace: "1701"` must be unique among the account's rate limiters; change it if it is taken.

## Develop

`node --test` needs nothing installed.
`cf` needs Node.js 22.19 or later.

```bash
cd search
node --test                       # tests with a mocked fetch; no network
npm install
echo 'TINYFISH_API_KEY=…' > .dev.vars   # local only; .dev.vars is ignored by git
npx cf dev                        # then open /search?q=… on the URL it prints
```

## Deploy

```bash
cd search
npm install
# First time only: the cache bucket, and a rule that deletes what's in it after a day.
npx cf r2 buckets create --name yappy-search-cache
# Replaces all rules, so it keeps the bucket's default multipart rule too.
npx cf r2 buckets lifecycle replace yappy-search-cache --force --rules '[
  {"id":"Default Multipart Abort Rule","enabled":true,"conditions":{},"abortMultipartUploadsTransition":{"condition":{"type":"Age","maxAge":604800}}},
  {"id":"a-day","enabled":true,"conditions":{"prefix":""},"deleteObjectsTransition":{"condition":{"type":"Age","maxAge":86400}}}]'
# The first deploy needs the key: from a private temp file that's deleted right after.
read -rs "K?TinyFish key: " && f=$(mktemp) && printf 'TINYFISH_API_KEY=%s\n' "$K" > "$f" && npx cf deploy --secrets-file "$f"; rm -f "$f"; unset K
# Later deploys: `npx cf deploy`. To change the key: `npx cf workers secrets update TINYFISH_API_KEY --worker heyyappy-search`.
```

- `cf deploy` serves the Worker on `search.heyyappy.com` as a custom domain.
- The custom domain needs `heyyappy.com` to be a zone in the same Cloudflare account.
- The Worker answers 503 until the secret is set.
- `cf workers secrets update` asks for the secret type (`secret_text`) and the value, and masks the value as you type.
- The API key comes from [agent.tinyfish.ai/api-keys](https://agent.tinyfish.ai/api-keys).
