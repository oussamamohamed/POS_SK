import { test, expect, type Locator, type Page } from '@playwright/test';
import { loginWithPin, managerToken, pairTill } from './helpers/pairing';

/** La disposition de la caisse suit l'orientation de l'écran. */
const PORTRAIT: [number, number][] = [[744, 1133], [820, 1180], [834, 1194], [1032, 1376]];
const LANDSCAPE: [number, number][] = [[1080, 810], [1194, 834]];

async function open(page: Page, w: number, h: number, pin = '1234') {
  await page.setViewportSize({ width: w, height: h });
  await pairTill(page);
  await loginWithPin(page, pin);
}

/** Le brouillon du comptoir est enregistré à la fermeture de la page : on encaisse le reste pour partir d'un ticket vide. */
async function openEmptyCounter(page: Page, w: number, h: number) {
  await open(page, w, h);
  const device = await page.evaluate(() => JSON.parse(localStorage.getItem('pos_device')!));
  const headers = { Authorization: `Bearer ${await managerToken(page.request)}`, 'X-Device-Token': device.token };
  const res = await page.request.get('/api/tables/Comptoir/order', { headers });
  const order = res.ok() ? await res.json() : null;
  if (!order?.lines?.length) return;
  const due = order.amountDueTtc;
  const paid = await page.request.post('/api/checkout/pay', {
    headers,
    data: { orderId: order.orderId, tableNumber: 'Comptoir', tenders: [{ method: 0, amount: due, tendered: due, changeGiven: 0 }] },
  });
  expect(paid.ok()).toBeTruthy();
  await loginWithPin(page);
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

for (const [w, h] of PORTRAIT) test(`portrait ${w}x${h} : barre puis tiroir`, async ({ page }) => {
  await openEmptyCounter(page, w, h);
  await expectInViewport(page, page.locator('#btnCartBarPay'));
  await expect(page.locator('#cartPanel')).toBeHidden();
  await page.locator('#productsGrid .product-card:not(:has-text("Options"))').first().click();
  await expect(page.locator('#cartBarCount')).toHaveText('Articles : 1');
  await expect(page.locator('#cartBarTotal')).toHaveText((await page.locator('#summaryTtc').textContent())!);
  await page.click('#btnCartToggle');
  for (const id of ['btnSendKitchen', 'btnHoldCart', 'btnDiscountModal', 'btnTransferModal', 'btnSplitBill', 'btnPayModal'])
    await expectInViewport(page, page.locator('#' + id));
  await expect(page.locator('#btnCartToggle')).toHaveAttribute('aria-expanded', 'true');
  await expect(page.locator('#cartPanel')).toHaveAttribute('role', 'dialog');
  await expect(page.locator('#cartPanel')).toHaveAttribute('aria-modal', 'true');
  await expect(page.locator('#btnCartClose')).toBeFocused();
});
test('panier vide : la barre refuse le paiement', async ({ page }) => {
  await openEmptyCounter(page, 834, 1194);
  await page.click('#btnCartBarPay');
  await expect(page.locator('#toastContainer')).not.toBeEmpty();
  await expect(page.locator('#paymentModal')).not.toHaveClass(/active/);
});
test('paysage : pas de barre', async ({ page }) => {
  await open(page, 1194, 834);
  await expect(page.locator('#cartBar')).toBeHidden();
  await expect(page.locator('#cartScrim')).toBeHidden();
  await expect(page.locator('#cartPanel')).toBeVisible();
});
test('portrait gaucher : la main dominante est sans effet', async ({ page }) => {
  await page.addInitScript(() => localStorage.setItem('pos_hand', 'left'));
  await open(page, 834, 1194);
  await expect(page.locator('html')).toHaveAttribute('data-hand', 'left');
  await expect(page.locator('.pos-layout')).toHaveCSS('flex-direction', 'row');
  await expectInViewport(page, page.locator('#cartBar'));
  await page.click('#btnCartToggle');
  await expectInViewport(page, page.locator('#cartPanel'));
  await expect(page.locator('#cartPanel')).toHaveCSS('border-left-width', '0px');
  const box = (await page.locator('#cartPanel').boundingBox())!;
  expect(box.width).toBeGreaterThan(834 - 2);
  expect(box.y + box.height).toBeGreaterThan(1194 - 2);
  expect(Math.abs(box.height - 1194 * 0.68)).toBeLessThan(2);
});

for (const [w, h] of PORTRAIT) test(`portrait ${w}x${h} : un toast ne gêne pas l'encaissement`, async ({ page }) => {
  await open(page, w, h);
  await page.locator('#productsGrid .product-card:not(:has-text("Options"))').first().click();
  const toast = page.locator('.toast').last();
  await expect(toast).toBeVisible();
  await toast.evaluate(e => Promise.all(e.getAnimations().map(a => a.finished)));

  async function expectClear(id: string) {
    const button = page.locator(id);
    await button.evaluate(e => Promise.all(e.getAnimations().map(a => a.finished))); // fondu d'ouverture du tiroir
    expect.soft(await button.evaluate(e => {
      const r = e.getBoundingClientRect();
      return e.contains(document.elementFromPoint(r.x + r.width / 2, r.y + r.height / 2));
    }), `${id} touchable`).toBe(true);
    const t = (await toast.boundingBox())!, b = (await button.boundingBox())!;
    expect.soft(t.y + t.height <= b.y || b.y + b.height <= t.y, `${id} non recouvert`).toBe(true);
  }
  await expectClear('#btnCartBarPay');
  await page.click('#btnCartToggle');
  await expect(toast).toBeVisible();
  await expectClear('#btnPayModal');
  // Le toast laisse passer le toucher : il ne bloque pas non plus la navigation du haut.
  expect.soft(await toast.evaluate(e => {
    const r = e.getBoundingClientRect();
    return e.contains(document.elementFromPoint(r.x + r.width / 2, r.y + r.height / 2));
  }), 'toast traversable').toBe(false);
});

async function closed(page: Page) {
  await expect(page.locator('#cartPanel')).toBeHidden();
  await expect(page.locator('#btnCartToggle')).toHaveAttribute('aria-expanded', 'false');
}
const openDrawer = async (page: Page) => {
  await page.click('#btnCartToggle');
  await expect(page.locator('#cartPanel')).toBeVisible();
  await page.locator('#cartPanel').evaluate(e => Promise.all(e.getAnimations().map(a => a.finished)));
};
const addProduct = (page: Page) => page.locator('#productsGrid .product-card:not(:has-text("Options"))').first().click();

test('fermeture : bouton, voile, Échap, glissement vers le bas', async ({ page }) => {
  await open(page, 834, 1194);
  await openDrawer(page);
  await page.click('#btnCartClose');
  await closed(page);
  await openDrawer(page);
  await page.mouse.click(400, 100);
  await closed(page);
  await openDrawer(page);
  await page.keyboard.press('Escape');
  await closed(page);
  await openDrawer(page);
  await expect(page.locator('#btnCartClose')).toHaveCSS('touch-action', 'none');
  await dragHandle(page, 0, 150);
  await closed(page);
  await openDrawer(page);
  await page.locator('#btnCartClose').press('Enter');
  await closed(page);
});

async function dragHandle(page: Page, dx: number, dy: number) {
  const box = (await page.locator('#btnCartClose').boundingBox())!;
  const x = box.x + box.width / 2, y = box.y + box.height / 2;
  await page.mouse.move(x, y);
  await page.mouse.down();
  await page.mouse.move(x + dx, y + dy, { steps: 5 });
  await page.mouse.up();
}

for (const [name, dx, dy] of [['bas trop court', 0, 40], ['vers le haut', 0, -150], ['de côté', -150, 0]] as const)
  test(`glissement ${name} : le tiroir reste, un appui ferme encore`, async ({ page }) => {
    await open(page, 834, 1194);
    await openDrawer(page);
    await dragHandle(page, dx, dy);
    await expect(page.locator('#btnCartToggle')).toHaveAttribute('aria-expanded', 'true');
    await expect(page.locator('#cartPanel')).toBeVisible();
    await page.click('#btnCartClose');
    await closed(page);
  });

test('Échap avec une fenêtre par-dessus : le tiroir reste', async ({ page }) => {
  await open(page, 834, 1194);
  await addProduct(page);
  await openDrawer(page);
  await page.click('#btnDiscountModal');
  await expect(page.locator('#discountModal')).toHaveClass(/active/);
  await page.keyboard.press('Escape');
  await expect(page.locator('#cartPanel')).toBeVisible();
  await expect(page.locator('#btnCartToggle')).toHaveAttribute('aria-expanded', 'true');
});

test('rotation tiroir ouvert', async ({ page }) => {
  await open(page, 834, 1194);
  await openDrawer(page);
  await page.setViewportSize({ width: 1194, height: 834 });
  await expect(page.locator('#cartScrim')).toBeHidden();
  await expect(page.locator('#cartPanel')).toBeVisible();
  await expect(page.locator('#cartPanel')).not.toHaveAttribute('role');
  await page.setViewportSize({ width: 834, height: 1194 });
  await closed(page);
});

test('changement de vue', async ({ page }) => {
  await open(page, 834, 1194);
  await openDrawer(page);
  await page.locator('#btnNavFloor').dispatchEvent('click');
  await page.locator('#btnNavPos').dispatchEvent('click');
  await closed(page);
});

test('ticket de 20 lignes', async ({ page }) => {
  await openEmptyCounter(page, 744, 1133);
  const cards = page.locator('#productsGrid .product-card:not(:has-text("Options"))');
  await cards.first().waitFor();
  const distinct = Math.min(await cards.count(), 20);
  for (let i = 0; i < distinct; i++) await cards.nth(i).click();
  await openDrawer(page);
  for (let i = distinct; i < 20; i++) await page.locator('#cartPanel .btn-qty[data-action="plus"]').first().click();
  await expect(page.locator('#cartBarCount')).toHaveText('Articles : 20');
  await expect(page.locator('#cartItemsList .cart-item-row')).toHaveCount(distinct);
  expect(await page.locator('.cart-items-list').evaluate(e => e.scrollHeight > e.clientHeight), 'les lignes défilent').toBe(true);
  await expectInViewport(page, page.locator('#btnPayModal'));
});

/** Portrait, comptoir vide, un produit, tiroir ouvert. */
async function openDrawerWithOneProduct(page: Page) {
  await openEmptyCounter(page, 834, 1194);
  await addProduct(page);
  await openDrawer(page);
}

test('encaissement comptoir depuis le tiroir : il se ferme', async ({ page }) => {
  await openDrawerWithOneProduct(page);
  await page.click('#btnPayModal');
  await page.click('.tender-types-grid button[data-tender="Card"]');
  await page.click('#btnChangeDone');
  await expect(page.locator('#changeOverlayModal')).toBeHidden();
  await closed(page);
});

test('mise en attente depuis le tiroir : il se ferme', async ({ page }) => {
  await openDrawerWithOneProduct(page);
  const label = `Tiroir ${Date.now()}`;
  page.once('dialog', d => d.accept(label));
  await page.click('#btnHoldCart');
  await expect(page.locator('#cartBarCount')).toHaveText('Articles : 0');
  await closed(page);
  // La commande revient au comptoir : le prochain openEmptyCounter la solde, la Z n'est pas bloquée.
  const headers = { Authorization: `Bearer ${await managerToken(page.request)}` };
  const terminal = await page.evaluate(() => JSON.parse(localStorage.getItem('pos_device')!).terminalId);
  const held = await (await page.request.get(`/api/orders/counter/held?terminalId=${terminal}`, { headers })).json();
  const mine = held.find((h: { customerLabel: string }) => h.customerLabel === label);
  expect((await page.request.post(`/api/orders/counter/held/${mine.holdId}/recall`, { headers })).ok()).toBeTruthy();
});

test('facturation chambre depuis le tiroir : il se ferme', async ({ page }) => {
  await openDrawerWithOneProduct(page);
  await page.click('#btnPayModal');
  await page.click('#btnOpenRoomChargeModal');
  await expect(page.locator('#roomGuestName')).not.toHaveText('-');
  const box = (await page.locator('#signatureCanvas').boundingBox())!;
  await page.mouse.move(box.x + 30, box.y + 30);
  await page.mouse.down();
  await page.mouse.move(box.x + 140, box.y + 60, { steps: 5 });
  await page.mouse.up();
  await page.click('#formRoomCharge button[type="submit"]');
  await expect(page.locator('#roomChargeModal')).not.toHaveClass(/active/);
  await expect(page.locator('#cartBarCount')).toHaveText('Articles : 0');
  await closed(page);
});

test('annulation de la dernière ligne depuis le tiroir : il se ferme', async ({ page }) => {
  await openDrawerWithOneProduct(page);
  await page.click('#btnSendKitchen');
  await page.locator('#cartItemsList [data-action="void"]').click();
  await page.fill('#inputLineVoidReason', 'Erreur de saisie');
  await page.click('#lineVoidModal button[type="submit"]');
  await expect(page.locator('#cartBarCount')).toHaveText('Articles : 0');
  await closed(page);
});

test('portrait, table : la barre propose Cuisine, puis Encaisser une fois tout envoyé', async ({ page }) => {
  await open(page, 834, 1194);
  const kitchen = page.locator('#btnCartBarKitchen');
  const pay = page.locator('#btnCartBarPay');
  await expect(pay).toBeVisible();
  await expect(kitchen).toBeHidden();

  const auth = { Authorization: `Bearer ${await managerToken(page.request)}` };
  const number = `K${Date.now().toString().slice(-7)}`;
  expect((await page.request.post('/api/tables', { headers: auth, data: { tableNumber: number, capacity: 4 } })).status()).toBe(201);
  const openTable = async () => {
    await page.click('#btnNavFloor');
    await page.click('[data-floor-mode="cards"]');
    await page.locator('.table-card').filter({ has: page.locator('.table-num', { hasText: new RegExp(`^${number}$`) }) }).click();
    await expect(page.locator('#activeTableBadge')).toHaveText(`Table ${number}`);
    await page.click('#btnNavPos');
  };

  // Table vide puis brouillon : Cuisine.
  await openTable();
  await expectInViewport(page, kitchen);
  await expect(pay).toBeHidden();
  await page.locator('#productsGrid .product-card:not(:has-text("Options"))').first().click();
  await expect(page.locator('#cartBarCount')).toHaveText('Articles : 1');
  await expect(kitchen).toBeVisible();
  await kitchen.click();
  await expect(page.locator('#floorPlanView')).toHaveClass(/active/);

  // Tout est envoyé : Encaisser. La table est soldée en fin de test.
  await openTable();
  await expect(page.locator('#cartBarCount')).toHaveText('Articles : 1');
  await expectInViewport(page, pay);
  await expect(kitchen).toBeHidden();
  await pay.click();
  await page.click('.tender-types-grid button[data-tender="Card"]');
  await expect(page.locator('#paymentModal')).not.toHaveClass(/active/);
});

test('arabe', async ({ page }) => {
  await page.addInitScript(() => localStorage.setItem('pos_lang', 'ar'));
  await open(page, 834, 1194);
  await expect(page.locator('html')).toHaveAttribute('dir', 'rtl');
  await expectInViewport(page, page.locator('#cartBar'));
  await openDrawer(page);
  await expectInViewport(page, page.locator('#cartPanel'));
  await expectInViewport(page, page.locator('#btnPayModal'));
});

for (const [w, h] of [[834, 1194], [1080, 810]]) test(`${w}x${h} : aucune vue ne déborde`, async ({ page }) => {
  await open(page, w, h, '9999');
  const buttons = page.locator('.nav-btn');
  await expect(buttons).toHaveCount(9);
  for (let i = 0; i < 9; i++) {
    const view = (await buttons.nth(i).getAttribute('data-view'))!;
    await buttons.nth(i).dispatchEvent('click');
    await expect(page.locator('.view-panel.active')).toHaveAttribute('id', view);
    await page.waitForTimeout(1000); // le contenu de la vue arrive du serveur
    const m = await page.evaluate(() => {
      const panel = document.querySelector('.view-panel.active')!;
      return {
        overflowX: document.documentElement.scrollWidth - innerWidth,
        // body masque le débordement : on mesure aussi la vue et la zone d'administration.
        innerX: Math.max(...[panel, ...panel.querySelectorAll('.admin-content')].map(e => e.scrollWidth - e.clientWidth)),
        overflowY: panel.getBoundingClientRect().bottom - innerHeight,
      };
    });
    expect.soft(m.overflowX, `${view} : largeur`).toBeLessThanOrEqual(0);
    expect.soft(m.innerX, `${view} : largeur de la vue`).toBeLessThanOrEqual(1);
    expect.soft(m.overflowY, `${view} : bas`).toBeLessThanOrEqual(1);
  }
});
