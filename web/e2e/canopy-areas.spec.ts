import { test, expect } from '@playwright/test';

/**
 * Public Canopy PR 4 smoke coverage — Home and Identify, both unauthenticated
 * routes (App.tsx route audit, spec §1). Identify's network calls are mocked;
 * no live Plant.id/PlantNet spend (spec §6.2).
 */

test.describe('Home', () => {
  test('renders the hero and its two calls to action', async ({ page }) => {
    await page.goto('/');

    await expect(
      page.getByRole('heading', { level: 1, name: /bring your plant to the clinic/i })
    ).toBeVisible();

    const hero = page.locator('.home-hero');
    await expect(hero.getByRole('link', { name: /identify a plant/i })).toHaveAttribute(
      'href',
      '/identify'
    );
    await expect(hero.getByRole('link', { name: /ask the forum/i })).toHaveAttribute(
      'href',
      '/forum'
    );
  });
});

test.describe('Identify', () => {
  test('upload → mocked result → confidence pill renders', async ({ page }) => {
    await page.route('**/api/v1/plant-identification/identify/', async (route) => {
      await route.fulfill({
        status: 200,
        contentType: 'application/json',
        body: JSON.stringify({
          plant_name: 'Swiss cheese plant',
          confidence: 0.82,
          source: 'plant_id',
          // No `confidence` key on the suggestion item — the real API only
          // ever sends `probability` here (todo 313: a suggestion fixture
          // carrying both masked the getPlantKey() crash from every test).
          suggestions: [
            {
              plant_name: 'Swiss cheese plant',
              scientific_name: 'Monstera deliciosa',
              probability: 0.82,
              source: 'plant_id',
            },
          ],
        }),
      });
    });

    await page.goto('/identify');

    await page.setInputFiles('input[type="file"]', {
      name: 'plant.jpg',
      mimeType: 'image/jpeg',
      buffer: Buffer.from('fake-image-bytes'),
    });
    await page.getByRole('button', { name: /identify plant/i }).click();

    await expect(page.getByText('Swiss cheese plant')).toBeVisible();
    await expect(page.getByText('82%')).toBeVisible();
  });
});
