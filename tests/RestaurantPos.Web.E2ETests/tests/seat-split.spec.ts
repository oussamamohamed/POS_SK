import { test, expect, type Page, type APIRequestContext } from '@playwright/test';
import { pairTill, managerToken, loginWithPin } from './helpers/pairing';

// Sièges : siège actif avant les produits, « Envoyer – N articles », « Payer – montant », paiement du siège 1, changement de siège d'une ligne enregistrée.

const euros = (text: string | null) => Number((text ?? '').replace(/[^\d.,-]/g, '').replace(',', '.'));

async function simpleProducts(request: APIRequestContext, auth: Record<string, string>) {
  const products = await (await request.get('/api/catalog/products', { headers: auth })).json();
  return products.filter((x: any) => (x.modifierGroups ?? []).length === 0 && x.price > 1 && x.isAvailable !== false && !x.taxRateTakeawayPercent);
}

async function openEmptyTable(page: Page, request: APIRequestContext) {
  await pairTill(page);
  const auth = { Authorization: `Bearer ${await managerToken(request)}` };
  const number = `S${Date.now().toString().slice(-7)}`;
  expect((await request.post('/api/tables', { headers: auth, data: { tableNumber: number, capacity: 4 } })).status()).toBe(201);
  await loginWithPin(page, '1234');
  const openTable = async () => {
    await page.click('#btnNavFloor');
    await page.click('[data-floor-mode="cards"]');
    await page.locator('.table-card').filter({ has: page.locator('.table-num', { hasText: new RegExp(`^${number}$`) }) }).click();
    await expect(page.locator('#activeTableBadge')).toHaveText(`Table ${number}`);
    await page.click('#btnNavPos');
  };
  await openTable();
  return { number, auth, openTable };
}

/** Ajoute un produit depuis la grille (il doit être sur la page affichée), par son nom exact. */
async function tapProduct(page: Page, name: string) {
  await page.locator('#productsGrid .product-card').filter({ has: page.locator('.product-name', { hasText: new RegExp(`^${name.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}$`) }) }).first().click();
}

test('siège actif, libellés et paiement du siège 1', async ({ page, request }) => {
  const { number, auth, openTable } = await openEmptyTable(page, request);
  const names = (await page.locator('#productsGrid .product-card:not(:has-text("Options")) .product-name').allTextContents()).map(n => n.trim());
  const catalog = await simpleProducts(request, auth);
  const [a, b, c] = [...new Set(names)].filter(n => catalog.some((p: any) => p.name === n)).slice(0, 3);
  expect(c).toBeTruthy();

  // Sans siège : ticket plat, « + Siège » disponible, envoi désactivé tant que rien n'est à envoyer.
  await expect(page.locator('.seat-header')).toHaveCount(0);
  await expect(page.locator('#btnSendKitchen')).toBeDisabled();
  await page.click('#btnAddSeat');
  await page.click('#btnAddSeat');
  await page.locator('.seat-header', { hasText: 'Siège 1' }).click();
  await expect(page.locator('.seat-header.active')).toHaveText('Siège 1');
  await tapProduct(page, a);
  await page.locator('.seat-header', { hasText: 'Siège 2' }).click();
  await tapProduct(page, b);
  await page.locator('.seat-header', { hasText: 'Partagé' }).click();
  await tapProduct(page, c);

  await expect(page.locator('#btnSendKitchen')).toContainText('Envoyer – 3 articles');
  await page.click('#btnSendKitchen');
  await expect(page.locator('#floorPlanView')).toHaveClass(/active/);

  // Le serveur a gardé les sièges ; le ticket rouvert est groupé par siège.
  const order = await (await request.get(`/api/tables/${number}/order`, { headers: auth })).json();
  const seatOf = (name: string) => order.lines.find((l: any) => l.productName === name).seatNumber;
  expect([seatOf(a), seatOf(b), seatOf(c)]).toEqual([1, 2, null]);
  const priceOf = (name: string) => Math.round(order.lines.find((l: any) => l.productName === name).totalPrice * 100);

  await openTable();
  await expect(page.locator('.seat-header', { hasText: 'Siège 1' })).toBeVisible();
  await expect(page.locator('#btnSendKitchen')).toBeDisabled();
  await expect(page.locator('#btnPayModal')).toContainText(`Payer – ${(order.totalTtcAmount as number).toFixed(2)} €`);

  await page.click('#btnPayByItem');
  await expect(page.locator('#itemPayModal.active')).toBeVisible();
  await page.locator('.btn-item-pay-seat', { hasText: 'Siège 1' }).click();
  const checked = page.locator('#itemPayList .item-pay-row:has(.item-pay-check:checked)');
  await expect(checked).toHaveCount(1);
  await expect(checked.locator('.item-pay-name')).toHaveText(a);
  await expect(page.locator('#itemPayTotal')).toHaveText((priceOf(a) / 100).toFixed(2));
  // Re-toucher décoche.
  await page.locator('.btn-item-pay-seat', { hasText: 'Siège 1' }).click();
  await expect(checked).toHaveCount(0);
  await page.locator('.btn-item-pay-seat', { hasText: 'Siège 1' }).click();
  await expect(page.locator('#btnItemPayCash')).toBeEnabled();
  await page.click('#btnItemPayCash');
  await expect(page.locator('.toast.success', { hasText: 'Paiement' }).last()).toBeVisible();

  const after = await (await request.get(`/api/tables/${number}/order`, { headers: auth })).json();
  expect(Math.round(after.amountDueTtc * 100)).toBe(priceOf(b) + priceOf(c));
  await expect(page.locator('#btnPayModal')).toContainText(`Payer – ${(after.amountDueTtc as number).toFixed(2)} €`);

  // Le siège 1 est soldé : son bouton disparaît, le siège 2 reste proposé.
  await page.click('#btnPayByItem');
  await expect(page.locator('.btn-item-pay-seat', { hasText: 'Siège 1' })).toHaveCount(0);
  await expect(page.locator('.btn-item-pay-seat', { hasText: 'Siège 2' })).toBeVisible();
  await page.click('#btnCloseItemPay');
  expect(euros(await page.locator('#summaryTtc').textContent())).toBeGreaterThan(0);
});

