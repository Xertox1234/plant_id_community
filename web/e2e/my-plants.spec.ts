import { execSync } from 'node:child_process';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { test, expect, type Page } from '@playwright/test';
import { E2E_TEST_USER } from './config.js';

/**
 * My Plants golden path (slice 4, Task 8), as the seeded e2e_test_user
 * (auth.setup.js → storageState; runs in the `chromium-my-plants` project only).
 *
 * The four plants come from `seed_my_plants_demo --reset` (DEBUG only), run
 * here the way auth.setup.js runs `reset_ratelimits`. `--reset` removes every
 * plant the user has, so this file runs in one browser project only and its
 * steps run in order in one test. canopy-areas-authenticated.spec.js adds a
 * plant to the same user; the assertions below name the seeded plants instead
 * of counting cards, so that spec's fixture never breaks this one. The reset
 * could remove that spec's fixture between its beforeAll and its check, so
 * `chromium-my-plants` runs only after both authenticated projects finish
 * (through its own setup project, `setup-chromium-my-plants`, which also gives
 * it its own login and state file; see playwright.config.ts).
 */

const BACKEND_DIR = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../../backend');
const SEEDED = ['Monstera', 'Peace lily', 'Epipremnum aureum ‘Marble Queen’', 'Snake plant'];
const UUID_PATH = /\/my-plants\/[0-9a-f-]{36}$/;

/** The 5 s Undo hold plus the request and the reload behind it. */
const CARE_LOG_SETTLE_MS = 12_000;

function plantCard(page: Page, name: string) {
  return page
    .getByRole('list', { name: 'Your plants' })
    .getByRole('link')
    .filter({ has: page.getByRole('heading', { name, exact: true }) });
}

