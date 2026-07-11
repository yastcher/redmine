# TaxDome Challenge — API Rate Limiting for Redmine

A focused slice of [Redmine #43881](https://www.redmine.org/issues/43881)
("Strengthen API authentication"), implementing **pillar 3 — API rate
limiting**: a caller that goes over the limit receives **HTTP 429**.

Base: tag `6.1.2` (branch `feature/43881-api-rate-limiting`).
Process artifacts: [doc/challenge/WORKLOG.md](doc/challenge/WORKLOG.md)
(steps & decision log), [doc/challenge/QA_LOG.md](doc/challenge/QA_LOG.md)
(human questions ↔ AI answers).

## Scope

**Done** — configurable per-caller rate limiting for REST API requests:

- Over the limit → `429 Too Many Requests` + `Retry-After` and
  `X-RateLimit-Limit` headers + an `errors` body in JSON or XML.
- One admin setting: *Administration → Settings → API →
  "Maximum number of API requests per minute and user or IP"*
  (`rest_api_rate_limit`, `0` = disabled, default `0` so existing
  installs are unaffected).
- Throttled requests are logged (`warn`) — a minimal nod to pillar 4.
- Unit + integration tests.

**Deferred** (consciously, ~2h budget; see WORKLOG decisions D2/D9):
personal access tokens with expiration, token scopes, structured audit
logging, per-endpoint control, CORS. Also: per-endpoint/per-token limit
overrides, `X-RateLimit-Remaining` header, i18n beyond English.
Each deferred pillar has a natural seam in this slice: tokens and scopes
belong in `find_current_user` (where the limiter's bucket is already
derived), structured audit logging can grow out of the throttle log
line, endpoint control extends the existing `accept_api_auth` allowlist,
and CORS is an initializer/settings concern independent of the limiter.

## How it works

- `Redmine::ApiRateLimiter` (`lib/redmine/api_rate_limiter.rb`) —
  a ~40-line **fixed-window** counter. Window = 60 s. Counters are kept in
  a cache store (`Rails.cache` by default, injectable for tests) under
  keys `api_rate_limiter/<bucket>/<window-number>`, incremented atomically
  via `store.increment`.
- `ApplicationController#check_api_rate_limit` — a `before_action`
  inserted **right after `user_setup`** in the existing filter chain:
  the API principal is already resolved there, and the filter still runs
  before `check_if_login_required`, so requests with missing/invalid
  credentials are throttled too (anti brute-force).
- Bucket key: `user/<id>` for authenticated callers (API key, HTTP Basic
  and OAuth2 paths all resolve to a user; at 6.1.2 a user has at most one
  API token, so per-user ≈ per-token from the ticket), otherwise
  `ip/<remote_ip>`.
- Only requests with `params[:format]` in `xml`/`json` (`api_request?`)
  are counted — the web UI is never throttled.

### Why not rack-attack / Rack middleware

- `rack-attack` is battle-tested, but it is a new runtime dependency in a
  deliberately lean Gemfile — a hard sell for an upstream Redmine patch
  (Redmine accepts patches on redmine.org, trunk only; see WORKLOG D9).
- Any middleware (custom or rack-attack) sits in front of the app and
  would have to re-implement what the controller already knows: which
  requests are API requests and who the caller is (key in param or
  header, Basic auth, Doorkeeper bearer token). The controller filter
  gets both via existing `api_request?` / `User.current`.
- Accepted trade-off: a controller filter runs after routing and
  authentication, so it sheds load later (and slightly more expensively)
  than a middleware would. For protecting endpoints and credentials —
  the ticket's stated goal — this is sufficient; for DDoS-grade traffic
  shedding you would front the app with a proxy/WAF anyway.

## Limits of the approach

- **Fixed window boundary burst:** a caller can spend its full limit at
  the end of one window and again at the start of the next (≤2× limit in
  a short spell). A sliding window would fix this at the cost of more
  state; out of scope for the slice.
- **Counter store = cache store.** The production default is
  `:file_store` (atomic, but per-host and not fast); multi-process
  single-host setups are fine, **multi-host deployments need a shared
  store** (memcached/Redis) for a global limit. With a store that cannot
  count (e.g. `:null_store`) the limiter **fails open** — API stays
  available, just unthrottled. Note that Rails development runs
  `:null_store` unless dev caching is on (`bin/rails dev:cache`).
- **`remote_ip` trust:** the anonymous bucket keys on
  `request.remote_ip`, which is only as truthful as your reverse-proxy
  configuration (`X-Forwarded-For`).
- One global limit value: no per-endpoint, per-token or per-role
  overrides; authenticated and anonymous callers share the same number.
- 2× window TTL on counter keys keeps stale entries from accumulating,
  but `:file_store` still needs its usual periodic cleanup.

## How to run & verify

> Requires Ruby 3.2–3.4 and SQLite3 (or MySQL/PostgreSQL — see
> `config/database.yml.example`).

```sh
git clone <this fork> redmine && cd redmine
git switch feature/43881-api-rate-limiting

# Database (SQLite3 quickstart; file is gitignored upstream)
cat > config/database.yml <<'EOF'
development:
  adapter: sqlite3
  database: db/redmine_development.sqlite3
test:
  adapter: sqlite3
  database: db/redmine_test.sqlite3
EOF

bundle config set --local path 'vendor/bundle'
bundle install
bin/rails db:create db:migrate
```

**Automated tests** (the slice's own coverage):

```sh
bin/rails db:create db:migrate RAILS_ENV=test
bin/rails test test/unit/lib/redmine/api_rate_limiter_test.rb \
               test/integration/api_test/rate_limiting_test.rb
```

**Manual demo** (429 from a live server):

```sh
# The limiter keeps its counters in Rails.cache, and the development
# default is :null_store (limiter fails open there), so first:
bin/rails dev:cache        # switch development to :memory_store

bin/rails db:migrate
# Enable the API, set a limit of 5 req/min, print the admin API key:
bin/rails runner "Setting.rest_api_enabled='1';
                  Setting.rest_api_rate_limit='5';
                  puts User.find_by_login('admin').api_key"
bin/rails server
# (The same can be done in the UI: log in as admin/admin → Administration
#  → Settings → API; the key lives under My account → API access key.)

KEY=<the key printed above>
for i in $(seq 1 8); do
  curl -s -o /dev/null -w '%{http_code}\n' \
       -H "X-Redmine-API-Key: $KEY" http://localhost:3000/users/current.json
done
# → five 200s followed by 429s; inspect a throttled response:
curl -si -H "X-Redmine-API-Key: $KEY" http://localhost:3000/users/current.json | head -12
```

## Assumptions

- "Rate limiting" from the ticket is interpreted as *per token* (≈ per
  user at 6.1.2) with an IP fallback for unauthenticated callers, per
  the ticket's own wording ("per token (and maybe per IP address…)").
- A security feature must not change behavior of existing installations
  → shipped disabled by default (`0`), like `rest_api_enabled` itself.
- The slice targets tag 6.1.2 as required by the brief; upstream Redmine
  only accepts patches against trunk on redmine.org — porting there is a
  possible follow-up, out of the ~2h budget (WORKLOG D9).

## AI workflow

Built with **Claude Code** (model: Claude Fable 5) driving recon,
design and implementation, steered interactively by the human at every
decision point. The process is documented as it happened:

- `doc/challenge/WORKLOG.md` — task snapshot, decision log D1–D10 (each
  with trade-offs), design blueprint, step log.
- `doc/challenge/QA_LOG.md` — the human's questions with the AI's final
  answers (the live conversation was in Russian; this is its English
  rendering).
- Commit history — Redmine-style commits (imperative subject, trailing
  period, issue reference), in the order the work actually happened.
