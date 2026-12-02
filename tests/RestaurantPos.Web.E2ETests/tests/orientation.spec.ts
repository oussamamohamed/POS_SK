import { test, expect, type Locator, type Page } from '@playwright/test';
import { loginWithPin, pairTill } from './helpers/pairing';

/** La disposition de la caisse suit l'orientation de l'écran. */
const PORTRAIT: [number, number][] = [[744, 1133], [820, 1180], [834, 1194], [1032, 1376]];
const LANDSCAPE: [number, number][] = [[1080, 810], [1194, 834]];

async function open(page: Page, w: number, h: number, pin = '1234') {
  await page.setViewportSize({ width: w, height: h });
  await pairTill(page);
  await loginWithPin(page, pin);
}

async function expectInViewport(page: Page, locator: Locator) {
  await expect(locator).toBeVisible();
  const box = (await locator.boundingBox())!;
  const view = page.viewportSize()!;
  expect(box.x).toBeGreaterThanOrEqual(-1);
  expect(box.y).toBeGreaterThanOrEqual(-1);
  expect(box.x + box.width).toBeLessThanOrEqual(view.width + 1);
  expect(box.y + box.height).toBeLessThanOrEqual(view.height + 1);
}

for (const [w, h] of LANDSCAPE) test(`paysage ${w}x${h} : disposition large`, async ({ page }) => {
  await open(page, w, h);
  await expect(page.locator('.app-shell')).toHaveCSS('flex-direction', 'row-reverse');
  await expectInViewport(page, page.locator('#btnPayModal'));
});

for (const [w, h] of PORTRAIT) test(`portrait ${w}x${h} : barre en haut, 3 colonnes`, async ({ page }) => {
  await open(page, w, h);
  await expect(page.locator('.app-shell')).toHaveCSS('flex-direction', 'column');
  const cols = await page.locator('#productsGrid').evaluate(e => getComputedStyle(e).gridTemplateColumns.split(' ').length);
  expect(cols).toBe(3);
  expect((await page.locator('.pos-catalog-panel').boundingBox())!.width).toBeGreaterThan(w - 2);
});

test('catégories enchaînées : aucun produit en double', async ({ page }) => {
  await open(page, 834, 1194);
  await page.locator('#productsGrid .product-card').first().waitFor();
  // Deux familles puis « Tout », dans la même tâche. Les onglets sont recréés à chaque clic : on les relit.
  await page.evaluate(() => {
    for (const i of [1, 2, 0]) document.querySelectorAll<HTMLElement>('#categoryTabsBar .btn-cat-tab:not(.catalog-tool)')[i].click();
  });
  await page.waitForTimeout(1000);
  const names = await page.locator('#productsGrid .product-name').allTextContents();
  expect(names.length).toBeGreaterThan(0);
  expect(new Set(names).size).toBe(names.length);
});
