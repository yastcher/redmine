# Worklog — Redmine API Rate Limiting (TaxDome Technical Challenge)

Running log of steps and decisions, kept as part of the **AI workflow artifacts** deliverable.
Tooling: Claude Code (model: Claude Fable 5), driven interactively; this file is curated by the
human+AI pair as work progresses. Newest entries at the bottom of the step log.

## Task snapshot

- **Source:** TaxDome candidate brief (PDF) + Redmine ticket [#43881](https://www.redmine.org/issues/43881).
- **Required core:** working API **rate limiting** — a caller that goes over the limit gets **HTTP 429**
  (pillar 3 of the ticket). All other pillars are optional scope around the core.
- **Base:** fork of `redmine/redmine`, branch off tag **`6.1.2`**.
- **Budget:** ~2h guideline. A small focused slice with strong artifacts beats a half-finished large one.
- **Deliverables:**
  1. Git repo — clonable, installable, migrations run, slice verifiable.
  2. AI workflow artifacts — transcripts/prompts, commit history, tools named.
  3. Brief README — approach, done/deferred, assumptions, how to run & verify;
     for the rate limiter: how it works and the limits of the approach.

## Ticket #43881 (summary)

Author: Vincent Robert (~2026-03), status **New**, no maintainer guidance yet.
Problem: API auth relies on static, non-expiring keys; no 2FA on API path; no scoping;
no rate limiting; weak auditability. Six proposed pillars:

1. Personal access tokens (named, expiring, hashed, self-service + admin oversight).
2. Scoped permissions (reuse Doorkeeper OAuth2 scopes; optional per-project limits).
3. **Rate limiting — per token (maybe per IP / per endpoint), respond HTTP 429.** ← our core
4. Structured API audit logging (queryable, admin UI, anomaly notifications).
5. Granular endpoint control (beyond the global REST API on/off switch).
6. CORS configuration for browser-based API access.

Poster proposes a phased rollout starting with PATs; community comments ask for
restricting token generation and key rotation (related #44063).

## Scope decision (what we ship)

- **In:** API rate limiting with HTTP 429 + `Retry-After`, configurable, off/on switch,
  integration tests, README. Log-line on throttled requests (cheap nod to pillar 4).
- **Out (deferred, documented in README):** personal access tokens, scopes, audit log storage/UI,
  endpoint control, CORS. Rationale: ~2h budget; the brief explicitly says to scope around the core.

## Decision log

| # | Decision | Rationale / trade-offs | Status |
|---|----------|------------------------|--------|
| D1 | Base = tag `6.1.2`, new feature branch | Required by the brief; fork already has the tag | ✅ confirmed |
| D2 | Scope = rate limiting core (+429, Retry-After, tests, README); everything else deferred | ~2h budget; brief prioritizes a defensible slice | ✅ confirmed |
| D3 | Custom, dependency-free limiter: `before_action` in `ApplicationController` + small `Redmine::ApiRateLimiter` PORO (fixed window, counters in an injectable store, default `Rails.cache`) | `rack-attack` would add a runtime gem to a deliberately lean Gemfile (upstream-unfriendly), and any Rack middleware would re-implement API detection + principal extraction (key param/header, Basic, Doorkeeper) that the controller already gives us via `api_request?` / `User.current`. Trade-off accepted: filter fires after routing/auth, so it sheds load later than middleware would | ✅ confirmed |
| D4 | Config = one DB-backed `Setting`: `rest_api_rate_limit` (int, requests/min, `0` = off, default `0`), exposed on the admin **API** settings tab | Runtime-tunable without restart, follows `rest_api_enabled` conventions (incl. `security_notifications: 1`); `format: int` gives free validation; default-off preserves behavior of existing installs | ✅ confirmed |
| D5 | Committed artifacts: `README_CHALLENGE.md` at the repo root (reviewers' entry point); `WORKLOG.md` (this file) and `QA_LOG.md` (EN log of human questions ↔ final AI answers) under `doc/challenge/` so they don't clutter the top level | Visibility without noise; the QA log doubles as an AI-workflow artifact showing human steering | ✅ confirmed |
| D6 | Bucket key: `user/<id>` when authenticated (any of the 3 API auth paths), else `ip/<remote_ip>` | At 6.1.2 a user has max 1 non-expiring API token (`Token` `action='api'`, `max_instances: 1`), so per-user ≈ per-token from the ticket; IP fallback throttles brute-force key guessing on anonymous/invalid-key requests | ✅ confirmed |
| D7 | Over-limit response: **429** + `Retry-After` (+ `X-RateLimit-Limit`) + xml/json `errors` body via existing `common/error_messages.api.rsb`; one `Rails.logger.warn` line per rejection | Mirrors the `head(:unauthorized, 'WWW-Authenticate' => …)` idiom; reuses the only format-agnostic API error template; log line is a cheap nod to pillar 4 | ✅ confirmed |
| D8 | Branch `feature/43881-api-rate-limiting`; delivery as fork-internal PR (feature → `base-6.1.2` branch pushed from the tag) for a clean reviewable diff | Redmine imposes no branch conventions on forks (and takes no GitHub PRs at all), so the name serves TaxDome reviewers: upstream issue # + topic | ✅ confirmed |
| D9 | **No PR to upstream GitHub.** Optional post-submission follow-up: port the patch to trunk and attach it to #43881 on redmine.org | CONTRIBUTING.md: GitHub is a mirror, PRs are ignored; wiki Contribute: patches go to the redmine.org tracker and must target **trunk only** ("Patches are not accepted for stable releases"). Upstreaming done by-the-rules is a bonus signal, but it's separate work (trunk has diverged: Rails 8.1, renamed settings tab) outside the ~2h slice | ✅ confirmed |
| D10 | Commit style = Redmine house style (imperative sentence, trailing period, `(#43881)` ref — no conventional-commit prefixes), two commits: code+tests first, all documentation last | Matches the project's `git log` (e.g. `Fix RuboCop Style/ArrayIntersect (#44243).`); one patch-shaped code commit eases the optional trunk port; docs last keep the code history clean | ✅ confirmed |
| D11 | **Reverses D3 after upstream review:** drop the custom `Redmine::ApiRateLimiter` and count with `ActionController::RateLimiting`, calling `rate_limiting` from the existing filter | A Redmine committer asked on #43881 why the patch ignored the `rate_limit` API Rails has shipped since 7.2. The recon weighed a custom filter against rack-attack and middleware but never checked the framework itself. Rails' counter removes ~40 lines plus a unit test and brings the `rate_limit.action_controller` notification (a better audit-logging hook than our `logger.warn`). The public macro still does not fit: `to:`/`within:` bind when the class body runs, so it cannot read a runtime-editable `Setting` — hence `rate_limiting` from an explicit `before_action`, at the price of a private method. On Rails 7.2 (6.1.2) the counter keys on `controller_path`, so buckets are per controller; the trunk patch uses `scope: 'api'` (Rails 8) for one API-wide bucket | ✅ confirmed |

## Design blueprint (post-recon)

**Mechanism.** A `before_action :check_api_rate_limit` in `ApplicationController`, inserted
immediately after `:user_setup` in the existing filter chain — the API principal is already
resolved there, and the filter still runs before `check_if_login_required` can short-circuit
with 401, so invalid-key/anonymous requests are counted too. Counting logic lives in a small
PORO `Redmine::ApiRateLimiter` (`lib/redmine/`), **fixed-window** algorithm:

- Window: 60 s. Limit: `Setting.rest_api_rate_limit` requests/window; `0` = feature off (default).
- Bucket key: `user/<id>` when `User.current.logged?` (covers API-key, Basic and OAuth paths),
  else `ip/<remote_ip>`.
- Counter: `store.increment("api_rate_limit/<bucket>/<window_start>", 1, expires_in: 2 * window)`.
  Store is injectable, defaults to `Rails.cache`: production default `:file_store` supports atomic
  increment; test env runs `:null_store`, so tests inject an `ActiveSupport::Cache::MemoryStore`.
- Over limit → one `Rails.logger.warn` line, then **429** with `Retry-After: <seconds to window end>`
  (+ `X-RateLimit-Limit`) and an xml/json `errors` body via `common/error_messages.api.rsb`.
- Guards: `api_request?` only (never the web UI), feature off ⇒ zero extra cache traffic.

**Files to touch**

| File | Change |
|---|---|
| `lib/redmine/api_rate_limiter.rb` | new: fixed-window limiter PORO, injectable store |
| `app/controllers/application_controller.rb` | filter in the chain + private `check_api_rate_limit` |
| `config/settings.yml` | `rest_api_rate_limit`: `format: int`, `default: 0`, `security_notifications: 1` |
| `config/locales/en.yml` | `setting_rest_api_rate_limit`, `error_api_rate_limit_exceeded` |
| `app/views/settings/_api.html.erb` | `setting_text_field :rest_api_rate_limit` on the API tab |
| `test/unit/lib/redmine/api_rate_limiter_test.rb` | window math, bucket isolation, disabled mode |
| `test/integration/api_test/rate_limiting_test.rb` | 429 + headers + body, per-user buckets, anonymous-by-IP, `0` = off |
| `README_CHALLENGE.md` | deliverable #3: approach, done/deferred, assumptions, run & verify, limits |

**Verification**

1. `bin/rails test test/unit/lib/redmine/api_rate_limiter_test.rb test/integration/api_test/rate_limiting_test.rb`
2. Manual demo: set the limit to 5, then
   `for i in $(seq 1 8); do curl -s -o /dev/null -w '%{http_code}\n' -H "X-Redmine-API-Key: $KEY" http://localhost:3000/users/current.json; done`
   → five `200`s followed by `429`s (and `Retry-After` on the 429s).

**Planned commits** (Redmine house style: imperative sentence, trailing period, `(#43881)` ref;
≤500 lines each; `git commit` is human-run by policy)

1. `Add rate limiting for the REST API (#43881).` — product code **and** tests in one
   patch-shaped commit, ready for a future trunk port.
2. `Add challenge README and AI workflow artifacts.` — all documentation last
   (README at root, worklog + Q&A log under `doc/challenge/`), so the code history stays clean.

**Delivery (outside this repo):** push the branch, push `base-6.1.2` from the tag, open the
fork-internal PR `feature/43881-api-rate-limiting` → `base-6.1.2`.

**Pre-delivery checklist** (informed by Redmine's own patch checklist + the brief)

- [x] Slice tests green: `bin/rails test test/unit/lib/redmine/api_rate_limiter_test.rb test/integration/api_test/rate_limiting_test.rb` — 14 runs, 48 assertions, 0 failures
- [x] Neighbouring API tests still green — ran the entire `test/integration/api_test/`: 364 runs, 2130 assertions, 0 failures
- [x] `bundle exec rubocop` clean on every touched Ruby file (4 files, no offenses)
- [x] New class/methods carry RDoc comments (upstream convention)
- [x] `README_CHALLENGE.md` complete (approach / done / deferred / assumptions / run & verify / limiter design & limits)
- [x] `doc/challenge/` artifacts (worklog, Q&A log) up to date

**Known limitations (→ README).** Fixed-window boundary burst (up to 2× limit across a window
edge); counters live in the app cache store (default `:file_store`/`:memory_store` ⇒ per-host /
per-process; multi-node deployments need memcached/redis for a shared limit); `remote_ip` trust
depends on reverse-proxy config; per-user granularity only (no per-endpoint limits); one shared
limit value for authenticated and anonymous buckets.

## Step log

### 2026-07-10

- Read the candidate brief (PDF). Extracted requirements and deliverables (see snapshot above).
- Confirmed the fork contains tag `6.1.2`; current checkout is trunk/`master`.
- Fetched and summarized ticket #43881 from redmine.org (six pillars; no maintainer guidance yet).
- Created this worklog.
- Spawned two read-only codebase exploration agents (against tag `6.1.2`):
  1. API authentication flow — `ApplicationController` filter chain, API key/basic-auth/OAuth paths,
     `api_request?`, 401 rendering, Settings infrastructure, cache store per environment,
     existing middleware/initializers, prior art (brute-force lockout?), Gemfile.
  2. Test & config patterns — `Redmine::ApiTest::Base`, `credentials` helper, `with_settings`,
     settings admin UI helpers, locales for setting labels, fixtures, how to run a single test.
- Exploration report #1 (tests & config patterns, verified against tag `6.1.2`) — key findings:
  - API tests subclass `Redmine::ApiTest::Base` (`test/test_helper.rb`); its `setup` already enables
    `Setting.rest_api_enabled`. Auth via `credentials('jsmith')` (HTTP Basic) or in-test
    `Token.create!(:user => u, :action => 'api')` / `user.api_key`; `with_settings` helper for overrides.
  - ⚠️ **Test env cache store is `:null_store`** (`config/environments/test.rb`) — a `Rails.cache`-backed
    limiter is a no-op in tests. Design consequence: the limiter's counter store must be injectable
    (default `Rails.cache`, tests swap in `ActiveSupport::Cache::MemoryStore`). No `Rails.cache` use in
    the existing test suite — we set the precedent.
  - Settings pattern: default in `config/settings.yml` (numeric → `format: int`, cf. `password_min_length`),
    label key `setting_<name>` in `config/locales/en.yml`, admin UI in `app/views/settings/_api.html.erb`
    (at 6.1.2 the tab is `api`; on trunk it was renamed `integrations` — irrelevant for our base),
    helpers `setting_check_box` / `setting_text_field` (`app/helpers/settings_helper.rb`).
  - Stack at 6.1.2: Rails 7.2.3, Ruby 3.2–3.4; CI matrix pg/mysql/sqlite3. No `rack-attack`,
    no `Gemfile.lock` committed. Run one file: `bin/rails test test/integration/api_test/<file>.rb`.
- Exploration report #2 (API auth flow, verified against tag `6.1.2`) — key findings:
  - Filter chain: `before_action :session_expiration, :user_setup, :check_if_login_required, …`.
    API auth funnel in `find_current_user`, in precedence order: (1) API key via `key` param /
    `X-Redmine-API-Key` header → `User.find_by_api_key`, (2) Doorkeeper OAuth2 bearer,
    (3) HTTP Basic (login/password or key/`X`) — all gated by `Setting.rest_api_enabled? && accept_api_auth?`.
  - `api_request?` ⇔ `params[:format]` ∈ {xml, json} — the single source of truth for "API request".
  - 401 idiom to mirror for 429: `head(:unauthorized, 'WWW-Authenticate' => …)` in `require_login`;
    the only format-agnostic API error body is `common/error_messages.api.rsb` (xml+json from one template).
  - Zero rate-limiting prior art at 6.1.2 (no 429/throttle/rack-attack anywhere); closest relative is a
    session-based 2FA try counter — useless for stateless API requests. Greenfield confirmed.
  - Cache stores: production default `:file_store` (atomic increment OK; not shared across hosts),
    dev `:memory_store`, test `:null_store`; `Rails.cache.increment` currently unused in the codebase.
  - At 6.1.2 a user has at most one non-expiring API token (`Token.add_action :api, max_instances: 1`).
- Finalized D3/D4/D6/D7 and wrote the design blueprint (see above). Implementation is blocked only on
  creating the work branch off `6.1.2` (human-run; `git checkout`/branch switching is deliberately
  blocked for the agent in this environment).
- Checked contribution rules before deciding on branch/PR strategy:
  - `CONTRIBUTING.md` (identical at 6.1.2 and trunk): GitHub is a mirror, **pull requests are not
    accepted** — open an issue on redmine.org instead; core devs don't monitor GitHub.
  - Wiki [Contribute](https://www.redmine.org/projects/redmine/wiki/Contribute): patches go to the
    redmine.org tracker as patch files/series, **against trunk only** (stable-release patches are
    rejected); pre-submission checklist = run existing tests, add new tests, RDoc-document code,
    announce intent in the issue first.
  - `doc/RUNNING_TESTS` @6.1.2: `rake test` for the suite, single file via `ruby test/... [-n test_name]`,
    `PARALLEL_WORKERS` supported; dev **and** test DBs must be configured first.
- Decisions D8/D9 recorded: branch `feature/43881-api-rate-limiting`, fork-internal PR to a
  `base-6.1.2` branch; no upstream GitHub PR — optional post-submission port to trunk + patch on
  #43881. Added a pre-delivery checklist to the blueprint (tests, RuboCop, RDoc, artifacts, PR).
- Created `QA_LOG.ru.md` — Russian-language log of the human's questions and final AI answers,
  kept alongside this worklog as an additional AI-workflow artifact.
- Branch `feature/43881-api-rate-limiting` created off the tag (human-run). HEAD verified at
  `1b5585ca9 Tagged version 6.1.2`; untracked artifacts survived the switch.
- Implemented the slice, following the blueprint:
  - `lib/redmine/api_rate_limiter.rb` — fixed-window counter, injectable store, fails open when the
    store cannot count.
  - `app/controllers/application_controller.rb` — `:check_api_rate_limit` in the chain right after
    `:user_setup`; on limit: warn log, `Retry-After` + `X-RateLimit-Limit`, 429 with an `errors`
    body via `common/error_messages.api.rsb`.
  - `config/settings.yml` (`rest_api_rate_limit`: int, default 0, security_notifications: 1),
    `config/locales/en.yml` (setting label + `error_api_rate_limit_exceeded`),
    `app/views/settings/_api.html.erb` (text field on the API tab).
  - Tests: `test/unit/lib/redmine/api_rate_limiter_test.rb` (7 cases, incl. window rollover via
    `travel` and fail-open on `NullStore`) and `test/integration/api_test/rate_limiting_test.rb`
    (7 cases: 429 + headers + JSON/XML bodies, per-user buckets, anonymous-by-IP, disabled mode,
    web UI exempt).
- Environment bring-up: system Ruby 3.4.8 (fits `>= 3.2, < 3.5`), Bundler 2.7.2 with project-local
  gems (`bundle config set --local path vendor/bundle`), local SQLite3 `config/database.yml`
  (gitignored upstream; snippet reproduced in the README), full migration run clean.
- Started `README_CHALLENGE.md` in parallel with the implementation — approach, trade-offs,
  limits, run & verify; numbers and commands re-verified after the test run.
- **Verification — all green on the first run:**
  - Slice tests: 14 runs, 48 assertions, 0 failures, 0 errors (7 unit + 7 integration).
  - No-regression: entire `test/integration/api_test/` suite — 364 runs, 2130 assertions, 0 failures.
  - RuboCop on the 4 touched Ruby files — no offenses.
- Started `QA_LOG.md` — the English translation of `QA_LOG.ru.md` (the Russian working copy stays
  local, outside the repo): a log of the human's steering questions and the AI's final answers.
- Live-stand verification on the development server (SQLite): discovered that development defaults
  to the `:null_store` cache unless `bin/rails dev:cache` is enabled — the limiter fails open there
  by design, so the README demo now starts with `dev:cache` (and the Limits section calls it out).
  With caching on, `rest_api_rate_limit = 5` and the admin API key, 8 requests to
  `/users/current.json` → five `200`s, then `429`s with `Retry-After: 3`, `X-RateLimit-Limit: 5`
  and body `{"errors":["Rate limit exceeded. Please retry later."]}`; the throttle warn lines
  (`API rate limit exceeded for user/1 (GET /users/current.json)`) appear in `log/development.log`,
  and the counter correctly resets on the next 60-second window. Demo endpoint switched to
  `/users/current.json` (no seed data required).
- Adopted the project's commit house style (imperative sentence, trailing period, `(#43881)`
  ref — Redmine does not use conventional-commit prefixes) and settled the final history: two
  commits on top of the tag — the patch-shaped code+tests commit, then all documentation
  (decision D10). Moved the artifacts (`WORKLOG.md`, `QA_LOG.md`) from the repo root into
  `doc/challenge/`; `README_CHALLENGE.md` stays at root as the reviewers' entry point (D5 amended).

### 2026-07-11 — upstream review

- Ported the slice to trunk (branch `43881-rate-limit-trunk`, cherry-picked onto `upstream/master`),
  announced the work on #43881 and attached the patch produced with `git format-patch`, following
  the project's own contribution checklist. Tests on trunk: 383 runs in `test/integration/api_test/`,
  no failures.
- **Marius BĂLTEANU (Redmine core) asked why the patch did not use the `rate_limit` API that Rails
  has shipped since 7.2.** Checked the actionpack sources of both versions: `ActionController::RateLimiting`
  is included in `ActionController::Base` in 7.2.3 and 8.1.3, so it was available all along and the
  recon simply missed it.
- Reworked both branches to count with Rails (decision D11): `lib/redmine/api_rate_limiter.rb` and its
  unit test are gone, `check_api_rate_limit` now calls `rate_limiting`. The public `rate_limit` macro
  still cannot be used, because `to:` and `within:` are captured when the class body runs while the
  limit lives in a runtime-editable `Setting`.
- Answered on the ticket with the reworked patch, the private-method caveat named up front, and a
  `configuration.yml` fallback if the maintainers would rather stay on the public macro.
- Behaviour differs by Rails version and is documented in the README: on 7.2 (this branch) the counter
  keys on `controller_path`, so buckets are per controller; the trunk patch passes `scope: 'api'` for a
  single API-wide bucket. `Retry-After` is now the full window rather than the exact remainder, since
  Rails' counter expires by TTL and does not expose it.
- Tests after the rework: 365 runs in `test/integration/api_test/` on this branch, 383 on trunk, no
  failures; RuboCop clean on the touched files.
