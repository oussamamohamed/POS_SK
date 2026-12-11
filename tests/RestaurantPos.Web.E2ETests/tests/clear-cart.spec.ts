import { test, expect, type APIRequestContext, type Page } from '@playwright/test';
import { pairTill, managerToken } from './helpers/pairing';

// Corbeille : un ticket enregistré mais pas encore envoyé se vide (correction côté serveur, comme « − ») ;
// une ligne envoyée en cuisine reste (annulation avec motif).

async function tableWithSavedLines(request: APIRequestContext, dispatchFirst: boolean) {
  const auth = { Authorization: `Bearer ${await managerToken(request)}` };
  const number = `V${Date.now().toString().slice(-6)}${Math.floor(Math.random() * 90 + 10)}`;
  expect((await request.post('/api/tables', { headers: auth, data: { tableNumber: number, capacity: 4 } })).status()).toBe(201);
  const products = (await (await request.get('/api/catalog/products', { headers: auth })).json())
    .filter((x: any) => (x.modifierGroups ?? []).length === 0 && x.price > 0 && x.isAvailable !== false);
  const line = (p: any, quantity: number) => ({ productId: p.id, productName: p.name, quantity, unitPrice: p.price, taxRatePercent: p.taxRatePercent ?? 10,
    preparationStationId: p.preparationStationId ?? null, modifiers: [], modifiersPriceExtra: 0, course: 0 });
  expect((await request.post(`/api/tables/${number}/items`, { headers: auth, data: { items: [line(products[0], 2)] } })).ok()).toBeTruthy();
  if (dispatchFirst) expect((await request.post(`/api/tables/${number}/dispatch`, { headers: auth })).ok()).toBeTruthy();
  expect((await request.post(`/api/tables/${number}/items`, { headers: auth, data: { items: [line(products[1], 1), line(products[2], 3)] } })).ok()).toBeTruthy();
  return { number, auth };
}

async function openTable(page: Page, number: string, rows: number) {
  await pairTill(page);
  await page.goto('/?nocache=' + Date.now());
  const pinModal = page.locator('#pinLockModal');
  if (await pinModal.evaluate((el: HTMLElement) => el.classList.contains('active'))) {
    await page.click('#btnPinClear');
    for (const d of '1234') await page.click(`.pin-keypad button[data-val="${d}"]`);
  }
  await expect(pinModal).not.toHaveClass(/active/);
  await page.click('#btnNavFloor');
  await page.click('[data-floor-mode="cards"]');
  await page.locator('.table-card').filter({ has: page.locator('.table-num', { hasText: new RegExp(`^${number}$`) }) }).click();
  await page.click('#btnNavPos');
  await expect(page.locator('#cartItemsList .cart-item-row')).toHaveCount(rows);
}

test('un ticket enregistré non envoyé se vide entièrement', async ({ page, request }) => {
  const { number, auth } = await tableWithSavedLines(request, false);
  await openTable(page, number, 3);
  await page.click('#btnClearCart');
  await expect(page.locator('#cartItemsList .cart-item-row')).toHaveCount(0);
  const order = await (await request.get(`/api/tables/${number}/order`, { headers: auth })).json().catch(() => null);
  expect(order?.lines ?? []).toHaveLength(0);
});

test('les lignes envoyées en cuisine restent, les autres partent', async ({ page, request }) => {
  const { number, auth } = await tableWithSavedLines(request, true);
  await openTable(page, number, 3);
  await page.click('#btnClearCart');
  await expect(page.locator('#cartItemsList .cart-item-row')).toHaveCount(1);
  const order = await (await request.get(`/api/tables/${number}/order`, { headers: auth })).json();
  expect(order.lines).toHaveLength(1);
  expect(order.lines[0].quantity).toBe(2);
});
