/**
 * E2E Test Configuration
 *
 * Centralized configuration for E2E tests including timeouts,
 * URLs, and test credentials.
 *
 * This file follows the "Constants (No magic numbers)" pattern
 * from CLAUDE.md to ensure maintainability.
 */
import { execSync } from 'node:child_process';
import path from 'node:path';
import process from 'node:process';
import { fileURLToPath } from 'node:url';

/**
 * Timeout values for various E2E operations (in milliseconds)
 */
export const E2E_TIMEOUTS = {
  // Page loading
  PAGE_LOAD: 30000, // 30s for initial page load with networkidle
  ROUTE_CHANGE: 10000, // 10s for client-side routing navigation

  // Element visibility
  ELEMENT_VISIBLE: 5000, // 5s for element to become visible
  ELEMENT_QUICK_CHECK: 2000, // 2s for quick visibility checks
  ELEMENT_IMMEDIATE: 3000, // 3s for elements that should appear quickly

  // API operations
  API_RESPONSE: 2000, // 2s for API data to load and update UI
  POST_CREATION: 3000, // 3s for forum post creation + DB write

  // UI animations
  MENU_ANIMATION: 500, // 500ms for dropdown menu animations
  TRANSITION: 300, // 300ms for standard CSS transitions

  // Element interactions
  SELECTOR_WAIT: 10000, // 10s for waitForSelector (matches Playwright default)

  // Whole-test budgets
  SETUP_TEST: 60000, // 60s for auth.setup.js: reset_ratelimits (todo 312) + login,
  // on top of the default 30s config timeout it already runs close to
};

/** The port that a variable names, or the usual one. */
function port(name, usual) {
  const value = process.env[name] || String(usual);
  if (!/^\d+$/.test(value) || Number(value) < 1 || Number(value) > 65535) {
    throw new Error(`${name} must be a whole number from 1 to 65535, not "${value}"`);
  }
  return Number(value);
}

/** One word to the shell, whatever is in it. */
const quoted = (text) => `'${text.replaceAll("'", "'\\''")}'`;

/**
 * The ports of the two servers. Set E2E_WEB_PORT and E2E_API_PORT to run beside
 * servers that already use the usual ones, against another database. This is for
 * the events project: other specs may still use 8000 and 5174. Then also
 * set, in the same shell: DATABASE_URL and REDIS_URL, which the seeds use too,
 * and a DJANGO_SETTINGS_MODULE whose CORS and CSRF lists have the web origin
 * (the development ones list 5174 only). E2E_VENV is the backend's virtualenv,
 * for a git worktree, which has none of its own.
 */
export const E2E_PORTS = {
  WEB: port('E2E_WEB_PORT', 5174),
  API: port('E2E_API_PORT', 8000),
};
const ACTIVATE = `source ${quoted(`${process.env.E2E_VENV || 'venv'}/bin/activate`)}`;

/** The shell command for `python manage.py <command>`, to be run in backend/. */
export const manageCommand = (command) => `${ACTIVATE} && python manage.py ${command}`;

/** Runs a management command against the database the servers use. */
export function manage(command) {
  execSync(manageCommand(command), {
    cwd: path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../../backend'),
    stdio: 'inherit',
    shell: '/bin/bash',
  });
}

/**
 * URLs for testing
 */
const BACKEND = `http://localhost:${E2E_PORTS.API}`;
export const E2E_URLS = {
  FRONTEND: `http://localhost:${E2E_PORTS.WEB}`,
  BACKEND,
  CSRF_ENDPOINT: `${BACKEND}/api/v1/auth/csrf/`,
};

/**
 * Test user credentials
 *
 * NOTE: These credentials match the test user created by:
 * python manage.py create_test_user
 */
export const E2E_TEST_USER = {
  EMAIL: 'e2e@test.com',
  PASSWORD: 'E2ETestPassword123456',
  USERNAME: 'e2e_test_user',
  FIRST_NAME: 'E2E',
  LAST_NAME: 'Test User',
};

