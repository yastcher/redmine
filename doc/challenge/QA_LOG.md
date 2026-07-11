# Q&A Log — human questions, AI final answers

A log of the questions the human asked during the TaxDome challenge ("Strengthen Redmine API
Authentication") and the final answers given by the AI (Claude Code, model: Claude Fable 5).
The live conversation was held in Russian; this file is its English rendering.

---

## 2026-07-10

### Q1. Read the challenge brief tmp/Redmine_API_Auth_-_Candidate_Brief v1 (1).pdf We are in a fork of the project. Let's start a document right away where we record steps and decisions.

**A.** Scope fixed: the required core is rate limiting answering HTTP 429 (pillar 3 of ticket
#43881), the remaining pillars are optional; base — tag `6.1.2`; the ~2h budget favours a
small defensible slice with strong artifacts. Order of work: recon the code at the tag
(authentication, Settings, tests) with research-only tasks → design with recorded trade-offs →
minimal implementation + tests + README. `WORKLOG.md` established — the decision log,
blueprint, step log.

### Q2. Check the contribution rules first — CONTRIBUTING.md and the docs. What needs to happen before a PR, and let's pick the right branch name straight away. Also start a separate log of my questions and your final answers — Russian is fine.

**A.** The key discovery: **Redmine accepts no GitHub pull requests at all** — GitHub is a
mirror; patches are posted to the redmine.org tracker, strictly against **trunk** ("Patches
are not accepted for stable releases"). Pre-patch checklist: run the existing tests, add your
own, RDoc-document the code, announce intent in the ticket first. For us: the only meaningful
PR is fork-internal (`feature/…` → `base-6.1.2`), preceded by green tests + RuboCop + finished
README/logs. Branch: `feature/43881-api-rate-limiting`. No PR to upstream GitHub (it would be
ignored, and it would read as an unread CONTRIBUTING.md); the real contribution is a trunk
port + a patch on ticket #43881 after the submission. This log started.

### Q3. The branch has been created. QA_LOG.ru.md probably won't do — let's keep its English translation instead. Run the CI checks.

**A.** Agreed: the English `QA_LOG.md` is now the submission artifact; the Russian one stays a
local working copy outside git (`.git/info/exclude`). Environment up: Bundler into
`vendor/bundle`, SQLite3, migrations clean; slice tests 14/14 green, the entire
`test/integration/api_test/` suite 364/364, RuboCop — no offenses.

### Q4. What about these brief points: "The other pillars … are optional; scope them around the core. How you rate-limit, and the trade-offs of that choice, are yours to decide and defend in the README"? Also spin up and verify the local stand.

**A.** Both points are covered by the README: "scope around the core" — the Scope section
(Done/Deferred per pillar plus a paragraph on the seams where each deferred pillar would
attach); "defend in the README" — the How it works / Why not rack-attack / Limits of the
approach sections. The stand: a critical find — development defaults to the `:null_store`
cache, where the limiter fails open, so `bin/rails dev:cache` is mandatory; then `db:migrate`
→ `rails runner` (enable the API, set the limit to 5, fetch the admin key) → `rails server` →
a `curl` loop. Live demo: five `200`s, then `429`s with `Retry-After`/`X-RateLimit-Limit`, the
JSON `errors` body, warn lines in the log, and the window resetting after 60 s. All captured
in the README.

### Q5. Look at the project's current commit style — better not to stand out from it. And commit the challenge logs/md files last, moved under docs.

**A.** Redmine's style: an imperative sentence, trailing period, `(#NNNNN)` reference — no
conventional-commit prefixes. The commit plan was redone accordingly (D10): code + tests as
one patch-shaped commit `Add rate limiting for the REST API (#43881).`, documentation after.
The artifacts moved to `doc/challenge/` (the challenge README stays at the root as the entry
point) and are committed last.

### Q6. The code is committed. How do I submit a PR on redmine.org?

**A.** There is no PR mechanism on redmine.org — the unit of contribution is a patch file
attached to the ticket, made against trunk; registration is only needed to comment and attach
files (the TaxDome submission needs none of this). The order per their own checklist: first a
short announce comment on #43881 (working on pillar 3, naming the approach, patch to follow),
then attach the patch with tests (`git format-patch`). Post the comment once the trunk port
has actually started.

### Q7. Maybe add the documentation in a single commit? WORKLOG.md still shows 2 unfinished items.

**A.** A single docs commit is fine — nothing prescribes otherwise (final history: two commits
on top of the tag). Both unfinished items are operations outside the repository (push, PR);
the checklist was reworded accordingly.

### Q8. A Redmine committer replied on the ticket: "Is there any reason why you didn't use the existing rate_limit API provided since Rails 7.2?" Conduct research on this issue.

**A.** `ActionController::RateLimiting` is included in `ActionController::Base` in 7.2 as well
as 8.x, so it was available from the start; the recon compared a hand-written filter against
rack-attack and a Rack middleware and never looked at the framework itself. Both branches now
count with Rails, which deleted the custom counter and its unit test.

The public `rate_limit` macro still does not fit, and that is the substance of the reply: `to:`
and `within:` are captured when the class body runs, so they are boot-time constants, while
`rest_api_rate_limit` is an admin setting editable without a restart. Calling `rate_limiting`
from the existing `before_action` keeps the setting and reuses Rails' counter, at the price of
depending on a private method — named up front in the reply, together with the
`configuration.yml` fallback if the maintainers prefer the public macro. Recorded as decision
D11, which reverses D3.
