import { test, expect } from '@playwright/test';
import {
  FORUM_CONTENT_LINK,
  SEEDED_TOPIC_SKIP,
  boardHasTopic,
  forumThreadLinkIn,
} from './config.js';

// Checks that the forum pages have no horizontal overflow at key breakpoints.
// Requires a running backend with at least one forum category seeded. The
// thread-detail tests also need a topic, which `seed_default_forum` never
// creates: run `cd backend && python manage.py seed_demo_content` on a fresh
// DB, before `create_test_user`. Without a topic those tests skip with that
// instruction instead of failing.

const VIEWPORTS = [
  { name: 'mobile', width: 375, height: 812 },
  { name: 'tablet', width: 768, height: 1024 },
  { name: 'desktop', width: 1280, height: 800 },
];

function noHorizontalOverflow(page: import('@playwright/test').Page) {
  return page.evaluate(
    () => document.documentElement.scrollWidth <= document.documentElement.clientWidth
  );
}

for (const vp of VIEWPORTS) {
  test(`forum index — no horizontal overflow at ${vp.name} (${vp.width}px)`, async ({ page }) => {
    await page.setViewportSize({ width: vp.width, height: vp.height });
    await page.goto('/forum');
    await expect(page.getByRole('heading', { level: 1 })).toBeVisible();
    expect(await noHorizontalOverflow(page)).toBe(true);
  });

  test(`forum category list — no horizontal overflow at ${vp.name} (${vp.width}px)`, async ({
    page,
  }) => {
    await page.setViewportSize({ width: vp.width, height: vp.height });
    await page.goto('/forum');

    const categoryLink = page.locator(FORUM_CONTENT_LINK).first();
    await categoryLink.click();
    await expect(page).toHaveURL(/\/forum\/\d+-/);
    expect(await noHorizontalOverflow(page)).toBe(true);
  });

  test(`thread detail — no horizontal overflow at ${vp.name} (${vp.width}px)`, async ({ page }) => {
    await page.setViewportSize({ width: vp.width, height: vp.height });
    await page.goto('/forum');

    await page.locator(FORUM_CONTENT_LINK).first().click();
    await expect(page).toHaveURL(/\/forum\/\d+-/);

    const boardPath = new URL(page.url()).pathname;
    test.skip(!(await boardHasTopic(page, boardPath)), SEEDED_TOPIC_SKIP);
    const threadLink = page.locator(forumThreadLinkIn(boardPath)).first();
    await threadLink.click();
    await expect(page).toHaveURL(/\/forum\/\d+-.+\/\d+-/);
    expect(await noHorizontalOverflow(page)).toBe(true);
  });
}

test('forum index — sort chips meet 44px tap target on mobile', async ({ page }) => {
  await page.setViewportSize({ width: 375, height: 812 });
  await page.goto('/forum');

  // Navigate into a category to see the sort chips (Canopy replaced the old
  // <select> with chip buttons). FORUM_CONTENT_LINK skips the header chrome and
  // the hero's two CTAs (docs/rules/testing.md).
  await page.locator(FORUM_CONTENT_LINK).first().click();
  await expect(page).toHaveURL(/\/forum\/\d+-/);

  const chip = page.locator('#main-content').getByRole('button', { name: 'Newest' });
  const box = await chip.boundingBox();
  expect(box).not.toBeNull();
  expect(box!.height).toBeGreaterThanOrEqual(44);
});
