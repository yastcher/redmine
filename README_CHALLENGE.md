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
- Integration tests.

The patch was also ported to trunk and
[submitted to #43881](https://www.redmine.org/issues/43881). A Redmine
committer reviewed it and asked why it did not use Action Controller's
own rate limiting; it now does, on both branches (see *How it works* and
*Upstream review* below).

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

The counting is done by Rails: `ActionController::RateLimiting`, shipped
since Rails 7.2, keeps a fixed-window counter in a cache store. The whole
feature is one filter in `ApplicationController`:

```ruby
def check_api_rate_limit
  limit = Setting.rest_api_rate_limit.to_i
  return unless api_request? && limit > 0

  rate_limiting(
    :to => limit, :within => API_RATE_LIMIT_WINDOW.seconds,
    :by => lambda {User.current.logged? ? "user/#{User.current.id}" : "ip/#{request.remote_ip}"},
    :with => lambda {render_api_rate_limit_exceeded(limit)},
    :store => Rails.cache
  )
end
```

- The filter is inserted **right after `user_setup`** in the existing
  chain: the API principal is resolved by then, and it still runs before
  `check_if_login_required`, so requests with missing or invalid
  credentials are counted too (anti brute-force).
- Bucket: `user/<id>` for authenticated callers (the API key, HTTP Basic
  and OAuth2 paths all resolve to a user; at 6.1.2 a user has at most one
  API token, so per-user ≈ per-token from the ticket), `ip/<remote_ip>`
  otherwise.
- Only requests with `params[:format]` in `xml`/`json` (`api_request?`)
  are counted, so the web UI is never throttled.

### Why the filter, and not the `rate_limit` macro

Rails' public macro binds `to:` and `within:` when the class body runs,
so the limit is a boot-time constant. Redmine settings are meant to be
edited in the admin UI without a restart, so the macro cannot express
`rest_api_rate_limit`. Calling `rate_limiting` from an explicit
`before_action` keeps the setting and still reuses Rails' counter, at the
price of depending on a private method. The alternative — moving the
limit to `configuration.yml` and using the macro as-is — costs the admin
UI and a restart per change.

### Why not rack-attack / Rack middleware

- `rack-attack` is a new runtime dependency in a deliberately lean
  Gemfile, which is a hard sell for an upstream Redmine patch (Redmine
  accepts patches on redmine.org, trunk only; see WORKLOG D9).
- Any middleware sits in front of the app and would have to re-implement
  what the controller already knows: which requests are API requests and
  who the caller is (key in param or header, Basic auth, Doorkeeper
  bearer token). The filter gets both from `api_request?` and
  `User.current`.
- Accepted trade-off: a controller filter runs after routing and
  authentication, so it sheds load later than a middleware would. For
  protecting endpoints and credentials, which is what the ticket asks
  for, that is enough; DDoS-grade shedding belongs in a proxy or WAF.

## Upstream review

The trunk port was attached to
[#43881](https://www.redmine.org/issues/43881) and reviewed by Marius
BĂLTEANU (Redmine core), who asked why the patch did not use the
`rate_limit` API that Rails has shipped since 7.2. It was a fair
question: the recon had compared a hand-written filter against
rack-attack and a Rack middleware, but never checked what the framework
itself provides. The first version therefore carried its own
`Redmine::ApiRateLimiter` counter (~40 lines plus a unit test).

Both branches now use Rails' implementation instead, which deleted the
custom counter and its unit test and brought the
`rate_limit.action_controller` notification along — a better hook for
the audit-logging pillar of the same ticket than the `logger.warn` line
in the first version. The exchange is a fair summary of how the whole
slice was built: decisions were made explicit, and revised when someone
who knows the codebase better pushed back.

## Limits of the approach

- **Buckets are per controller on this branch.** Rails 7.2, which 6.1.2
  runs on, keys the counter on `controller_path`, so each API controller
  gets its own bucket: a caller can spend the limit on `/issues.json` and
  again on `/projects.json`. Rails 8 added a `scope:` option, and the
  trunk patch uses `scope: 'api'` for a single API-wide bucket. The
  ticket allows either reading ("per token (and maybe per IP address
  and/or per endpoint)").
- **Fixed window boundary burst:** a caller can spend the full limit at
  the end of one window and again at the start of the next, so up to 2×
  the limit in a short spell. A sliding window would fix this at the cost
  of more state.
- **`Retry-After` is the full window (60 s)**, not the exact time left in
  it: Rails' counter expires by TTL and does not expose the remainder.
  The value is never too short, only conservative.
- **Counter store = cache store.** The production default is
  `:file_store`, which is atomic but per host; multi-process single-host
  setups are fine, **multi-host deployments need a shared store**
  (memcached/Redis) for a global limit. With a store that cannot count
  (e.g. `:null_store`) the limiter **fails open**: the API stays
  available, just unthrottled. Rails development runs `:null_store`
  unless dev caching is on (`bin/rails dev:cache`).
- **`remote_ip` trust:** the anonymous bucket keys on
  `request.remote_ip`, which is only as truthful as the reverse-proxy
  configuration (`X-Forwarded-For`).
- One limit value: no per-token or per-role overrides, and authenticated
  and anonymous callers share the same number.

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
RAILS_ENV=test bin/rails db:migrate
bin/rails test test/integration/api_test/rate_limiting_test.rb
```

The tests cover the 429 with its headers and body in JSON and XML, the
per-user and per-IP buckets, the per-controller scoping, the setting
being off, and the web UI staying unthrottled. Running the whole
`test/integration/api_test/` suite (365 tests) shows no regressions.

**Manual demo** (429 from a live server):

```sh
# The counters live in Rails.cache, and the development default is
# :null_store (the limiter fails open there), so first:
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
- The slice targets tag 6.1.2 as required by the brief. Upstream Redmine
  only accepts patches against trunk on redmine.org, so the port there is
  a separate branch (`43881-rate-limit-trunk`) and a patch on the ticket
  (WORKLOG D9).

## AI workflow

Built with **Claude Code** (model: Claude Fable 5) driving recon,
design and implementation, steered interactively by the human at every
decision point. The process is documented as it happened:

- `doc/challenge/WORKLOG.md` — task snapshot, decision log D1–D11 (each
  with trade-offs), design blueprint, step log.
- `doc/challenge/QA_LOG.md` — the human's questions with the AI's final
  answers (the live conversation was in Russian; this is its English
  rendering).
- Commit history — Redmine-style commits (imperative subject, trailing
  period, issue reference), in the order the work actually happened.