test.describe('My Plants golden path', () => {
  // One worker, in order: under the config's fullyParallel each test would run
  // the `--reset` reseed in its own worker at once and the two seeds interleave
  // into duplicate plants. 'default' (not 'serial') still runs the re-scan test
  // when the golden path fails.
  test.describe.configure({ mode: 'default' });

  test.beforeAll(() => {
    execSync(
      `source venv/bin/activate && python manage.py seed_my_plants_demo --email ${E2E_TEST_USER.EMAIL} --reset`,
      { cwd: BACKEND_DIR, stdio: 'inherit', shell: '/bin/bash' }
    );
  });

  test('grid → panel → log, schedule, health → Care → direct load → remove', async ({ page }) => {
    test.setTimeout(120_000);
    const consoleErrors: string[] = [];
    page.on('console', (msg) => {
      if (msg.type() === 'error') consoleErrors.push(msg.text());
    });
    page.on('pageerror', (err) => consoleErrors.push(err.message));

    let monsteraPath = '';

    await test.step('the grid shows the four plants and "Needs care today"', async () => {
      await page.goto('/my-plants');
      for (const name of SEEDED) {
        await expect(plantCard(page, name)).toBeVisible();
      }
      await expect(page.getByRole('heading', { name: 'Needs care today' })).toBeVisible();
    });

    const dialog = page.getByRole('dialog', { name: 'Monstera' });

    await test.step('opening Monstera puts its uuid in the URL and its name in the dialog', async () => {
      await plantCard(page, 'Monstera').click();
      await expect(page).toHaveURL(UUID_PATH);
      monsteraPath = new URL(page.url()).pathname;
      await expect(dialog).toBeVisible();
      await expect(dialog.getByRole('heading', { name: 'Schedule' })).toBeVisible();
    });

    const nextCare = dialog.getByRole('region', { name: 'Next care' });

    await test.step('Log watering: after the hold the next care is no longer Today', async () => {
      await expect(nextCare).toContainText(/Water\s*· Today/);
      await dialog.getByRole('button', { name: 'Log watering' }).click();
      await expect(page.getByText('Watered Monstera')).toBeVisible();
      await expect(nextCare).not.toContainText('Today', { timeout: CARE_LOG_SETTLE_MS });
    });

    await test.step('stepping watering to 8 survives a reload', async () => {
      const stepper = dialog.getByRole('group', { name: 'Water every' });
      const before = Number((await stepper.textContent())?.match(/\d+/)?.[0]);
      const plus = stepper.getByRole('button', { name: 'More days' });
      const minus = stepper.getByRole('button', { name: 'Fewer days' });
      // The stepper sends one PATCH 600 ms after the last step.
      const saved = page.waitForResponse(
        (r) => r.request().method() === 'PATCH' && r.url().includes('/my-plants/') && r.ok()
      );
      for (let n = before; n < 8; n += 1) await plus.click();
      for (let n = before; n > 8; n -= 1) await minus.click();
      await saved;
      await page.reload();
      await expect(page.getByRole('dialog', { name: 'Monstera' })).toBeVisible();
      await expect(nextCare).toContainText('every 8 days');
    });

    // The seeded Monstera already reads Needs attention (its kept scan found
    // leaf yellowing), so the hand-set change is to Struggling.
    await test.step('a hand-set health shows on the grid card after closing', async () => {
      await expect(plantCard(page, 'Monstera')).toContainText('Needs attention');
      await dialog.getByRole('button', { name: /^Health: / }).click();
      await dialog.getByRole('button', { name: 'Struggling', exact: true }).click();
      await expect(dialog.getByRole('button', { name: /^Health: Struggling/ })).toBeVisible();

      // Escape returns to the grid.
      await page.keyboard.press('Escape');
      await expect(page).toHaveURL(/\/my-plants$/);
      await expect(dialog).toBeHidden();
      await expect(plantCard(page, 'Monstera')).toContainText('Struggling');
    });

    // A real browser runs a microtask checkpoint between keydown listeners,
    // which jsdom does not (final review I2): only here can Escape in the
    // editor be seen to leave the panel open.
    await test.step('Escape in the Notes editor cancels it; a second Escape closes the panel', async () => {
      await plantCard(page, 'Monstera').click();
      await expect(page).toHaveURL(UUID_PATH);
      await dialog.getByRole('button', { name: 'Edit notes' }).click();
      const notes = dialog.getByRole('textbox', { name: 'Notes' });
      await notes.fill('by the east window');

      await page.keyboard.press('Escape');
      await expect(notes).toBeHidden();
      await expect(dialog).toBeVisible();
      await expect(page).toHaveURL(UUID_PATH);
      await expect(dialog.getByRole('button', { name: 'Edit notes' })).toBeFocused();

      await page.keyboard.press('Escape');
      await expect(page).toHaveURL(/\/my-plants$/);
      await expect(dialog).toBeHidden();
    });

    await test.step('Care → Done lists the watering', async () => {
      await page.goto('/my-plants/care');
      await page.getByRole('tab', { name: 'Done' }).click();
      const done = page.getByRole('tabpanel', { name: 'Done' });
      await expect(done.getByRole('listitem').filter({ hasText: 'Monstera' })).toContainText(
        'Watered'
      );
    });

    await test.step('a direct load of the panel shows it with no console error', async () => {
      consoleErrors.length = 0;
      await page.goto(monsteraPath);
      await expect(page.getByRole('dialog', { name: 'Monstera' })).toBeVisible();
      await expect(
        page.getByRole('dialog', { name: 'Monstera' }).getByRole('heading', { name: 'Schedule' })
      ).toBeVisible();
      expect(consoleErrors).toEqual([]);
    });

    await test.step('Remove takes the plant off the grid', async () => {
      const panel = page.getByRole('dialog', { name: 'Monstera' });
      await panel.getByRole('button', { name: 'Remove plant' }).click();
      await page
        .getByRole('dialog', { name: 'Remove Monstera?' })
        .getByRole('button', { name: 'Remove' })
        .click();
      await expect(page).toHaveURL(/\/my-plants$/);
      await expect(plantCard(page, 'Monstera')).toHaveCount(0);
      await expect(plantCard(page, 'Peace lily')).toBeVisible();
    });
  });

  // Slice 4b: every scan endpoint the sheet calls is stubbed, so no Plant.id
  // quota is spent. The page's own `GET scans/?decision=undecided` still goes
  // to the seeded server. Peace lily, because the golden path removes Monstera.
  test('re-scan from the panel: check, verdict, keep', async ({ page }) => {
    test.setTimeout(60_000);
    const SCAN_ID = 'e2e-scan';
    let plantUuid = '';
    const job = (status: string) => ({
      id: SCAN_ID,
      mode: 'diagnose',
      status,
      charged_as: 'diagnose',
      result:
        status === 'done'
          ? {
              plant_name: 'Peace lily',
              scientific_name: 'Spathiphyllum wallisii',
              diagnosis: {
                state: 'found',
                name: 'Leaf spot',
                probability: 0.82,
                description: null,
              },
            }
          : null,
      cover_photo: null,
      created_at: new Date().toISOString(),
      decision: 'undecided',
      plant: { uuid: plantUuid, is_active: true },
    });

    await page.route('**/scans/allowance/**', (route) =>
      route.fulfill({
        json: {
          is_premium: false,
          diagnose: { remaining: 1, limit: 1 },
          resets_at: new Date(Date.now() + 86_400_000).toISOString(),
          plant_id_available: true,
          slow_after_seconds: 45,
          premium_diagnose_limit: 3,
        },
      })
    );
    let createBody: Buffer | null = null;
    let createType = '';
    await page.route(/\/scans\/(\?.*)?$/, (route) => {
      const request = route.request();
      if (request.method() !== 'POST') return route.fallback();
      createBody = request.postDataBuffer();
      createType = request.headers()['content-type'] ?? '';
      return route.fulfill({ status: 201, json: { ...job('pending'), id: SCAN_ID } });
    });
    let polls = 0;
    await page.route(`**/scans/${SCAN_ID}/`, (route) => {
      polls += 1;
      return route.fulfill({ json: job(polls === 1 ? 'processing' : 'done') });
    });
    let kept = false;
    await page.route(`**/scans/${SCAN_ID}/keep/`, (route) => {
      kept = true;
      return route.fulfill({ json: { ...job('done'), decision: 'kept' } });
    });

    await page.goto('/my-plants');
    await plantCard(page, 'Peace lily').click();
    await expect(page).toHaveURL(UUID_PATH);
    plantUuid = new URL(page.url()).pathname.split('/').pop() ?? '';
    const panel = page.getByRole('dialog', { name: 'Peace lily' });
    await panel.getByRole('button', { name: 'Re-scan' }).click();

    const sheet = page.getByRole('dialog', { name: 'Re-scanning Peace lily' });
    await expect(sheet).toBeVisible();
    await expect(sheet).toContainText('1 check left today');

    await sheet.getByLabel('Add Problem photo').setInputFiles({
      name: 'problem.png',
      mimeType: 'image/png',
      buffer: Buffer.from(PROBLEM_PNG_BASE64, 'base64'),
    });
    await expect(sheet.getByLabel('Replace Problem photo')).toBeAttached();
    await sheet.getByRole('button', { name: 'Check' }).click();

    await expect(sheet.getByText('Checking your plant…')).toBeVisible();
    await expect(sheet.getByText('Leaf spot')).toBeVisible({ timeout: 15_000 });

    expect(createType).toMatch(/^multipart\/form-data; boundary=/);
    const body = (createBody as Buffer | null)?.toString('latin1') ?? '';
    expect(body).toContain('name="plant"');
    expect(body).toContain('name="problem"; filename="problem.jpg"');

    await sheet.getByRole('button', { name: 'Keep' }).click();
    await expect(sheet).toBeHidden();
    expect(kept).toBe(true);
    await expect(panel).toBeVisible();
  });
});

/** A generated 64×64 solid-green PNG: no real plant photo in a public repo. */
const PROBLEM_PNG_BASE64 =
  'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAIAAAAlC+aJAAAAT0lEQVR42u3PQQkAAAgEsAvm23SGNoJvYbACS02/FgEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQGBywJsPeDxetAtYgAAAABJRU5ErkJggg==';
