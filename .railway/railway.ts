// Applied to production by .github/workflows/railway-apply.yml on merge to main,
// after railway-plan.yml posts the plan on the PR. Railway never reads this file
// at deploy time; an edit changes nothing until that apply runs.
import { defineRailway, github, postgres, preserve, project, redis, service, volume } from "railway/iac";

export default defineRailway(() => {
  const plant_id_community = github("Xertox1234/plant_id_community", { checkSuites: false, rootDirectory: "backend" });

  const Postgres = postgres("Postgres", { region: "us-west2" });
  Postgres.networking = { privateNetworkEndpoint: "postgres", tcpProxies: { "5432": {} } };
  const Redis = redis("Redis", { region: "us-west2" });
  Redis.deploy = { startCommand: "/bin/sh -c \"rm -rf $RAILWAY_VOLUME_MOUNT_PATH/lost+found/ && exec docker-entrypoint.sh redis-server --requirepass $REDIS_PASSWORD --save 60 1 --dir $RAILWAY_VOLUME_MOUNT_PATH\"" };
  Redis.networking = { privateNetworkEndpoint: "redis", tcpProxies: { "6379": {} } };
  const redisVolume = volume("redis-volume", { alerts: { usage: { "100": {}, "80": {}, "95": {} } }, allowOnlineResize: true, region: "us-west2", sizeMB: 5000 });
  const postgresVolume = volume("postgres-volume", { alerts: { usage: { "100": {}, "80": {}, "95": {} } }, allowOnlineResize: true, region: "us-west2", sizeMB: 5000 });
  const plant_id_community2 = service("plant_id_community", {
    source: plant_id_community,
    // No `build.builder`: Railway will not store DOCKERFILE through IaC (an
    // apply leaves it null and every later plan proposes it again). Null is
    // what we want: Railway then detects backend/Dockerfile, verified
    // 2026-09-23 by a deploy with no railway.json (todo 397). Railpack cannot
    // build this backend (editable -e ./packages/wagtail_forum), so never set
    // RAILPACK or NIXPACKS here, and never rename the Dockerfile.
    //
    // bin/start.sh co-locates the Celery worker with uvicorn (todo 335) and
    // materializes FIREBASE_CREDENTIALS_B64 for FCM push (todo 286). A plain
    // uvicorn start command runs neither, and nothing alarms.
    start: "bash bin/start.sh",
    preDeploy: "python manage.py migrate --noinput && python manage.py seed_default_forum && python manage.py seed_default_badges",
    healthcheck: "/api/v1/plant-identification/health/",
    healthcheckTimeout: 300,
    // restartPolicyType is omitted: ON_FAILURE is Railway's default and is
    // stored as null. The cap of 5 is what matters, since start.sh exits 1
    // when the web server dies and every container restart spends from it.
    //
    // limitOverride caps each container at 21 vCPU. It was set in the
    // dashboard, and the first CI plan (PR #805) proposed resetting it because
    // this file left it out. It is kept here deliberately.
    deploy: { drainingSeconds: 60, restartPolicyMaxRetries: 5, limitOverride: { containers: { cpu: 21 } } },
    replicas: { "sfo": 1 },
    domains: ["api.houseplant-md.com"],
    networking: { privateNetworkEndpoint: "plantidcommunity" },
    // The Scan 2.0 caps (SCAN_* allowances, PLANT_ID_DAILY_QUOTA and the
    // other PLANT_ID_* quotas) are deliberately not declared: their code
    // defaults apply. Declare one here only after it has been set on Railway
    // by hand. What preserve() does with a variable Railway does not have is
    // unverified, and an empty value would crash the settings import
    // (cast=int on ""). R2_SCANS_BUCKET_NAME is declared on both services.
    // EMAIL_SENDER_NAME and EMAIL_SENDER_ADDRESS (todo 703) are undeclared for
    // the same reason: blank until the owner sets them at launch (todo 724),
    // and then declared here as preserve(). CLOUDFLARE_ZONE_ID and
    // CLOUDFLARE_CACHE_PURGE_TOKEN too: declare both once they are set.
    env: { ALLOWED_HOSTS: preserve(), API_PUBLIC_URL: preserve(), CELERY_BROKER_URL: preserve(), CORS_ALLOWED_ORIGINS: preserve(), CSRF_COOKIE_SAMESITE: preserve(), CSRF_TRUSTED_ORIGINS: preserve(), DATABASE_URL: preserve(), DEBUG: preserve(), DEFAULT_FROM_EMAIL: preserve(), DISABLE_COLLECTSTATIC: preserve(), EMAIL_BACKEND: preserve(), EMAIL_HOST: preserve(), EMAIL_HOST_PASSWORD: preserve(), EMAIL_HOST_USER: preserve(), EMAIL_PORT: preserve(), EMAIL_USE_TLS: preserve(), ENABLE_FILE_LOGGING: preserve(), FIREBASE_CREDENTIALS_B64: preserve(), FIREBASE_PROJECT_ID: preserve(), FORUM_LIVE_UPDATES_ENABLED: preserve(), FORUM_RAG_ENABLED: preserve(), FORUM_VECTOR_SEARCH_ENABLED: preserve(), FRONTEND_BASE_URL: preserve(), GOOGLE_OAUTH2_CLIENT_ID: preserve(), GOOGLE_OAUTH2_CLIENT_SECRET: preserve(), HEADLESS_PREVIEW_CLIENT_URL: preserve(), JWT_SECRET_KEY: preserve(), OPENAI_API_KEY: preserve(), ORPHAN_FIREBASE_PRUNE_ENABLED: preserve(), PLANTNET_API_KEY: preserve(), PLANT_HEALTH_API_KEY: preserve(), PLANT_ID_API_KEY: preserve(), PORT: preserve(), R2_ACCESS_KEY_ID: preserve(), R2_BUCKET_NAME: preserve(), R2_CUSTOM_DOMAIN: preserve(), R2_ENDPOINT_URL: preserve(), R2_SCANS_BUCKET_NAME: preserve(), R2_SECRET_ACCESS_KEY: preserve(), RATELIMIT_CLIENT_IP_META_KEY: preserve(), RATELIMIT_LOG_RESOLUTION: preserve(), RATELIMIT_TRUSTED_PROXY_COUNT: preserve(), REDIS_URL: preserve(), RESEND_API_KEY: preserve(), RESEND_WEBHOOK_SECRET: preserve(), SECRET_KEY: preserve(), SENTRY_DSN: preserve(), SENTRY_PROFILES_SAMPLE_RATE: preserve(), SENTRY_TRACES_SAMPLE_RATE: preserve(), SESSION_COOKIE_SAMESITE: preserve(), SITE_URL: preserve(), TREFLE_API_KEY: preserve(), TRUST_PROXY_SSL_HEADER: preserve(), USE_R2: preserve(), VAPID_PRIVATE_KEY: preserve(), VAPID_PUBLIC_KEY: preserve(), WAGTAILFORUM_SPAM_BACKEND: preserve() },
  });
  const forumPruneCron = service("forum-prune-cron", {
    source: plant_id_community,
    // Builder left null for the same reason as plant_id_community above.
    //
    // A Dockerfile service's start command runs in exec form, with no shell
    // (docs.railway.com/deployments/start-command), so `&&` needs the
    // /bin/sh -c wrapper, like Redis's start command above. Without it `&&`
    // reaches manage.py as an argument and the tombstone prune fails too.
    // `&&` means a failed step skips the steps after it that night, and the
    // run shows as failed.
    //
    // flushexpiredtokens (simplejwt's token_blacklist, todo 498) deletes
    // the OutstandingToken rows of refresh tokens past their 7-day expiry.
    // Every mobile token exchange mints one, about one per 15 minutes of use
    // now that a 401 re-exchanges silently, and nothing else removes them.
    //
    // prune_forums (todo 679) unpublishes topics past a forum's own prune
    // threshold; it does nothing for a forum with pruning off (the default).
    //
    // prune_forum_notifications (audit F108) deletes in-app notifications
    // older than WAGTAILFORUM_NOTIFICATION_RETENTION_DAYS (90), read or
    // unread. With retention off it exits 0, so the chain carries on.
    //
    // expire_unverified_accounts deletes password accounts whose email was
    // never verified. It ran with --dry-run until the owner had read the
    // nightly "[PRUNE] unverified accounts: ..." counts (todo 485: 0
    // candidates every night 2026-10-01..2026-10-11). It deletes accounts,
    // so it goes last.
    start: "/bin/sh -c \"python manage.py prune_forum_tombstones && python manage.py prune_link_preview_images && python manage.py prune_forums && python manage.py prune_forum_notifications && python manage.py flushexpiredtokens && python manage.py expire_unverified_accounts\"",
    replicas: { "us-west2": 1 },
    deploy: { cronSchedule: "0 3 * * *", restartPolicyType: "NEVER" },
    env: { ALLOWED_HOSTS: preserve(), CORS_ALLOWED_ORIGINS: preserve(), CSRF_TRUSTED_ORIGINS: preserve(), DATABASE_URL: preserve(), DEBUG: preserve(), JWT_SECRET_KEY: preserve(), PLANT_ID_API_KEY: preserve(), R2_ACCESS_KEY_ID: preserve(), R2_BUCKET_NAME: preserve(), R2_CUSTOM_DOMAIN: preserve(), R2_ENDPOINT_URL: preserve(), R2_SCANS_BUCKET_NAME: preserve(), R2_SECRET_ACCESS_KEY: preserve(), REDIS_URL: preserve(), SECRET_KEY: preserve(), SITE_URL: preserve(), USE_R2: preserve() },
  });

  return project("PlantID Community", {
    resources: [Postgres, plant_id_community2, forumPruneCron, Redis, redisVolume, postgresVolume],
  });
});
