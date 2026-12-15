import { test, expect } from '@playwright/test';
import {
  FORUM_CONTENT_LINK,
  SEEDED_TOPIC_SKIP,
  boardHasTopic,
  forumThreadLinkIn,
} from './config.js';

// Unauthenticated browse path only; reply/react/upload are covered by manual
// verification (see todo 094, Task 10).
//
// Prerequisite (local): a board WITH a topic. `seed_default_forum` makes only an
// empty board, so run `cd backend && python manage.py seed_demo_content` on a
// fresh DB, before `create_test_user` (its real-user guard refuses afterwards).
// Without a topic the test skips with that instruction instead of failing.

test('forum public golden path: browse → open category → open topic', async ({ page }) => {
  await page.goto('/forum');
  await expect(page.getByRole('heading', { level: 1 })).toBeVisible();

  // Open the first category, then the first thread. FORUM_CONTENT_LINK skips the
  // AppShell header's /forum/* chrome and the hero CTAs (docs/rules/testing.md).
  await page.locator(FORUM_CONTENT_LINK).first().click();
  await expect(page).toHaveURL(/\/forum\/\d+-/); // id-anchored category URL

  const boardPath = new URL(page.url()).pathname;
  test.skip(!(await boardHasTopic(page, boardPath)), SEEDED_TOPIC_SKIP);
  const firstThread = page.locator(forumThreadLinkIn(boardPath)).first();
  await firstThread.click();
  await expect(page).toHaveURL(/\/forum\/\d+-.+\/\d+-/); // id-anchored thread URL

  // Posts render.
  await expect(page.locator('article, [data-testid="post-card"]').first()).toBeVisible();
});
