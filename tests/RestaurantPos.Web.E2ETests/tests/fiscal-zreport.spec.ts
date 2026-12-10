import { test, expect } from '@playwright/test';

test.describe('Fiscalité NF525, Clôtures & Export FEC', () => {

  async function ensureLoggedIn(page: any) {
    await page.goto('/?nocache=' + Date.now());
    await page.waitForLoadState('domcontentloaded');

    const pinModal = page.locator('#pinLockModal');
    if (await pinModal.evaluate((el: HTMLElement) => el.classList.contains('active'))) {
      await page.click('#btnPinClear');
      await page.click('.pin-keypad button[data-val="1"]');
      await page.click('.pin-keypad button[data-val="2"]');
      await page.click('.pin-keypad button[data-val="3"]');
      await page.click('.pin-keypad button[data-val="4"]');
      await expect(pinModal).not.toHaveClass(/active/);
    }
  }

  test('le rapport X porte sur le terminal de l\'appareil appairé, sinon sur POS_MAIN_TERM', async ({ page }) => {
    const asked: string[] = [];
    await page.route('**/api/fiscal/x-report?**', route => {
      asked.push(new URL(route.request().url()).searchParams.get('terminalId') ?? '');
      return route.continue();
    });

    // Sans appareil appairé : l'ancien poste principal.
    await ensureLoggedIn(page);
    await page.click('#btnNavFiscal');
    await page.click('#btnPreviewX');
    await expect.poll(() => asked.at(-1)).toBe('POS_MAIN_TERM');

    // Appareil appairé T77 : les reçus s'écrivent sous T77, c'est donc son rapport X qu'il faut lire.
    await page.evaluate(() => localStorage.setItem('pos_device', JSON.stringify({ token: 'x', terminalId: 'T77', name: 'Caisse test' })));
    await ensureLoggedIn(page);
    await page.click('#btnNavFiscal');
    await page.click('#btnPreviewX');
    await expect.poll(() => asked.at(-1)).toBe('T77');
    await page.evaluate(() => localStorage.removeItem('pos_device'));
  });

  test('Doit naviguer vers l onglet Fiscalité NF525 et afficher les sections légales', async ({ page }) => {
    await ensureLoggedIn(page);

    // Click Fiscal tab
    await page.click('#btnNavFiscal');
    await expect(page.locator('#fiscalView')).toHaveClass(/active/);

    // Verify sections exist
    await expect(page.locator('#btnPreviewX')).toBeVisible();
    await expect(page.locator('#btnExecuteZ')).toBeVisible();
    await expect(page.locator('#btnExportFec')).toBeVisible();
    await expect(page.locator('#fiscalReportDisplay')).toBeVisible();
  });

  test('Doit afficher l aperçu du Rapport X en direct', async ({ page }) => {
    await ensureLoggedIn(page);

    await page.click('#btnNavFiscal');
    await expect(page.locator('#fiscalView')).toHaveClass(/active/);

    // Click Aperçu Rapport X
    await page.click('#btnPreviewX');

    // Verify slip title or tag
    await expect(page.locator('#slipTitle')).toContainText('RAPPORT');
    await expect(page.locator('#slipTerminal')).toContainText('POS_MAIN_TERM');
  });

  test('l\'aperçu du rapport liste les articles par famille, noms échappés', async ({ page }) => {
    await page.route('**/api/fiscal/x-report?**', route => route.fulfill({ json: {
      terminalId: 'POS_MAIN_TERM', totalSalesTtc: 27, totalSalesHt: 24.5, receiptCount: 2, perpetualGrandTotal: 27,
      vatBreakdown: {}, paymentTotals: {},
      details: { hasGlobalDiscount: true, categories: [
        { categoryName: 'Plats', subtotalTtcCents: 2400, items: [{ productName: '<img src=x onerror=alert(1)>', quantity: 2, totalTtcCents: 2400 }] },
        { categoryName: null, subtotalTtcCents: 300, items: [{ productName: 'Café', quantity: 1, totalTtcCents: 300 }] },
      ] },
    } }));
    await ensureLoggedIn(page);
    await page.click('#btnNavFiscal');
    await page.click('#btnPreviewX');

    const items = page.locator('#slipItems');
    await expect(items).toContainText('Plats');
    await expect(items).toContainText('2x <img src=x onerror=alert(1)>');
    await expect(items).toContainText('24.00 €');
    await expect(items).toContainText('Autres');
    await expect(items).toContainText('1x Café');
    await expect(items).toContainText('avant remise');
    await expect(items.locator('img')).toHaveCount(0);
  });

  test('le rapport X signale les ventes simulées et n\'affiche pas de cumul de l\'exercice', async ({ page }) => {
    await page.route('**/api/fiscal/x-report?**', route => route.fulfill({ json: {
      terminalId: 'POS_MAIN_TERM', totalSalesTtc: 10, totalSalesHt: 9.09, receiptCount: 1, perpetualGrandTotal: 10, vatBreakdown: {}, paymentTotals: {},
      details: { hasGlobalDiscount: false, categories: [{ categoryName: 'Plats', subtotalTtcCents: 1000, items: [{ productName: 'Plat', quantity: 1, totalTtcCents: 1000 }] }],
        activity: { discountsCents: 0, compsCents: 0, voidCount: 0, voidCents: 0, simulationCount: 1, simulationCents: 1000 } },
    } }));
    await ensureLoggedIn(page);
    await page.click('#btnNavFiscal');
    await page.click('#btnPreviewX');
    await expect(page.locator('#slipItems')).toContainText('Dont ventes simulées (1)');
    await expect(page.locator('#rowFiscalYear')).toBeHidden();
  });

  test('le dernier Z affiche le cumul de l\'exercice', async ({ page }) => {
    await page.route('**/api/fiscal/latest-closure?**', route => route.fulfill({ json: {
      closureSequence: 3, totalSalesTtc: 5, totalSalesHt: 4.55, receiptCount: 1, perpetualGrandTotal: 120, fiscalYearTotal: 22,
      vatBreakdown: {}, paymentTotals: {}, signatureHash: 'ABC', closedAtUtc: '2026-12-10T20:00:00Z',
    } }));
    await ensureLoggedIn(page);
    await page.click('#btnNavFiscal');
    await expect(page.locator('#rowFiscalYear')).toBeVisible();
    await expect(page.locator('#slipFiscalYear')).toHaveText('22.00 €');
  });

  test('Doit afficher le formulaire de téléchargement FEC', async ({ page }) => {
    await ensureLoggedIn(page);

    await page.click('#btnNavFiscal');
    await expect(page.locator('#fiscalView')).toHaveClass(/active/);

    await expect(page.locator('#fecStartDate')).toBeVisible();
    await expect(page.locator('#fecEndDate')).toBeVisible();
    await expect(page.locator('#fecSiren')).toHaveValue('123456789');
    await expect(page.locator('#btnExportFec')).toBeVisible();
  });

  test('exporte les ventes en CSV sur la période choisie, depuis le 1er du mois par défaut', async ({ page }) => {
    await ensureLoggedIn(page);
    await page.click('#btnNavFiscal');

    await expect(page.locator('#fecStartDate')).toHaveValue(/-01$/);
    await page.fill('#fecStartDate', '2026-09-01');
    await page.fill('#fecEndDate', '2026-09-30');
    const [download] = await Promise.all([page.waitForEvent('download'), page.click('#btnExportSalesCsv')]);
    expect(download.suggestedFilename()).toBe('ventes-20260901-20260930.csv');
    await expect(page.locator('#fecStatusMessage')).toContainText('ventes-20260901-20260930.csv');
  });
});
