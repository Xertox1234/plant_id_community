import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { test, expect, type Page } from '@playwright/test';
import { E2E_TEST_USER, manage } from './config.js';

/**
 * Events: a member finds one and replies, and a host publishes, changes, cancels
 * and restores one. Signed in as e2e_test_user (auth.setup.js → storageState), in
 * the `chromium-events` project only.
 *
 * The events come from `seed_events_demo --reset --premium` (DEBUG only), which
 * removes every event the user hosts and makes the user premium, as publishing
 * needs. Other members' events may be on the list as well, so it is narrowed to
 * the user's own first. Dates are worked out as the test runs.
 */

const PHOTO = path.resolve(
  path.dirname(fileURLToPath(import.meta.url)),
  '../../backend/apps/blog/seed_assets/cover-jungle.webp'
);
const MARKET = 'Riverside Farmers Market';
const SALE = 'Holiday sale: 30% off all houseplants';
const TITLE = 'Seedling swap table';

/** A day so many days from today, as a date input takes it. */
function dayAhead(days: number): string {
  const day = new Date();
  day.setUTCDate(day.getUTCDate() + days);
  return day.toISOString().slice(0, 10);
}

function watchErrors(page: Page): string[] {
  const errors: string[] = [];
  page.on('console', (msg) => {
    if (msg.type() === 'error') errors.push(msg.text());
  });
  page.on('pageerror', (err) => errors.push(err.message));
  return errors;
}

/** The cards of the dates of an event that are on. */
function cards(page: Page, title: string) {
  return page
    .getByRole('main')
    .getByRole('link')
    .filter({ has: page.getByRole('heading', { name: title, exact: true }) })
    .filter({ hasText: /\d+ attending/ });
}

const button = (page: Page, name: string) => page.getByRole('button', { name, exact: true });
/** Confirms in the dialog whose title starts so, and waits until it has closed. */
async function confirm(page: Page, title: RegExp, name: string) {
  const dialog = page.getByRole('dialog', { name: title });
  await dialog.getByRole('button', { name, exact: true }).click();
  await expect(dialog).toBeHidden();
}
async function choose(page: Page, title: string, option: RegExp) {
  const dialog = page.getByRole('dialog', { name: title });
  // The radio itself is hidden; its card is what one clicks.
  await dialog.locator('label').filter({ hasText: option }).click();
  await expect(dialog.getByRole('radio', { name: option })).toBeChecked();
  await dialog.getByRole('button', { name: 'Continue' }).click();
}