/**
 * Selector for a real forum board/thread link on the current page.
 *
 * The AppShell header carries `/forum/search` and `/forum/new-thread` on EVERY
 * page, and the forum hero repeats both inside `#main-content` ahead of the board
 * list — so a bare `a[href^="/forum/"]` + `.first()` grabs chrome, not content,
 * and the click lands on the wrong URL. `docs/rules/testing.md` records this
 * biting three specs across PR #536/#537; it is defined once here so the next
 * spec cannot re-derive it wrongly.
 *
 * The exclusions are PREFIX matches, not exact ones: a board page's CTA carries a
 * query string (`/forum/new-thread?category=54-general-discussion`), which an
 * `[href="/forum/new-thread"]` exact match does NOT exclude — so `.first()` on a
 * board page lands on "New Thread" instead of the first thread.
 */
export const FORUM_CONTENT_LINK =
  '#main-content a[href^="/forum/"]:not([href^="/forum/new-thread"]):not([href^="/forum/search"])';

/**
 * Selector for a thread link *within* the board currently open.
 *
 * Needed for the second hop of browse → board → thread. `toHaveURL` resolves the
 * moment the SPA updates the URL, which is before the board's own markup replaces
 * the index's, so a generic forum-link locator can still match a stale board card
 * and click straight back to the board you are already on. Anchoring to the live
 * board path makes that structurally impossible: only a thread under this board
 * matches, and the board's "New Thread" CTA
 * (`/forum/new-thread?category=<slug>`) does not.
 *
 * @param {string} boardPath e.g. `/forum/54-general-discussion`
 */
export function forumThreadLinkIn(boardPath) {
  return `#main-content a[href^="${boardPath}/"]`;
}

/**
 * Skip message for a browse spec that opens a topic on a forum with none.
 *
 * `seed_default_forum` creates a board but no topic, so on a fresh local DB the
 * only topics are whatever an authenticated spec happened to post first — run
 * order, not setup (audit F52). `seed_demo_content` is the seed that creates
 * topics. Its real-user guard refuses once any non-demo account exists, and
 * `e2e_test_user` counts as one, so it has to run BEFORE `create_test_user`.
 */
export const SEEDED_TOPIC_SKIP =
  'no forum topic on the first board: on a fresh local DB run ' +
  '`cd backend && python manage.py seed_demo_content` before `create_test_user`';

/**
 * Whether the board open at `boardPath` lists at least one topic.
 *
 * Waits for the board to settle into either a topic link or its empty state
 * ("No threads found."), so a slow load is not mistaken for an empty board.
 */
export async function boardHasTopic(page, boardPath) {
  const thread = page.locator(forumThreadLinkIn(boardPath)).first();
  const empty = page.locator('#main-content').getByText('No threads found.');
  await thread.or(empty).waitFor({ timeout: E2E_TIMEOUTS.ROUTE_CHANGE });
  return thread.isVisible();
}

/**
 * Auth state directory
 */
export const E2E_AUTH_DIR = '.auth';

/**
 * Auth state file path for a given setup project.
 *
 * Each authenticated project gets its OWN state file, written by its own setup
 * project, so the two never share a refresh token (todo 329): auth.spec.js's
 * "can logout successfully" blacklists the token backing whatever state it loaded
 * (backend/apps/users/views.py), which under one shared `.auth/user.json` would
 * invalidate the other project's session mid-run.
 *
 * setup-chromium -> .auth/user-chromium.json
 * setup-firefox  -> .auth/user-firefox.json
 *
 * This is the single source for those paths: auth.setup.js writes through it, and
 * playwright.config.ts derives each authenticated project's `storageState` from it
 * using the same project-name constant it passes to `dependencies`. Nothing
 * hardcodes a path, so a setup project rename cannot leave a project reading a file
 * no one writes.
 */
export function authFileFor(setupProjectName) {
  const browser = setupProjectName.replace(/^setup-/, '');
  if (!browser || browser === setupProjectName) {
    throw new Error(
      `authFileFor() expects a "setup-<browser>" project name, got "${setupProjectName}". ` +
        'Rename the setup project or update playwright.config.ts.'
    );
  }
  return `${E2E_AUTH_DIR}/user-${browser}.json`;
}