test('changer le siège d\'une ligne enregistrée non envoyée', async ({ page, request }) => {
  const { number, auth, openTable } = await openEmptyTable(page, request);
  const [p] = await simpleProducts(request, auth);
  const added = await request.post(`/api/tables/${number}/items`, {
    headers: auth,
    data: { items: [{ productId: p.id, productName: p.name, quantity: 1, unitPrice: p.price, taxRatePercent: p.taxRatePercent ?? 10, modifiers: [], modifiersPriceExtra: 0, course: 0, seatNumber: 1 }] },
  });
  expect(added.ok()).toBeTruthy();
  await page.click('#btnNavFloor');
  await openTable();

  const badge = page.locator('#cartItemsList .seat-badge').first();
  await expect(badge).toHaveText('S1');
  await page.click('#btnAddSeat');
  await page.locator('.seat-header', { hasText: 'Siège 2' }).click();
  await badge.click();
  await expect(page.locator('#cartItemsList .seat-badge').first()).toHaveText('S2');

  const order = await (await request.get(`/api/tables/${number}/order`, { headers: auth })).json();
  expect(order.lines[0].seatNumber).toBe(2);

  // Relue après un aller-retour sur le plan de salle.
  await openTable();
  await expect(page.locator('#cartItemsList .seat-badge').first()).toHaveText('S2');
});

test('suite active : les produits ajoutés prennent la suite choisie, retour à Direct sur un nouveau ticket', async ({ page, request }) => {
  const { number, auth } = await openEmptyTable(page, request);
  await expect(page.locator('#courseSelectorBar')).toBeVisible();
  await expect(page.locator('#courseSelectorBar [data-course="Direct"]')).toHaveAttribute('aria-pressed', 'true');
  await page.click('#courseSelectorBar [data-course="Dessert"]');
  await page.locator('#productsGrid .product-card:not(:has-text("Options"))').first().click();
  await expect(page.locator('#cartItemsList .course-badge').first()).toHaveText(/dessert/i);
  await page.click('#btnSendKitchen');
  await expect(page.locator('#floorPlanView')).toHaveClass(/active/);
  const order = await (await request.get(`/api/tables/${number}/order`, { headers: auth })).json();
  expect(order.lines[0].course).toBe(2);

  // Le comptoir n'a pas de sélecteur ; une autre table repart en Direct.
  const other = `S${(Date.now() + 1).toString().slice(-7)}`;
  expect((await request.post('/api/tables', { headers: auth, data: { tableNumber: other, capacity: 2 } })).status()).toBe(201);
  await page.click('#btnNavFloor');
  await page.click('[data-floor-mode="cards"]');
  await page.locator('.table-card').filter({ has: page.locator('.table-num', { hasText: new RegExp(`^${other}$`) }) }).click();
  await page.click('#btnNavPos');
  await expect(page.locator('#courseSelectorBar [data-course="Direct"]')).toHaveAttribute('aria-pressed', 'true');
});

test('table sans commande : les sièges ne reprennent pas les couverts de la table précédente', async ({ page, request }) => {
  const { number, auth, openTable } = await openEmptyTable(page, request);
  expect((await request.post(`/api/tables/${number}/open`, { headers: auth, data: { coversCount: 6 } })).ok()).toBeTruthy();
  await openTable();
  await expect(page.locator('#activeCoversBadge')).toContainText('6');

  const free = `${number}B`;
  expect((await request.post('/api/tables', { headers: auth, data: { tableNumber: free, capacity: 2 } })).status()).toBe(201);
  await page.click('#btnNavFloor');
  await page.click('[data-floor-mode="cards"]');
  await page.locator('.table-card').filter({ has: page.locator('.table-num', { hasText: new RegExp(`^${free}$`) }) }).click();
  await expect(page.locator('#activeTableBadge')).toHaveText(`Table ${free}`);
  await page.click('#btnNavPos');
  await page.click('#btnAddSeat');
  await expect(page.locator('.seat-header.active')).toHaveText('Siège 3');
});