test.describe('Events', () => {
  // In order: the seed must not run in two workers at once.
  test.describe.configure({ mode: 'default' });

  test.beforeAll(() => {
    manage(`seed_events_demo --email ${E2E_TEST_USER.EMAIL} --reset --premium`);
  });

  test('find one and reply, then host one from publishing to putting it back on', async ({
    page,
  }) => {
    test.setTimeout(120_000);
    const errors = watchErrors(page);
    const main = page.getByRole('main');

    await test.step('the list narrows to a category', async () => {
      await page.goto('/events');
      await button(page, 'Hosting').click();
      await expect(page).toHaveURL(/mine=hosting/);
      await expect(cards(page, SALE)).toHaveCount(1);
      await expect(cards(page, MARKET).first()).toBeVisible();
      await button(page, 'Farmers market').click();
      await expect(page).toHaveURL(/category=farmers-market/);
      await expect(cards(page, SALE)).toHaveCount(0);
      await expect(cards(page, MARKET).first()).toBeVisible();
    });

    await test.step('an event opens beside the list, and a reply shows on both', async () => {
      const card = cards(page, MARKET).first();
      await expect(card).toContainText('0 attending');
      await card.click();
      const panel = page.getByRole('dialog', { name: MARKET });
      await panel.getByRole('button', { name: 'Attending', exact: true }).click();
      await expect(panel.getByText('You’re attending')).toBeVisible();
      await expect(panel.getByRole('button', { name: '1 attending', exact: true })).toBeVisible();
      await panel.getByRole('button', { name: 'Close', exact: true }).click();
      await expect(panel).toBeHidden();
      await expect(page).toHaveURL(/\/events\?.*category=farmers-market/);
      await expect(card).toBeFocused();
      await expect(card).toContainText('1 attending');
      // Kept by the server, not only shown.
      await page.reload();
      await expect(card).toContainText('1 attending');
    });

    await test.step('a weekly event is published with a photo', async () => {
      await main.getByRole('link', { name: 'Create event' }).click();
      await page.getByLabel('Name', { exact: true }).fill(TITLE);
      await button(page, 'Farmers market').click();
      await page.getByRole('switch', { name: 'Repeats' }).click();
      await page.getByLabel('First date').fill(dayAhead(14));
      await page.getByLabel('Start time').fill('10:00');
      await page.getByLabel('End time').fill('12:00');
      await page.getByLabel('Time zone').selectOption('America/Edmonton');
      await page.getByLabel('Last date').fill(dayAhead(36));
      await page.getByLabel('Venue').fill('Community hall');
      await page.getByLabel('Street address').fill('1 Example Street');
      await page.getByLabel('City', { exact: true }).fill('Calgary');
      await page.getByLabel('Country').selectOption('CA');
      await page.getByLabel('Province or state').selectOption('AB');
      await page.getByLabel('Description').fill('Bring a seedling, take a seedling.');
      await page.getByTestId('event-photo-input').setInputFiles(PHOTO);
      await button(page, 'Publish event').click();

      await expect(page).toHaveURL(/\/events\/seedling-swap-table/);
      await expect(page.getByRole('heading', { name: TITLE, level: 1 })).toBeVisible();
      await expect(main.getByText('Your event is live.', { exact: true })).toBeVisible();
      // The cover is decorative, so it has no name. One that fails to load is a tile.
      const cover = main.locator('img.aspect-video');
      await expect(cover).toBeVisible();
      await expect
        .poll(() => cover.evaluate((img) => (img as HTMLImageElement).naturalWidth))
        .toBeGreaterThan(0);
      await expect(main.getByText('10:00 AM to 12:00 PM').first()).toBeVisible();
      // Four dates: the first is shown, the others are listed.
      await expect(page.locator('[id^="other-date-"]')).toHaveCount(3);
    });

    const others = page.locator('[id^="other-date-"]');
    const noteOfTheDay = 'Side door today';

    await test.step('one date gets its own time and note', async () => {
      await others.first().click();
      await button(page, 'Edit').click();
      await choose(page, 'What do you want to change?', /^Only /);
      const dialog = page.getByRole('dialog', { name: /^Edit / });
      await dialog.getByLabel('Starts').fill('11:00');
      await dialog.getByLabel('Note for this date').fill(noteOfTheDay);
      await dialog.getByRole('button', { name: 'Save' }).click();
      await expect(main.getByText(/^Your changes to .+ are saved\.$/)).toBeVisible();
      await expect(main.getByText('11:00 AM to 12:00 PM')).toHaveCount(1);
      await expect(main.getByText(noteOfTheDay)).toBeVisible();
    });

    await test.step('that date is cancelled, and the others stay on', async () => {
      await button(page, 'Cancel event').click();
      await choose(page, 'What do you want to cancel?', /^Only /);
      await confirm(page, /^Cancel /, 'Cancel date');
      await expect(main.getByText('This date is cancelled')).toBeVisible();
      await expect(others.filter({ hasText: 'Cancelled' })).toHaveCount(0);
      await expect(button(page, 'Attending')).toHaveCount(0);
    });

    await test.step('and put back on as it was', async () => {
      // From its row under another date, with the host's bar out of sight above.
      await others.last().click();
      await page.getByRole('button', { name: /^Put it back on ?: / }).click();
      await confirm(page, /^Put .+ back on\?$/, 'Put it back on');
      const news = main.getByText(/ is back on\.$/);
      await expect(news).toBeVisible();
      await expect(news).toBeInViewport();
      // The bar comes into view, whole and clear of the page's header.
      const header = await page.getByRole('banner').boundingBox();
      const top = async () =>
        (await main.getByText('You’re hosting this event').boundingBox())?.y ?? 0;
      await expect.poll(top).toBeGreaterThan(header.y + header.height);
      await others.filter({ hasText: '11:00 AM' }).click();
      await expect(button(page, 'Attending')).toBeVisible();
      await expect(main.getByText('11:00 AM to 12:00 PM')).toHaveCount(1);
      await expect(main.getByText(noteOfTheDay)).toBeVisible();
    });

    await test.step('the whole event is cancelled', async () => {
      await button(page, 'Cancel event').click();
      await choose(page, 'What do you want to cancel?', /^The whole event/);
      await confirm(page, /^Cancel /, 'Cancel event');
      await expect(main.getByText('This event is cancelled')).toBeVisible();
      await expect(others.filter({ hasText: 'Cancelled' })).toHaveCount(3);
    });

    const why = 'Called off: the hall has no heating.';
    await test.step('its description can still say why', async () => {
      await button(page, 'Edit').click();
      await choose(page, 'What do you want to change?', /^The whole event/);
      await expect(page).toHaveURL(/\/edit/);
      await page.getByLabel('Description').fill(why);
      await button(page, 'Save changes').click();
      await expect(main.getByText('Your changes are saved.')).toBeVisible();
      await expect(main.getByText(why)).toBeVisible();
      await expect(main.getByText('This event is cancelled')).toBeVisible();
    });

    await test.step('and the event put back on, with all of its dates', async () => {
      await button(page, 'Put it back on').click();
      await confirm(page, /^Put .+ back on\?$/, 'Put it back on');
      await expect(main.getByText(`${TITLE} is back on.`)).toBeVisible();
      await page.reload();
      await expect(main.getByText(why)).toBeVisible();
      await expect(button(page, 'Attending')).toBeVisible();
      await expect(others).toHaveCount(3);
      await expect(others.filter({ hasText: 'Cancelled' })).toHaveCount(0);
    });

    expect(errors).toEqual([]);
  });

  test.describe('on a phone', () => {
    test.use({ viewport: { width: 375, height: 812 } });

    test('an event opens as a page, takes a reply, and Back returns to its card', async ({
      page,
    }) => {
      const errors = watchErrors(page);
      await page.goto('/events?mine=hosting');
      const card = cards(page, MARKET).nth(1);
      await expect(card).toContainText('0 attending');
      await card.click();
      await expect(page.getByRole('heading', { name: MARKET, level: 1 })).toBeVisible();
      await expect(page.getByRole('dialog')).toHaveCount(0);
      await button(page, 'Attending').click();
      await expect(page.getByText('You’re attending')).toBeVisible();
      await expect(button(page, '1 attending')).toBeVisible();

      await page.goBack();
      await expect(page).toHaveURL(/\/events\?mine=hosting$/);
      await expect(card).toBeFocused();
      await expect(card).toBeInViewport();
      await expect(card).toContainText('1 attending');
      expect(errors).toEqual([]);
    });
  });
});
