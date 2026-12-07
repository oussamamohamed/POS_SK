import { test, expect, type Page } from '@playwright/test';
import { loginWithPin, managerToken, pairTill } from './helpers/pairing';

const cents = async (page: Page, id: string) => Math.round(parseFloat((await page.locator(id).innerText()).replace('−', '-').replace(/[^\d.,-]/g, '').replace(',', '.')) * 100);

/** Règle le brouillon du Comptoir enregistré pour ne laisser aucune commande ouverte. */
async function settleCounter(page: Page) {
  const device = await page.evaluate(() => JSON.parse(localStorage.getItem('pos_device')!));
  const headers = { Authorization: `Bearer ${await managerToken(page.request)}`, 'X-Device-Token': device.token };
  const res = await page.request.get('/api/tables/Comptoir/order', { headers });
  const order = res.ok() ? await res.json() : null;
  if (!order?.lines?.length) return;
  const due = order.amountDueTtc;
  const paid = await page.request.post('/api/checkout/pay', { headers, data: { orderId: order.orderId, tableNumber: 'Comptoir', tenders: [{ method: 0, amount: due, tendered: due, changeGiven: 0 }] } });
  expect(paid.ok()).toBeTruthy();
}

test('une remise de commande apparaît dans le ticket et HT + TVA = TTC', async ({ page }) => {
  await pairTill(page);
  await loginWithPin(page);
  await settleCounter(page);
  await page.reload();
  await loginWithPin(page);
  const cards = page.locator('#productsGrid .product-card:not(:has-text("Options"))');
  await cards.nth(0).click();
  await cards.nth(1).click(); // deux produits, souvent de taux de TVA différents

  await expect(page.locator('#summaryDiscountRow')).toBeHidden();
  const ttcBefore = await cents(page, '#summaryTtc');
  const htBefore = await cents(page, '#summaryHt');
  const vatBefore = await cents(page, '#summaryVat');
  expect(htBefore + vatBefore).toBe(ttcBefore);

  await page.click('#btnDiscountModal');
  await page.locator('#inputDiscountVal').fill('10');
  await page.locator('#formApplyDiscount button[type="submit"]').click();

  await expect(page.locator('#summaryDiscountRow')).toBeVisible();
  await expect(page.locator('#summaryDiscountLabel')).toContainText('10');
  const subtotal = await cents(page, '#summarySubtotal');
  const discount = await cents(page, '#summaryDiscount'); // négatif : « −X,XX € »
  const ttc = await cents(page, '#summaryTtc');
  const ht = await cents(page, '#summaryHt');
  const vat = await cents(page, '#summaryVat');
  expect(subtotal).toBe(ttcBefore);
  expect(subtotal + discount).toBe(ttc);
  expect(Math.abs(discount)).toBe(Math.round(subtotal * 0.1));
  expect(ht + vat).toBe(ttc);
  expect(ht).toBeLessThan(htBefore); // HT et TVA tiennent compte de la remise

  await page.reload();
  await loginWithPin(page);
  await settleCounter(page);
});

test('une remise en % sur un seul article baisse ce seul article et se retire', async ({ page }) => {
  await pairTill(page);
  await loginWithPin(page);
  await settleCounter(page);
  await page.reload();
  await loginWithPin(page);
  const cards = page.locator('#productsGrid .product-card:not(:has-text("Options"))');
  await cards.nth(0).click();
  await cards.nth(1).click();
  const ttcBefore = await cents(page, '#summaryTtc');

  await page.click('#btnDiscountModal'); // enregistre le brouillon : les lignes ont un identifiant
  const target = page.locator('#selectDiscountTarget');
  await target.selectOption({ index: 1 }); // « Remise % » de la première ligne
  await page.locator('#inputDiscountVal').fill('50');
  await page.locator('#formApplyDiscount button[type="submit"]').click();

  const row = page.locator('.cart-item-row').first();
  await expect(row.locator('.line-discount-badge')).toHaveText('-50%');
  await expect(page.locator('#summaryDiscountRow')).toBeHidden(); // pas de remise de commande
  const unit = Math.round(parseFloat((await row.locator('.cart-item-meta').innerText()).split('€')[0].replace(',', '.')) * 100);
  const ttc = await cents(page, '#summaryTtc');
  expect(ttc).toBe(ttcBefore - (unit - Math.round(unit * 0.5)));
  expect((await cents(page, '#summaryHt')) + (await cents(page, '#summaryVat'))).toBe(ttc);

  await page.click('#btnDiscountModal');
  await target.selectOption({ index: 1 });
  await page.click('#btnResetDiscount');
  await expect(row.locator('.line-discount-badge')).toHaveCount(0);
  expect(await cents(page, '#summaryTtc')).toBe(ttcBefore);

  await page.reload();
  await loginWithPin(page);
  await settleCounter(page);
});

test('une remise en € sur un seul article baisse ce seul article et se retire', async ({ page }) => {
  await pairTill(page);
  await loginWithPin(page);
  await settleCounter(page);
  await page.reload();
  await loginWithPin(page);
  const cards = page.locator('#productsGrid .product-card:not(:has-text("Options"))');
  await cards.nth(0).click();
  await cards.nth(1).click();
  const ttcBefore = await cents(page, '#summaryTtc');

  await page.click('#btnDiscountModal');
  const target = page.locator('#selectDiscountTarget');
  await target.selectOption({ index: 1 });
  await expect(page.locator('#groupDiscountType [data-disc-type="Fixed"]').first()).toBeVisible();
  await page.locator('#inputDiscountVal').fill('1');
  await page.locator('#selectDiscountUnit').selectOption('FixedAmount');
  await page.locator('#formApplyDiscount button[type="submit"]').click();

  const row = page.locator('.cart-item-row').first();
  await expect(row.locator('.line-discount-badge')).toHaveText('-1.00 €');
  await expect(page.locator('#summaryDiscountRow')).toBeHidden();
  const ttc = await cents(page, '#summaryTtc');
  expect(ttc).toBe(ttcBefore - 100);
  expect((await cents(page, '#summaryHt')) + (await cents(page, '#summaryVat'))).toBe(ttc);

  await page.click('#btnDiscountModal');
  await target.selectOption({ index: 1 });
  await page.click('#btnResetDiscount');
  await expect(row.locator('.line-discount-badge')).toHaveCount(0);
  expect(await cents(page, '#summaryTtc')).toBe(ttcBefore);

  await page.reload();
  await loginWithPin(page);
  await settleCounter(page);
});
