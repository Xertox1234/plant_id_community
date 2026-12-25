import { defineConfig, devices } from '@playwright/test';
import { authFileFor, E2E_PORTS, E2E_URLS, manageCommand } from './e2e/config.js';

/**
 * Setup project names. The authenticated projects derive both their
 * `dependencies` entry and their `storageState` path from these, so a rename
 * moves all three together — the state file an authenticated project loads is
 * by construction the one its own setup project writes (todo 329).
 */
const SETUP_CHROMIUM = 'setup-chromium';
const SETUP_FIREFOX = 'setup-firefox';
const SETUP_MY_PLANTS = 'setup-chromium-my-plants';
const SETUP_EVENTS = 'setup-chromium-events';

/**
 * Playwright E2E Testing Configuration
 *
 * This config manages both frontend (Vite) and backend (Django) servers,
 * ensuring they're ready before tests run.
 *
 * Key features:
 * - Auto-starts and waits for both servers
 * - Prevents terminal crashes with proper reporter config
 * - Reuses existing servers in development
 * - Optimized for CI/CD environments
 */
export default defineConfig({
  // Test directory
  testDir: './e2e',

  // Timeout for each test
  timeout: 30000,

  // Expect timeout for assertions
  expect: {
    timeout: 5000,
  },

  // Run tests in files in parallel
  fullyParallel: true,

  // Fail the build on CI if you accidentally left test.only in the source code
  forbidOnly: !!process.env.CI,

  // Retry on CI only
  retries: process.env.CI ? 2 : 0,

  // Limit workers on CI to prevent memory issues
  workers: process.env.CI ? 1 : undefined,

  // Reporter configuration - CRITICAL to prevent terminal crashes
  reporter: [
    ['html', { open: 'never' }], // Never auto-open browser (prevents hangs)
    ['list'], // Console output
    process.env.CI ? ['github'] : ['list'], // GitHub Actions integration
  ],

  // Shared settings for all projects
  use: {
    // Base URL for your frontend
    baseURL: E2E_URLS.FRONTEND,

    // Collect trace on first retry of a failed test
    trace: 'on-first-retry',

    // Screenshot on failure
    screenshot: 'only-on-failure',

    // Video on failure
    video: 'retain-on-failure',

    // Headless by default, can override with --headed flag
    headless: true,
  },

  // Web servers configuration - STARTS BOTH FRONTEND AND BACKEND
  webServer: [
    // Frontend - Vite dev server
    {
      command: `npm run dev -- --port ${E2E_PORTS.WEB}`,
      url: E2E_URLS.FRONTEND,
      // Otherwise web/.env says which API the app talks to.
      env: process.env.E2E_API_PORT ? { VITE_API_URL: E2E_URLS.BACKEND } : {},
      reuseExistingServer: !process.env.CI,
      timeout: 120 * 1000, // 2 minutes
      stdout: 'pipe', // Show server logs
      stderr: 'pipe',
    },

    // Backend - Django server
    {
      command: `cd ../backend && ${manageCommand(`runserver ${E2E_PORTS.API}`)}`,
      url: E2E_URLS.CSRF_ENDPOINT, // Health check endpoint
      reuseExistingServer: !process.env.CI,
      timeout: 120 * 1000, // 2 minutes
      stdout: 'pipe',
      stderr: 'pipe',
    },
  ],

  /**
   * Project layout — two constraints drive it (todo 329):
   *
   * 1. LOGIN RATE-LIMIT BUDGET. `POST /api/v1/auth/login/` is IP-rate-limited to
   *    5/15m (backend/apps/plant_identification/constants.py); the 6th request in
   *    the window 429s, and every POST counts, not just failed ones. login.spec.js
   *    costs 2 per project that runs it and each setup project costs 1, so a full
   *    `npm run test:e2e` currently spends 2 + 1 + 1 = 4 of 5. Adding login.spec.js
   *    to a second project costs 2 more and breaks the budget. Before todo 329
   *    those tests lived in auth.spec.js, which every one of the 7 non-setup
   *    projects matched: 15 POSTs against a budget of 5. The setups that come
   *    later (my-plants, events) reset the limit first, so they spend 1 of a
   *    fresh 5 each.
   *
   * 2. NO SHARED AUTH STATE. auth.spec.js's "can logout successfully" blacklists
   *    the refresh token backing the storageState it loaded. One setup project per
   *    authenticated browser, each writing its own file, keeps one project's logout
   *    from invalidating the other's session mid-run (`fullyParallel: true` means
   *    they overlap, and `mode: 'serial'` only orders tests *within* a project).
   */
  projects: [
    // Setup projects - one per authenticated browser, each logging in separately
    // so no two authenticated projects share a refresh token.
    {
      name: SETUP_CHROMIUM,
      use: { ...devices['Desktop Chrome'] },
      testMatch: /auth\.setup\.js/,
    },
    {
      name: SETUP_FIREFOX,
      use: { ...devices['Desktop Firefox'] },
      testMatch: /auth\.setup\.js/,
    },

    // Unauthenticated tests (e.g., health checks, login page).
    // `chromium` is the ONLY project that runs login.spec.js - see constraint 1.
    {
      name: 'chromium',
      use: { ...devices['Desktop Chrome'] },
      testIgnore: [
        /(my-plants|events)\.spec\.ts/,
        /(auth\.setup|auth\.spec|forum-authenticated\.spec|canopy-areas-authenticated\.spec|forum-mention\.spec|forum-image-upload\.spec|blog-comments\.spec)\.js/,
      ],
    },

    {
      name: 'firefox',
      use: { ...devices['Desktop Firefox'] },
      testIgnore: [
        /(my-plants|events)\.spec\.ts/,
        /(auth\.setup|auth\.spec|login\.spec|forum-authenticated\.spec|canopy-areas-authenticated\.spec|forum-mention\.spec|forum-image-upload\.spec|blog-comments\.spec)\.js/,
      ],
    },

    {
      name: 'webkit',
      use: { ...devices['Desktop Safari'] },
      testIgnore: [
        /(my-plants|events)\.spec\.ts/,
        /(auth\.setup|auth\.spec|login\.spec|forum-authenticated\.spec|canopy-areas-authenticated\.spec|forum-mention\.spec|forum-image-upload\.spec|blog-comments\.spec)\.js/,
      ],
    },

    // Mobile viewports (unauthenticated)
    {
      name: 'Mobile Chrome',
      use: { ...devices['Pixel 5'] },
      testIgnore: [
        /(my-plants|events)\.spec\.ts/,
        /(auth\.setup|auth\.spec|login\.spec|forum-authenticated\.spec|canopy-areas-authenticated\.spec|forum-mention\.spec|forum-image-upload\.spec|blog-comments\.spec)\.js/,
      ],
    },
    {
      name: 'Mobile Safari',
      use: { ...devices['iPhone 12'] },
      testIgnore: [
        /(my-plants|events)\.spec\.ts/,
        /(auth\.setup|auth\.spec|login\.spec|forum-authenticated\.spec|canopy-areas-authenticated\.spec|forum-mention\.spec|forum-image-upload\.spec|blog-comments\.spec)\.js/,
      ],
    },

    // Authenticated tests (forum, protected routes). Each loads the state file
    // written by its own setup project - see constraint 2. Both the dependency and
    // the path derive from the same constant, and auth.setup.js writes via the same
    // authFileFor(), so the two cannot drift apart.
    {
      name: 'chromium-authenticated',
      use: {
        ...devices['Desktop Chrome'],
        storageState: authFileFor(SETUP_CHROMIUM),
      },
      dependencies: [SETUP_CHROMIUM],
      testMatch:
        /(forum-authenticated|canopy-areas-authenticated|forum-mention|forum-image-upload|blog-comments|auth)\.spec\.js/,
    },

    {
      name: 'firefox-authenticated',
      use: {
        ...devices['Desktop Firefox'],
        storageState: authFileFor(SETUP_FIREFOX),
      },
      dependencies: [SETUP_FIREFOX],
      testMatch:
        /(forum-authenticated|canopy-areas-authenticated|forum-mention|forum-image-upload|blog-comments|auth)\.spec\.js/,
    },

    // my-plants.spec.ts reseeds with `--reset`, which removes every plant of the
    // e2e user, and both authenticated projects above create plants for that same
    // user (canopy-areas-authenticated.spec.js). So it runs last, as a chain: its
    // setup project depends on both authenticated projects (a project starts only
    // after its dependencies finish), and it depends on that setup. The setup logs
    // in again and writes its own state file (constraint 2): auth.spec.js's logout
    // in chromium-authenticated has blacklisted the refresh token behind
    // user-chromium.json by then. The setup resets the rate limit first, so its
    // login costs 1 of a fresh 5 (constraint 1).
    {
      name: SETUP_MY_PLANTS,
      use: { ...devices['Desktop Chrome'] },
      testMatch: /auth\.setup\.js/,
      dependencies: ['chromium-authenticated', 'firefox-authenticated'],
    },
    {
      name: 'chromium-my-plants',
      use: {
        ...devices['Desktop Chrome'],
        storageState: authFileFor(SETUP_MY_PLANTS),
      },
      dependencies: [SETUP_MY_PLANTS],
      testMatch: /my-plants\.spec\.ts/,
    },

    // events.spec.ts makes the same e2e user premium (publishing needs it). The
    // user stays so until `create_test_user` makes it anew. It has a login of its own again, for constraints 1
    // and 2: its setup resets the rate limits first.
    // The zone is that of the seeded events: what a page says of a time depends on it.
    {
      name: SETUP_EVENTS,
      use: { ...devices['Desktop Chrome'] },
      testMatch: /auth\.setup\.js/,
      dependencies: ['chromium-my-plants'],
    },
    {
      name: 'chromium-events',
      use: {
        ...devices['Desktop Chrome'],
        timezoneId: 'America/Edmonton',
        storageState: authFileFor(SETUP_EVENTS),
      },
      dependencies: [SETUP_EVENTS],
      testMatch: /events\.spec\.ts/,
    },
  ],
});
