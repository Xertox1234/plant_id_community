# Deploying the backend to Railway

The Django backend runs on [Railway](https://railway.app); the React frontend is on
Cloudflare Workers (`wrangler.jsonc` at repo root), served at
[houseplant-md.com](https://houseplant-md.com). Prod also routes the API through a
Railway custom domain, `api.houseplant-md.com` — a subdomain of the frontend's own
registrable domain, so cookies are same-site. CORS/CSRF trusted-origin config is
still required regardless (see env vars below); only the cookie `SameSite` policy
depends on whether API and frontend share a registrable domain.

## One-time setup

1. **New Project → Deploy from GitHub repo** → select `plant_id_community`.
2. In the service **Settings → Root Directory**, set `backend`. Railway then
   detects `backend/Dockerfile`. Every other service setting lives in
   `.railway/railway.ts`; apply it with `railway config apply`, as described in
   "Where service config lives" below.
3. **Add PostgreSQL** and **Add Redis** (New → Database). Railway exposes
   `DATABASE_URL` and `REDIS_URL` — reference them from the web service (see below).
4. Set the **environment variables** (Settings → Variables).
5. **Custom domain** (Settings → Networking → Custom Domain): add
   `api.houseplant-md.com`, note the CNAME target Railway returns, then in
   Cloudflare DNS add a CNAME record pointing at it. The live record is
   **proxied (orange cloud)**: on 2026-10-18 `dig +short api.houseplant-md.com`
   returned Cloudflare anycast addresses (104.21.49.65, 172.67.142.81). An
   earlier version of this step said DNS-only; that was never the prod state.
   Two consequences: Cloudflare closes a WebSocket that is idle for about
   100 s, so uvicorn pings every 20 s (`--ws-ping-interval 20` in
   `bin/start.sh`); and the real client is no longer in `X-Forwarded-For`.
   Measured 2026-10-20 with `RATELIMIT_LOG_RESOLUTION`: XFF arrives as
   `<cloudflare-edge>, <upstream proxy>`, `REMOTE_ADDR` is a Railway internal
   address that changes per request, and `X-Real-IP` holds the client. A
   forged `X-Real-IP` or XFF from the client is overwritten upstream. So prod
   uses `RATELIMIT_CLIENT_IP_META_KEY=HTTP_X_REAL_IP` (set once its
   `railway.ts` declaration was applied; the environment variable behind the
   Django setting `RATELIMIT_CLIENT_IP_HEADER`, renamed in todo 718), which takes precedence over
   `RATELIMIT_TRUSTED_PROXY_COUNT`. No proxy count can find the client here:
   until then every per-IP limit (HTTP and the live socket gate) keyed on
   the changing internal address and never tripped.
6. Deploy. The Docker build bakes `collectstatic`; `preDeployCommand` runs
   migrations + the forum seed; the start command only starts the server and the worker (see below).

## Where service config lives — `.railway/railway.ts` (todo 397)

Both services, `plant_id_community` and `forum-prune-cron`, are configured by
**Railway Infrastructure as Code**: `.railway/railway.ts` at the repo root,
which holds the whole project, databases and volumes included. `backend/railway.json`
and `backend/railway.cron.json` were deleted in todo 397. Railway stopped reading
Config as Code on 2026-12-01, and the dashboard values it would have fallen back
to were stale pre-Dockerfile settings: a plain gunicorn start, so no Celery
worker and no FCM credentials, and nothing would have alarmed.

**Railway does not read `.railway/` at deploy time.** A deploy uses the
service's stored settings, and the file only changes those settings when
someone runs the CLI:

```bash
npm install                  # root devDependency `railway` (the TS SDK)
railway config plan          # read-only; shows the diff against production
railway config apply         # writes the service settings after confirmation
```

**CI applies it on merge.** A PR that touches `.railway/` gets a plan
comment from `.github/workflows/railway-plan.yml`, and merging it runs
`railway-apply.yml`, which applies exactly that pinned plan. Both need the
`RAILWAY_TOKEN` secret (a Railway project token for `production`) and fail
loudly without it. Three cases still need a human:

- **Destructive plans fail on purpose** (`confirm-destructive: false`). Apply
  a deletion by hand after reading the plan.
- **Drift fails the apply.** A dashboard edit or another apply since the plan
  changes the environment's `configEtag`. Re-push the PR to re-plan.
- **An apply updates settings only.** Each service picks them up on its next
  deployment.

Running `railway config plan` locally stays safe at any time; "already up to
date" means the file and prod agree.

Rules the file has taught us:

- **It describes the whole project, and anything left out of the file is
  planned as a destroy.** Postgres, Redis and both volumes are in it for that
  reason. Read every `-` line of a plan before applying.
- **Some values cannot be stored and must stay out of the file.** An apply
  leaves `build.builder: "DOCKERFILE"` and `restartPolicyType: "ON_FAILURE"`
  null, and every later plan proposes them again. Both nulls are correct:
  - a null builder auto-detects `backend/Dockerfile`, verified 2026-09-23 by a
    deploy with no config-as-code file, whose build log reads `load build
    definition from backend/Dockerfile`;
  - ON_FAILURE is Railway's default restart policy, and `restartPolicyMaxRetries: 5`
    is stored.
- **`railway config migrate` produced a wrong file here.** It named the web
  service `backend` (after the directory), so an apply would have created a
  new service. It missed `railway.cron.json` (a non-standard name), and it
  dropped `drainingSeconds`, the restart policy and the builder. The file was
  generated with `railway config pull` instead, then edited by hand.
- **`get-service-config` shows the stored settings, which are now the real
  config.** Before todo 397 they were stale values that `railway.json`
  overrode at deploy time. The deploy log is still the proof of what runs:
  look for `[start] firebase:`, `[start] worker pid … web pid …` and
  `celery@… ready.`

## How a deploy works (DOCKERFILE builder — todo 241)

Railway builds `backend/Dockerfile`, detected from Root Directory `backend`,
instead of generating an image with Railpack or Nixpacks. Deploys auto-trigger from
GitHub `main` (Railway's GitHub connection — no Actions workflow, no staging
environment): **merging to `main` IS deploying**. Each piece below was placed
where it is for a reason — moving it breaks prod in a way local testing won't
show:

- **Why not Nixpacks/Railpack**: Nixpacks generates a Dockerfile with
  `ARG`+`ENV` lines for every service variable, baking secrets into image
  layers (BuildKit's `SecretsUsedInArgOrEnv` lint flagged 9). Railpack copies
  only `requirements.txt` before `pip install`, which breaks the editable
  `-e ./packages/wagtail_forum` requirement. The hand-written Dockerfile
  declares NO `ARG`s and `COPY . .`s before installing — see its header
  comments.
- **Python version** is one patch, written in three places that must agree:
  `.python-version`, `backend/.python-version` and the Dockerfile's
  `FROM python:3.13.18-slim` (todo 709). A Dependabot patch bump changes only
  the Dockerfile, so move both version files in the same PR.
- **`collectstatic` runs at BUILD time** (a `RUN` step), never at container
  start: on the slim runtime image the filesystem copies ~3 s/file (262 files
  ≈ 13 min), which eats the whole healthcheck window so gunicorn never starts.
  Build infra does it in ~1.5 s. It also can't move to `preDeployCommand` —
  that container's filesystem is separate from the serving container, so its
  output never reaches gunicorn. (Django 6 note: `STATICFILES_STORAGE` in
  settings.py is deprecated-and-ignored — removed in Django 5.1, superseded by
  `STORAGES` — so collectstatic is plain file copying, no manifest; the
  setting is vestigial.)
- **Migrations run in `preDeployCommand`** (`migrate --noinput` +
  `seed_default_forum`). If it fails, Railway halts the deploy and the
  previous deployment keeps serving — zero-downtime failure, unlike a
  migration wedged inside the start command.
- **`startCommand` is wrapped in `sh -c`**: with a DOCKERFILE builder the
  command is exec'd with no shell, so a bare `$PORT` reaches gunicorn as the
  literal string `$PORT` ("Error: '$PORT' is not a valid port number"). The
  old Nixpacks command only worked because `collectstatic && gunicorn` forced
  a shell via `&&`.
- **The healthcheck is load-bearing**: Railway marks a deploy SUCCESS when the
  container *starts*, not when it serves. `healthcheckPath` makes Railway wait
  for a 200 before swapping traffic; on timeout (300 s) the old deployment
  stays live. Railway probes with `Host: healthcheck.railway.app` over plain
  HTTP, so settings.py appends that host to `ALLOWED_HOSTS` and exempts the
  health path from the SSL redirect (`SECURE_REDIRECT_EXEMPT`) — removing
  either fails every future deploy at the healthcheck.

## Required environment variables (web service)

| Variable | Value |
|----------|-------|
| `SECRET_KEY` | Django secret, ≥50 chars, no `django-insecure` (copy from `backend/.env`) |
| `JWT_SECRET_KEY` | A **different** secret from `SECRET_KEY` (copy from `backend/.env`) |
| `DEBUG` | `False` |
| `DATABASE_URL` | `${{Postgres.DATABASE_URL}}` (Railway reference) |
| `REDIS_URL` | `${{Redis.REDIS_URL}}` (Railway reference) |
| `ALLOWED_HOSTS` | your Railway domain, e.g. `plantidcommunity-backend.up.railway.app`, plus any custom domain routed here (e.g. `api.houseplant-md.com`) |
| `CORS_ALLOWED_ORIGINS` | the frontend URL(s), comma-separated, e.g. `https://houseplant-md.com,https://www.houseplant-md.com,https://plantidcommunity.william-tower.workers.dev` |
| `CSRF_TRUSTED_ORIGINS` | same frontend URL(s) |
| `SESSION_COOKIE_SAMESITE` | `Lax` if the API is served same-site with the frontend (a subdomain of its registrable domain, e.g. `api.houseplant-md.com` alongside `houseplant-md.com`); `None` only if API and frontend are genuinely cross-site |
| `CSRF_COOKIE_SAMESITE` | same rule as `SESSION_COOKIE_SAMESITE` above |
| `TRUST_PROXY_SSL_HEADER` | `True` — **required**, or `SECURE_SSL_REDIRECT` infinite-loops behind Railway's TLS proxy |
| `PLANT_ID_API_KEY` | from `backend/.env` |
| `PLANTNET_API_KEY` | from `backend/.env` |
| `USE_R2` | `True` once R2 cutover is verified (todo 305) — off keeps media on the local volume/`serve()` route |
| `R2_BUCKET_NAME`, `R2_ACCESS_KEY_ID`, `R2_SECRET_ACCESS_KEY`, `R2_ENDPOINT_URL`, `R2_CUSTOM_DOMAIN` | from the R2 bucket + scoped API token (Cloudflare dashboard) — **critical error if any is unset while `USE_R2=True` and `DEBUG=False`**. Must also be set on `forum-prune-cron` below — it imports the same settings |
| `CLOUDFLARE_ZONE_ID`, `CLOUDFLARE_CACHE_PURGE_TOKEN` | the zone id of the `R2_CUSTOM_DOMAIN` site, and an API token with only Zone > Cache Purge > Purge on that zone. Unset, deleted public photos can stay reachable at Cloudflare for up to a year. Only this service needs them |

`CELERY_BROKER_URL` defaults to `REDIS_URL`; no need to set it unless using a
separate broker. `TRUST_PROXY_SSL_HEADER=True` makes Django trust Railway's
`X-Forwarded-Proto` header so HTTPS is detected (off by default so a
directly-reachable host can't be tricked into thinking plain HTTP is secure).

## After first deploy

- Create an admin user: in the service shell, `python manage.py createsuperuser`.
  Wagtail admin is at `/cms/` (not `/admin/`).
- Set `VITE_API_URL` on the Cloudflare Workers Builds triggers to the same-site
  custom domain (`https://api.houseplant-md.com`) — NOT the bare
  `*.up.railway.app` host, which would make the frontend/API pair cross-site
  again and silently break login under `SESSION_COOKIE_SAMESITE=Lax` — then
  rebuild the frontend. Workers Builds has no manual "rebuild" button; add a
  Deploy Hook (Settings → Builds → Deploy Hooks) and `curl -X POST` its URL.

## Background jobs & scheduling — current topology (forum ops, todo 261 / H21 → todo 335)

**Current prod topology (since 2026-09-05, todo 335): the web service runs
the web server AND a Celery worker in the same container** via `bash bin/start.sh`
(the `start` field in `.railway/railway.ts`), plus the `forum-prune-cron` service for
`prune_forum_tombstones`. Since todo 340 the worker also **embeds Celery
beat** (`-B`, schedule file `/tmp/celerybeat-schedule`) for
`CELERY_BEAT_SCHEDULE` — today the weekly forum digest (Monday 09:00 UTC,
`send_forum_weekly_digest` → `manage.py send_forum_digest`). Two mechanisms,
deliberately: the cron service runs one-off maintenance commands on its own
container; beat runs package-scheduled jobs inside the worker. Both are safe to
double-fire: the digest command holds a cache run-lock and stamps
`last_digest_sent_at` per member before advancing, and a run killed by the
task's 25-minute soft limit re-enqueues itself to finish the members still due.

`bin/start.sh` starts `celery -A plant_community_backend worker -B
--schedule=/tmp/celerybeat-schedule --loglevel=info --concurrency=2
--max-tasks-per-child=500` and the web server (uvicorn on the ASGI app since
live forum replies slice 1, 2026-10-18) as siblings and supervises them with
three rules (self-test `bash backend/bin/test-start.sh`, run by CI in the
Django-checks job; on macOS run it in Docker — `docker run --rm -v
"$PWD/bin:/w" -w /w bash:5.2 bash test-start.sh` — because it needs bash 5.1):

- **the web server exits on its own → the worker is stopped and the script exits 1**,
  so Railway's `ON_FAILURE` policy (5 container restarts, `.railway/railway.ts`)
  restarts the container.
- **the worker exits on its own (any status, even 0) → restarted in-container**
  after `WORKER_RESTART_DELAY` (5 s), up to `WORKER_MAX_RESTARTS` (5) times,
  while the web server keeps serving; every restart is logged as
  `[start] worker exited with status N; restart k/5`. Past the budget the
  script exits 1 and the failure escalates to a container restart. A dead
  worker must never quietly leave the web server serving a queue nobody drains (the
  2026-07 → 2026-09-05 topology in the History section), but one flaky worker
  crash must not spend the bounded container-restart budget either — that
  budget is shared with the web tier, and exhausting it stops the service.
- **SIGTERM (redeploy, `railway redeploy`) → forwarded to both, exit 0.**
  `drainingSeconds: 60` in `.railway/railway.ts` is what gives the worker's warm
  shutdown time to finish in-flight tasks — Railway's default is **0 s** between
  SIGTERM and SIGKILL (deployment-teardown docs).

`CELERY_BROKER_CONNECTION_RETRY_ON_STARTUP = True` keeps a worker that boots
before Redis answers retrying instead of exiting (Celery gives up after
`broker_connection_max_retries`, default 100, after which the restart budget
above applies). `CELERY_WORKER_PREFETCH_MULTIPLIER = 1` limits what a hard kill
can strand to one reserved message per pool process — the forum tasks ack early
on purpose, because a redelivered `send_forum_email_batch` would double-email
(`sync_blog_page_chunks`, idempotent, is the one `acks_late=True` exception).

What the worker now delivers, gated by env: **reply emails** (`EMAIL_HOST` is
Resend SMTP with credentials set in prod — live), **topic summaries** for
premium users (`OPENAI_API_KEY` — live, bounded by the summary budget),
**push** (`FIREBASE_CREDENTIALS_B64` and the VAPID keys were present on
2026-10-12, names only, `docs/operations/notification-baseline.md`; with them
unset a push with recipients logs an ERROR, todo 623), and
`sync_blog_page_chunks` (dark behind `FORUM_RAG_ENABLED`).

### Operating the worker

- **Is it alive?** `railway ssh -- celery -A plant_community_backend inspect ping`
  (expect `celery@<host>: OK`), or look for `celery@… ready.` in the service
  log next to uvicorn's `Started server process` lines.
- **Not covered by the healthcheck.** Railway's healthcheck probes the web server's
  `/health/` only; a worker stuck retrying the broker or wedged on a task is
  invisible to it. Run the ping above after every deploy that touches Celery
  settings or `bin/start.sh`.
- **Worker-only restart:** `railway ssh -- celery -A plant_community_backend
  control shutdown` makes `start.sh` restart the worker after 5 s (it counts
  against the 5-restart budget until the next container restart). Never
  `kill` the web server to "restart the app" — that is the exit-1 path; use
  `railway redeploy`, which also resets the budget.
- **Beat liveness:** `celery inspect ping` proves the worker is up, not that
  beat is ticking. Check `railway logs` for `beat: Starting...` after every
  worker (re)start and, on Mondays, for `[EMAIL] forum weekly digest:
  starting`; a wrong task name in `CELERY_BEAT_SCHEDULE` only logs an error
  (`test_weekly_digest_is_scheduled_on_a_registered_task` pins it). A
  worker-only restart also restarts beat — a due entry can re-fire, which the
  digest command's run-lock absorbs.
- **Alerts (todo 623).** Sentry is the alert channel once `SENTRY_DSN` is
  set. Each `CELERY_BEAT_SCHEDULE` entry is a Sentry Cron Monitor
  (`plant_community_backend/sentry_config.py`): a **missed** check-in means
  beat did not enqueue (worker or beat down), a **timeout** means the task
  did not finish within the monitor's max runtime (the queue is backed up).
  ERROR logs become Sentry events: a refused enqueue (`(broker: …)`), retries
  exhausted, `[DELIVERY] … overdue` (the outbox is not draining) and `[PUSH]
  … is not configured`. Owner follow-up: in Sentry, set an alert rule on
  monitor failures and on new `error` events for this project; the monitors
  appear after their first check-in.
- **Recovery, in order.** (1) `celery inspect ping` and the log lines above:
  is the worker up and is beat ticking? (2) A worker that is down or wedged:
  worker-only restart, then `railway redeploy` if it does not come back.
  (3) Broker errors: check the Redis service, then let reconciliation catch
  up. Nothing needs re-sending by hand: outbox rows stay pending and the next
  passes re-drive them, a weekly run's failed members stay due, and a care
  reminder not pushed is still unclaimed. (4) Afterwards,
  `python manage.py delivery_outcomes --hours 24` shows what was sent,
  retried, failed and suppressed. Rows older than 24 h were expired, not
  sent; that is deliberate (a day-old reply notice is worth less than none).
  (5) Never purge the queue to "fix" a backlog without measuring and
  recording it first (see Purging).
- **Single scheduler.** Beat runs inside this one worker (`-B`). Do not add a
  second worker with `-B`, or a beat service beside it: every entry would fire
  twice. If the worker ever needs a second container, move beat to its own
  single-replica service first and drop `-B` from every worker (see
  `backend/docs/patterns/domain/celery.md`, "One scheduler").
- **Queue depth:** over `railway ssh`, `python manage.py shell -c` with
  `redis.from_url(settings.CELERY_BROKER_URL).llen("celery")`.
- **Broker db:** the web service sets `CELERY_BROKER_URL=${{Redis.REDIS_URL}}/1`
  (reference variable, 2026-09-05) so the broker and result backend live in
  Redis db 1, apart from the Django cache in db 0 — django-redis's
  `cache.clear()` is an unscoped `FLUSHDB`, and with a shared db it would also
  delete every queued task. Set the same variable on any future worker service.
  The settings default (`REDIS_URL` as-is) is dev-only.
- **Purging:** `railway ssh -- celery -A plant_community_backend purge -f`
  deletes every queued message in the configured broker — measure (`LLEN`) and
  record first; it is irreversible. The pre-worker backlog (429 stale messages
  in db 0 on 2026-09-05: 209 push batches, 208 email batches, 12 direct pushes)
  was purged before the first worker start so weeks-old reply emails were not
  sent; the db-1 broker started empty. Those messages all carried
  `ignore_result: False` — per-task options are baked into each message at
  enqueue time, so a backlog produced before audit L3 would have written result
  rows when consumed; that is expected, not a sign the L3 fix missed.
- **Sizing:** the container's cgroup ceilings are 24 vCPU / 24 GB with ~450 MB
  in use before the worker; prefork concurrency 2 adds about three Django
  processes. Raise `CELERY_CONCURRENCY` (env) rather than editing the script —
  and count Postgres connections when you do: each prefork child keeps its own
  connection open for `CONN_MAX_AGE` (600 s in prod), on top of the web process's (which runs with
  `DB_CONN_MAX_AGE=0`), so
  concurrency N adds N long-lived connections (todo 331 is what exhausting
  them looks like).
- **A second service instead?** Same repo + root dir, start command from the
  reference section below, and a copy of every env var (`USE_R2` parity
  included). Only worth it if the worker must scale or restart independently
  of the web tier.

### History — the todo-261 deferral (2026-07 → 2026-09-05)

Until 2026-09-05 prod was a single gunicorn service: every forum `.delay()`
was enqueued to Redis and nothing consumed it, so pushes, reply emails and
summaries never ran and the queue grew with no TTL (audit 2026-09-04 H1, todo
335). The deferral reasoning — "push is gated on the unset Firebase key and
summaries need the OpenAI key, so a worker would deliver almost nothing" —
went stale once `OPENAI_API_KEY` (todo 280) and the Resend SMTP credentials
went live. Pruning was moved to the cron service at the time; that part stands.

### Add the tombstone-pruning cron service

Railway cron services run a start command on a schedule, then **must exit** (a
run that doesn't terminate skips the next one). Config lives in the
`forum-prune-cron` block of [`.railway/railway.ts`](../../../.railway/railway.ts)
(until todo 397 it was `backend/railway.cron.json`): daily at `03:00 UTC`
(`cronSchedule` min frequency is 5 min; schedules are UTC), running
`python manage.py prune_forum_tombstones`, with no healthcheck and
`restartPolicyType: NEVER` (a failed prune waits for tomorrow, it does not
crash-loop).

The same nightly start command also runs `prune_forum_notifications` (audit
F108), after `prune_forums` and before `flushexpiredtokens`: it deletes in-app
notifications older than `WAGTAILFORUM_NOTIFICATION_RETENTION_DAYS` (90 days),
read or unread, and exits 0 when retention is off.

**Status: LIVE in `production` since 2026-07-26** as service
`forum-prune-cron`, verified pruning on schedule (evidence below).

#### Current source: the GitHub repo (since 2026-09-08, todo 372)

The service deploys from `Xertox1234/plant_id_community` on `main`, Root
Directory `backend`. Until todo 397 it also had config-as-code
**`backend/railway.cron.json`**. That file is deleted and the service's
Railway Config File setting is cleared, so its schedule, start command and
restart policy come from `.railway/railway.ts`. **Do not re-point the config
file setting at anything.** An empty setting makes Railway auto-detect a
`railway.json` in the build context, and a cron that picks up a web config runs
gunicorn instead of pruning. A merge to `main` redeploys it like every other
service. Verified end-to-end: merging #711
produced deployment `07c9ed09` carrying `commitHash`/`branch: main`, building
`wagtail==8.0` with none of the purged packages.

**The config-as-code path is relative to the REPOSITORY ROOT, not to Root
Directory.** Setting it to `railway.cron.json` — as the original instructions
below said — fails the deployment in four seconds with
`failureStage: SNAPSHOT_CODE`, `failureError: "service config at
'railway.cron.json' not found"`, and *no build log beyond "scheduling build"*.
Those instructions were written in 2026-07 but never executed (the snapshot
route was taken instead), so the error was only discovered when todo 372 finally
ran them. Use `get-deployment-diagnosis` for a failure this early — the build
logs are empty, but the diagnosis carries the exact `failureError`.

**Correction to the old "dashboard-only" claim** (kept because it is still true
of the CLI): there is no CLI flag, and the public GraphQL API rejects the CLI's
stored token (todo 261 — introspection succeeds because Railway's schema is
public, a false positive; every authenticated call returns `Not Authorized`).
But the **Railway MCP is a different auth path and can do it**:
`update-service` sets `rootDirectory` and `railwayConfigFile`, and
`connect-service-source` attaches the repo. Order matters —
`connect-service-source` builds immediately, so set the config file and root
directory *first* or the deploy inherits the web `railway.json` (gunicorn plus a
healthcheck the cron can never pass).

#### Historical: how it was deployed 2026-07-26 → 2026-09-08 (snapshot upload)

**Superseded twice. Do not run these recipes as written.** The repo source
replaced the snapshot upload (todo 372), and `railway.cron.json` no longer
exists (todo 397). A snapshot upload now takes its settings from
`.railway/railway.ts` like any other deploy, so no config file swap is needed.
Kept for the history it explains. Both settings above
become unnecessary when deploying a snapshot directly, because
**Railway reads config-as-code from the root of the uploaded build context**:

```bash
cd backend
cp railway.json /tmp/railway.json.bak
cp railway.cron.json railway.json          # cron config becomes THE config
railway up --service forum-prune-cron --detach
cp /tmp/railway.json.bak railway.json      # restore (use a trap — see below)
```

Upload root *is* `backend/`, so Root Directory is moot; the snapshot's
`railway.json` *is* the cron config, so the config-as-code setting is moot.
Always guard the swap with `trap '…' EXIT` so a failed upload cannot leave the
web service's `railway.json` overwritten in the working tree.

**Tradeoff (why this was abandoned):** a snapshot source means pushes to `main`
do **not** redeploy the cron. That is what todo 372 fixed by attaching the repo;
this tradeoff applies only if you deliberately go back to snapshot uploads.

**This is worse than it sounds, and it bit us — 2026-09-07 (todo 372).** A
Railway `reason: "redeploy"` of a sourceless service **re-runs the build from
the retained upload context**. The service does not serve a frozen image that
quietly ages; it rebuilds the *old tree* from scratch each time. This cron's
2026-09-06 redeploy therefore reinstalled `wagtail-7.4.2`, `Django-6.0.7` and
the `nltk`/`safety`/`bandit`/`llm-0.27.1` subtree that #659 had removed from
`main` the day before. Dependabot reads the repo, and the repo was clean, so
nothing flagged it. **Resolved 2026-09-08** by attaching the repo source above;
before that date, treat any "0 open advisories" claim as covering `main` and the
web container only. The general lesson outlives this service: a container built
from an upload is invisible to every repo-reading scanner.

**Reading what a snapshot actually contains** (no container shell needed):
`get-logs` with `types: ["build"]` on the deployment id, filtered to
`Successfully installed` — a redeploy re-runs the build, so pip's resolved
versions are in the log. pip also prints `(from -r requirements.txt (line N))`,
and those line numbers pin the exact commit the context came from.

**Preferred re-upload recipe** (supersedes the in-place swap above, which is
kept for reference): build the context from git rather than mutating the
checkout — the main checkout usually holds a peer agent's uncommitted work, and
a local tree can be behind `origin/main`.

```bash
CTX=$(mktemp -d)
git archive origin/main backend | tar -x -C "$CTX"
cd "$CTX/backend"
cp railway.cron.json railway.json                  # cron config becomes THE config
railway up -p <projectId> -e production -s forum-prune-cron -d
```

Run it from *inside* the context directory: `railway up <absolute path outside
the linked repo>` fails with a bare `prefix not found`, and `up` takes
`-p/--project`, so the temp directory needs no `railway link`. (macOS has no
`timeout` — don't wrap it.) Verified 2026-09-07: deployment `d467efc6`,
`reason: "deploy"`, build log `Collecting wagtail==8.0 (from -r
requirements.txt (line 201))`.

1. **New → Empty Service** in the same project. *(done — `forum-prune-cron`,
   created with `railway add --service forum-prune-cron`)*
2. ~~**Settings → Root Directory** = `backend`~~ — not needed with the snapshot
   upload above; required only if you attach a GitHub source.
3. ~~**Settings → Config-as-code file** = `railway.cron.json`~~ — same. Note why
   it would matter: a service left on the default `railway.json` inherits the
   web service's gunicorn `startCommand` **and** `healthcheckPath`, so the cron
   would try to serve gunicorn and never pass a healthcheck.
4. **Variables — the cron needs nearly the full production set, not just the
   database.** `validate_environment()` runs at settings *import* time
   (`plant_community_backend/settings.py:1553`) and raises
   `ImproperlyConfigured` when `DEBUG=False`, so a management command that
   never serves a request still fails to boot without these. Set them as
   cross-service references (no secret duplication):

   | Variable | Value | Why it is required |
   |----------|-------|--------------------|
   | `DATABASE_URL` | `${{Postgres.DATABASE_URL}}` | the rows being pruned (private networking; no public domain needed) |
   | `REDIS_URL` | `${{Redis.REDIS_URL}}` | **critical error if unset when `DEBUG=False`, and the value is live-`ping`ed at import** |
   | `SECRET_KEY` | `${{plant_id_community.SECRET_KEY}}` | `config("SECRET_KEY")` raises outright in production (`settings.py:48`); also min 50 chars + no insecure patterns |
   | `JWT_SECRET_KEY` | `${{plant_id_community.JWT_SECRET_KEY}}` | **no default, required in ALL environments** (`settings.py:596`); min 50 chars and must differ from `SECRET_KEY`. This one is *not* covered by `validate_environment()` — it raises earlier, and omitting it crash-looped the first real cron run |
   | `PLANT_ID_API_KEY` | `${{plant_id_community.PLANT_ID_API_KEY}}` | critical in production; also length-validated (min 32) |
   | `ALLOWED_HOSTS` | `${{plant_id_community.ALLOWED_HOSTS}}` | critical when unset or left at the localhost default |
   | `CSRF_TRUSTED_ORIGINS` | `${{plant_id_community.CSRF_TRUSTED_ORIGINS}}` | critical in production |
   | `CORS_ALLOWED_ORIGINS` | `${{plant_id_community.CORS_ALLOWED_ORIGINS}}` | critical when unset or left at the placeholder default |
   | `DEBUG` | `${{plant_id_community.DEBUG}}` | keeps the cron on the same branch as the web service |
   | `USE_R2`, `R2_BUCKET_NAME`, `R2_ACCESS_KEY_ID`, `R2_SECRET_ACCESS_KEY`, `R2_ENDPOINT_URL`, `R2_CUSTOM_DOMAIN` | `${{plant_id_community.*}}` (same names) | same `validate_environment()` block as the web service — omitting these while `USE_R2=True` crash-loops the cron identically to a missing `REDIS_URL` above (todo 305) |
   | `CELERY_BROKER_URL` | `${{plant_id_community.CELERY_BROKER_URL}}` | not needed to start, but without it the jobs this service queues (clearing a deleted preview image from Cloudflare's cache, for one) go to Redis db 0, and the worker reads db 1 |

   An earlier revision of this runbook said "`REDIS_URL` is not required for
   pruning" — that was wrong. Pruning itself touches no cache, but settings
   import refuses to complete without a reachable Redis, so the cron would have
   crash-looped nightly.

5. Deploy. **Verify two separate things:**
   - *The schedule is registered* — the deployment manifest reports
     `cronSchedule: "0 3 * * *"` (`railway status --json`). Checkable at once.
     Note the manifest field is the reliable one; the service-instance-level
     `cronSchedule` reads `None` even when the cron is working.
   - *The command actually runs in the prod container* — the deploy log shows
     `Pruned N tombstone row(s) older than 30 day(s).` and the run exits 0.

   **A deploy does NOT trigger a run** (confirmed empirically 2026-07-26: a
   successful deploy left the deploy log completely empty). Only the schedule
   fires it, roughly 1–2 minutes after the nominal time — a `32 14 * * *` test
   schedule fired at `14:34:15Z`. To verify without waiting for 03:00 UTC,
   temporarily deploy with a `cronSchedule` a few minutes out, capture the log,
   then restore `0 3 * * *` (now: `railway config apply` from an unchanged
   `.railway/railway.ts`, which puts the schedule back).

   Reading logs: `railway logs <deployment-id> --service forum-prune-cron
   --deployment --lines 60`. Pass the deployment id explicitly — the default
   ("most recent successful deployment") can resolve to a superseded one and
   return nothing. Also note the log stream tags ordinary INFO lines as
   `[ERRO]`; that prefix is not a real error.

### Worker start command (reference)

The co-located worker is started by `bin/start.sh` (see "Background jobs &
scheduling" above). For a standalone service the equivalent command is:

```bash
celery -A plant_community_backend worker --loglevel=info --concurrency=2 --max-tasks-per-child=500
```

Add `--beat` (or a separate beat service) only if you move scheduling off the
cron service above. `CELERY_BROKER_URL` defaults to `REDIS_URL`, which is not
the db the worker reads: set it there too.

**Media storage** is on Cloudflare R2 (`USE_R2=True`, see the env var
tables above) — served from `media.houseplant-md.com`, not gunicorn.
Cut over live 2026-08-31 (todo 305): synced, verified, `serve()` route
removed. The old `/app/media` Railway volume (PR #539's pre-R2 stopgap)
is redundant now and can be deleted once you've confirmed nothing still
references it.

## Known gaps to address later

- **Firebase Admin SDK** (mobile auth + garden sync) loads credentials from a file
  path (`GOOGLE_APPLICATION_CREDENTIALS` / `FIREBASE_CREDENTIALS_PATH`). On Railway,
  provide the service-account JSON via an env var written to a file at startup. Not
  required for the web frontend.
- **Empty database.** A fresh deploy has no content. Add content via the Wagtail
  admin, or migrate existing local data separately.
