import { test, expect } from '@playwright/test';
import { pairTill, createPairingCode, managerToken, loginWithPin } from './helpers/pairing';

// Dès qu'un reçu existe sur la commande, le serveur refuse la remise : le web affiche son message et le total ne bouge pas.

test('remise après paiement partiel : message du serveur, total inchangé', async ({ page, request }) => {
  await page.addInitScript(() => localStorage.setItem('pos_lang', 'fr'));
  await pairTill(page);
  const auth = { Authorization: `Bearer ${await managerToken(request)}` };

  const number = `R${Date.now().toString().slice(-7)}`;
  expect((await request.post('/api/tables', { headers: auth, data: { tableNumber: number, capacity: 4 } })).status()).toBe(201);
  const products = await (await request.get('/api/catalog/products', { headers: auth })).json();
  const p = products.find((x: any) => (x.modifierGroups ?? []).length === 0 && x.price > 2);
  const added = await request.post(`/api/tables/${number}/items`, {
    headers: auth,
    data: { items: [{ productId: p.id, productName: p.name, quantity: 2, unitPrice: p.price, taxRatePercent: p.taxRatePercent ?? 10, preparationStationId: p.preparationStationId ?? null, modifiers: [], modifiersPriceExtra: 0, course: 0 }] },
  });
  expect(added.ok()).toBeTruthy();
  const order = await added.json();

  const paired = await (await request.post('/api/devices/pair', { data: { code: await createPairingCode(request, 'Caisse verrou') } })).json();
  const paid = await request.post('/api/checkout/pay', {
    headers: { ...auth, 'X-Device-Token': paired.token },
    data: { orderId: order.orderId, tableNumber: number, tenders: [{ method: 0, amount: 1, tendered: 1, changeGiven: 0 }] },
  });
  expect(paid.ok()).toBeTruthy();

  await loginWithPin(page, '1234');
  await page.click('#btnNavFloor');
  await page.click('[data-floor-mode="cards"]');
  await page.locator('.table-card').filter({ has: page.locator('.table-num', { hasText: new RegExp(`^${number}$`) }) }).click();
  await page.click('#btnNavPos');
  await expect(page.locator('#cartItemsList .cart-item-row')).toHaveCount(1);
  const total = await page.locator('#summaryTtc').textContent();

  await page.click('#btnDiscountModal');
  await page.click('.btn-cap-quick[data-disc-val="10"]');
  await page.click('#formApplyDiscount button[type="submit"]');

  await expect(page.locator('.toast.error')).toContainText('Un reçu existe déjà sur cette commande');
  await expect(page.locator('#summaryTtc')).toHaveText(total ?? '');
});
