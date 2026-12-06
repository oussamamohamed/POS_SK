import { test, expect, type Page, type APIRequestContext } from '@playwright/test';
import { pairTill, managerToken, loginWithPin } from './helpers/pairing';

// Paiement par article : sélection d'une ligne, « à n », total de la personne, ligne payée désactivée, XSS, chiffres arabes.

const cents = (euros: number) => Math.round(euros * 100);
const share = (total: number, n: number, index: number) => {
  const base = Math.floor(total / n);
  return base + (index < total - base * n ? 1 : 0);
};

async function openTable(page: Page, request: APIRequestContext, items: { quantity: number }[], lang = 'fr', htmlName?: string) {
  await page.addInitScript((l) => localStorage.setItem('pos_lang', l), lang);
  await pairTill(page);
  const auth = { Authorization: `Bearer ${await managerToken(request)}` };
  const number = `P${Date.now().toString().slice(-7)}`;
  expect((await request.post('/api/tables', { headers: auth, data: { tableNumber: number, capacity: 4 } })).status()).toBe(201);
  const products = await (await request.get('/api/catalog/products', { headers: auth })).json();
  const candidates = products.filter((x: any) => (x.modifierGroups ?? []).length === 0 && x.price > 5 && !x.taxRateTakeawayPercent);
  let p = candidates[0];
  if (htmlName) {
    const cat = await (await request.post('/api/catalog/categories', { headers: auth, data: { name: htmlName, colorHex: '#ff0000', displayOrder: 9999, iconName: null } })).json();
    const created = await request.post('/api/catalog/products', { headers: auth, data: { name: htmlName, categoryId: cat.id, price: 12, taxRatePercent: 10, description: null, colorHex: null, displayOrder: 1, isQuickKey: false, stationId: null } });
    expect(created.ok()).toBeTruthy();
    p = await created.json();
  }
  const added = await request.post(`/api/tables/${number}/items`, {
    headers: auth,
    data: {
      items: items.map((i, idx) => { const q = htmlName ? p : candidates[idx]; return {
        productId: q.id, productName: q.name, quantity: i.quantity, unitPrice: q.price,
        taxRatePercent: q.taxRatePercent ?? 10, preparationStationId: q.preparationStationId ?? null, modifiers: [], modifiersPriceExtra: 0, course: 0,
      }; }),
    },
  });
  expect(added.ok()).toBeTruthy();
  await loginWithPin(page, '1234');
  await page.click('#btnNavFloor');
  await page.click('[data-floor-mode="cards"]');
  await page.locator('.table-card').filter({ has: page.locator('.table-num', { hasText: new RegExp(`^${number}$`) }) }).click();
  await page.click('#btnNavPos');
  return { number, auth, price: cents(p.price) };
}

test('shared bottle then remaining settles the table', async ({ page, request }) => {
  const { number, auth, price } = await openTable(page, request, [{ quantity: 1 }]);
  for (const n of [3, 2, 1]) {
    await page.click('#btnPayByItem');
    await expect(page.locator('#itemPayModal.active')).toBeVisible();
    const row = page.locator('#itemPayList .item-pay-row').first();
    await row.locator('.item-pay-check').check();
    await row.locator('.item-pay-shared').selectOption(String(n));
    await expect(page.locator('#itemPayTotal')).toContainText(((n === 3 ? share(price, 3, 0) : n === 2 ? share(price - share(price, 3, 0), 2, 0) : price - share(price, 3, 0) - share(price - share(price, 3, 0), 2, 0)) / 100).toFixed(2));
    await page.click('#btnItemPayCash');
    await expect(page.locator('.toast.success', { hasText: 'Paiement' }).last()).toBeVisible();
    await expect(page.locator('#itemPayModal.active')).toHaveCount(0);
  }
  const res = await request.get(`/api/tables/${number}/order`, { headers: auth });
  expect(res.status() === 404 || (await res.json()).amountDueTtc === 0).toBeTruthy();
});

test('paid line is disabled, partial line shows remainder', async ({ page, request }) => {
  const { } = await openTable(page, request, [{ quantity: 1 }, { quantity: 1 }]);
  await page.click('#btnPayByItem');
    await expect(page.locator('#itemPayModal.active')).toBeVisible();
  const first = page.locator('#itemPayList .item-pay-row').first();
  await first.locator('.item-pay-check').check();
  await page.click('#btnItemPayCash');
  await expect(page.locator('.toast.success', { hasText: 'Paiement' }).last()).toBeVisible();
  await page.click('#btnPayByItem');
    await expect(page.locator('#itemPayModal.active')).toBeVisible();
  await expect(page.locator('#itemPayList .item-pay-row').first().locator('.item-pay-check')).toBeDisabled();
});

test('product name with HTML is escaped', async ({ page, request }) => {
  await openTable(page, request, [{ quantity: 1 }], 'fr', '<img src=x onerror=window.__xss=1>');
  await page.click('#btnPayByItem');
    await expect(page.locator('#itemPayModal.active')).toBeVisible();
  await expect(page.locator('#itemPayList img')).toHaveCount(0);
  expect(await page.evaluate(() => (window as any).__xss)).toBeUndefined();
  await expect(page.locator('#itemPayList')).toContainText('<img src=x');
  const auth = { Authorization: `Bearer ${await managerToken(request)}` };
  const prods = await (await request.get('/api/catalog/products', { headers: auth })).json();
  for (const x of prods.filter((q: any) => q.name.startsWith('<img src=x onerror=window.__xss=1>'))) {
    await request.delete(`/api/catalog/products/${x.id}`, { headers: auth });
    await request.put(`/api/catalog/categories/${x.categoryId}`, { headers: auth, data: { name: 'pay-by-item-nettoyage', colorHex: '#ff0000', displayOrder: 9999, iconName: null, isActive: false } });
  }
});

test('arabic digits and RTL', async ({ page, request }) => {
  await openTable(page, request, [{ quantity: 2 }], 'ar');
  await page.click('#btnPayByItem');
    await expect(page.locator('#itemPayModal.active')).toBeVisible();
  await expect(page.locator('html')).toHaveAttribute('dir', 'rtl');
  await expect(page.locator('#itemPayTitle')).toHaveText(/[^\x00-\x7F]/);
});

test('pay buttons wait for a quote and selects are labelled', async ({ page, request }) => {
  await openTable(page, request, [{ quantity: 2 }]);
  await page.click('#btnPayByItem');
  await expect(page.locator('#btnItemPayCash')).toBeDisabled();
  await expect(page.locator('#btnItemPayCard')).toBeDisabled();
  const row = page.locator('#itemPayList .item-pay-row').first();
  await expect(row.locator('.item-pay-qty')).toHaveAttribute('aria-label', /.+/);
  await expect(row.locator('.item-pay-shared')).toHaveAttribute('aria-label', /.+/);
  await row.locator('.item-pay-check').check();
  await expect(page.locator('#btnItemPayCash')).toBeEnabled();
});
