# Web — React 19 / TypeScript / Tailwind CSS 4

## Commands

```bash
cd web

npm run dev           # http://localhost:5174
npm run build         # production build (runs type-check first — must pass)
npm run type-check    # TypeScript compilation check (zero errors required)
npm run lint          # ESLint
npm run test          # Vitest (unit + component)
npm run test:watch    # watch mode for development
npm run test:e2e      # Playwright E2E (auto-starts dev servers)
npm run test:e2e:ui   # Playwright UI — best for debugging E2E failures
```

## Conventions

- **All source files** must be `.ts` or `.tsx`. No `.js` files in `src/`.
- **React Router** — always import from `react-router-dom`, never `react-router`. The latter causes silent runtime failure.
- **TypeScript strictness** — `strict: false` for now. Avoid `any`; use `unknown` for truly unknown types. New types go in `src/types/`.
- **User-generated HTML** — always sanitize with `DOMPurify` before rendering. Never set `dangerouslySetInnerHTML` with raw user input.
- **CSRF** — include `X-CSRFToken` header and `credentials: 'include'` on all mutating requests to the backend.
- **Auth is cookie-based** — the session cookie is set by Django on login; do not send an `Authorization: Bearer` header. All services authenticate via cookie only.

## Deployment

The React app is deployed to **Cloudflare Workers** as a static-assets site. Config is in `wrangler.jsonc` at the repo root.

```bash
# From repo root (not web/)
npm run deploy    # wrangler deploy — push to Cloudflare
npm run preview   # wrangler dev — local Workers emulation
```

The `assets.directory` points at `web/dist` (the Vite build output — **not** the `web/` source dir, whose dev-only `index.html` loads `/src/main.jsx` and 404s/blanks in prod). So run `npm run build` inside `web/` first to produce `web/dist/`, then `npm run deploy` from root.

## CI

`web-ci.yml` gates every PR: TypeScript check (`tsc --noEmit`), ESLint, Vitest unit tests (`vitest --run`), and `npm run check:classes` (`vite build`, then `scripts/check-tailwind-classes.mjs` fails on any class token the built CSS does not define; todo 399). No external services required.

Coverage thresholds in `vitest.config.ts` (80% statements/lines/branches/functions) are **advisory/local-only** — they are documented there as such. CI does not run `--coverage`, so the threshold is never enforced in the pipeline. Current measured coverage is ~79–81% depending on metric; enforce once the suite is above the floor.

E2E (Playwright) is excluded from CI for now — run locally with `npm run test:e2e`.

### Gotcha: E2E auth tests are deliberately project-scoped

`POST /api/v1/auth/login/` is IP-rate-limited to 5/15m, and every POST counts
(not just failures). So real-login tests are scoped, not run everywhere (todo 329):

| File                    | Projects                  | Why                                                                                                                                                                                                                                                                                                                                                         |
| ----------------------- | ------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `e2e/login.spec.js`     | `chromium` only           | 2 real login POSTs per project. One project + 2 setups = 4 of the 5 budget.                                                                                                                                                                                                                                                                                 |
| `e2e/auth.spec.js`      | the 2 `*-authenticated`   | needs `storageState`; it failed outright under unauthenticated projects                                                                                                                                                                                                                                                                                     |
| `e2e/my-plants.spec.ts` | `chromium-my-plants` only | reseeds with `--reset`, which removes every plant of the e2e user. Its setup project `setup-chromium-my-plants` depends on both `*-authenticated` projects, so it runs after them (no race with canopy-areas at any worker count) and logs in again with its own state file. That setup resets the rate limit before its login, so it costs 1 of a fresh 5. |
| `e2e/events.spec.ts`    | `chromium-events` only    | reseeds with `seed_events_demo --reset --premium`, which removes every event the e2e user hosts and makes that user premium. Its setup project `setup-chromium-events` runs after `chromium-my-plants`, resets the rate limit and logs in with its own state file: 1 of a fresh 5.                                                                          |

Adding login.spec.js or auth.spec.js to another project costs budget and will 429 the suite. Each
authenticated project (including `chromium-my-plants` and `chromium-events`) has its own setup project writing its own
`.auth/user-<browser>.json` — they must not share one, because the logout test
blacklists the refresh token backing whatever state it loaded.

Known blocker: a full unfiltered run is not green — Postgres connection
exhaustion under full parallelism (todo 331), unrelated to the above.

## Gotcha: debounce timers

Use `useRef` — not `useState` — for debounce/interval timer IDs. `useState` triggers a re-render on every update, causes the callback to be recreated, and leaks the timer on unmount:

```typescript
const timerRef = useRef<ReturnType<typeof setTimeout> | null>(null);

const handleInput = useCallback((e: React.ChangeEvent<HTMLInputElement>) => {
  if (timerRef.current) clearTimeout(timerRef.current);
  timerRef.current = setTimeout(() => {
    /* search */
  }, 500);
}, []); // stable — no dependencies

useEffect(
  () => () => {
    if (timerRef.current) clearTimeout(timerRef.current);
  },
  []
);
```
