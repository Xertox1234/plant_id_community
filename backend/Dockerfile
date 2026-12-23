# Backend image for Railway (DOCKERFILE builder).
#
# Why a Dockerfile instead of NIXPACKS/RAILPACK (todo 241):
#   1. Secrets: with the DOCKERFILE builder Railway only exposes build-time
#      variables that are explicitly declared with `ARG`. This file declares
#      NONE, so no app secrets are passed into the build — nothing is baked into
#      image layers (NIXPACKS emitted `ENV SECRET_KEY=...` etc. and tripped the
#      BuildKit `SecretsUsedInArgOrEnv` lint).
#   2. Editable local packages: `requirements.txt` installs `-e ./packages/
#      wagtail_forum` and `-e ./packages/wagtail_events`. RAILPACK copies only
#      requirements.txt before `pip install` and fails ("not a valid editable
#      requirement"). Here we `COPY . .` first, so the local package paths exist
#      at install time.
#
# Pinned to a patch (todo 709, owner decision 2026-11-17: stay on 3.13), so a
# deploy never changes Python on its own and Dependabot proposes patch bumps.
# Keep the same patch in `.python-version` and `backend/.python-version`: CI's
# backend jobs read the root file, and Dependabot bumps only this line.
FROM python:3.13.18-slim

# System deps: libpq for psycopg, build-essential as a safety net for any
# dependency that lacks a cp313 wheel, gettext for `msgfmt` (the compilemessages
# step below). It must be `gettext`, NOT `gettext-base` — the latter ships only
# gettext/ngettext/envsubst and omits msgfmt, which fails compilemessages with
# "Can't find msgfmt". Apt lists are dropped to keep the layer small.
RUN apt-get update \
    && apt-get install -y --no-install-recommends build-essential libpq-dev gettext \
    && rm -rf /var/lib/apt/lists/*

# PYTHONTZPATH="" makes zoneinfo read the pinned `tzdata` package. Python
# otherwise prefers the base image's copy, and an old one puts every Alberta
# event an hour out from November to March.
ENV PYTHONTZPATH="" \
    PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    PIP_NO_CACHE_DIR=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1

WORKDIR /app

# Copy the full build context BEFORE installing so the `-e ./packages/...` lines
# resolve. No secret ARG/ENV above this line → no secrets in image layers.
COPY . .

# requirements.txt is the production lock only (todo 708): the dev and test
# tools are in requirements-dev.txt and never reach the image. settings.py adds
# debug_toolbar/django_extensions only when installed, so the DEBUG=True build
# steps below run without them.
RUN pip install --upgrade pip && pip install -r requirements.txt

# Compile translation catalogs at BUILD time. Django reads the compiled `.mo`,
# never the `.po`, and `.mo` is gitignored as a build artifact — so without this
# step wagtail_forum's catalogs ship inert and every locale silently falls back
# to the msgid. compilemessages walks the tree from cwd collecting `locale/`
# dirs; here that resolves to exactly packages/wagtail_forum/wagtail_forum/locale
# (verified: it is the only `locale/` in the COPY'd context, and `venv/` is
# .dockerignored so Django's and Wagtail's own pre-compiled catalogs are outside
# the walk). `-i venv` is belt-and-braces in case that .dockerignore entry ever
# goes away. Runs BEFORE collectstatic so the walk doesn't traverse the
# freshly-collected static tree. Same throwaway build-only env prefix as the
# collectstatic line below — see that comment for why it's inline and safe.
RUN DEBUG=True JWT_SECRET_KEY=build-only-throwaway-value-not-a-real-key-000000000000000 DATABASE_URL=sqlite:////tmp/build.sqlite3 python manage.py compilemessages -i venv --verbosity 1  # pragma: allowlist secret

# Collect static assets at BUILD time so the runtime start command only starts the server.
# Why: in Railway's runtime container under python:3.13-slim, `collectstatic` copies
# each file pathologically slowly (~3s/file × 262 ≈ 13min — a filesystem-perf issue,
# proven by a --verbosity 2 diagnostic deploy), which ate the whole healthcheck window
# so the web server never started. Running it once here (build infra, not healthcheck-gated)
# moves that cost off the deploy path. The env vars are throwaway, build-only, and
# inline on RUN (NOT ENV/ARG instructions) → nothing is baked into image layers and the
# SecretsUsedInArgOrEnv lint is not tripped. DEBUG=True lets settings import without the
# prod/Redis validation. The trailing `# pragma` is a shell comment (command still runs)
# that tells detect-secrets the throwaway JWT value is intentional, not a real secret.
RUN DEBUG=True JWT_SECRET_KEY=build-only-throwaway-value-not-a-real-key-000000000000000 DATABASE_URL=sqlite:////tmp/build.sqlite3 python manage.py collectstatic --noinput --verbosity 1  # pragma: allowlist secret

# The Railway service's start command (`.railway/railway.ts`) overrides this at deploy time
# (`bash bin/start.sh`: uvicorn on the ASGI app + the co-located Celery worker, todo 335 —
# migrate/seed run in preDeployCommand, static baked above).
# CMD is a sane fallback for a bare `docker run`; secrets are injected at runtime.
EXPOSE 8000
CMD ["env", "DB_CONN_MAX_AGE=0", "uvicorn", "plant_community_backend.asgi:application", "--host", "0.0.0.0", "--port", "8000", "--workers", "2", "--no-proxy-headers", "--ws-ping-interval", "20", "--ws-ping-timeout", "20", "--timeout-graceful-shutdown", "50", "--limit-concurrency", "500", "--ws-max-size", "4096", "--lifespan", "off"]
