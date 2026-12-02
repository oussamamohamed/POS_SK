# Paysage et portrait sur iPad (client web) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Le client web garde sa disposition large en paysage et a une disposition portrait avec le panier en tiroir.

**Architecture:** Deux media queries complémentaires remplacent les seuils 1100/1101 px. En portrait, `.pos-cart-panel` (unique dans le DOM) devient une feuille `position: fixed`, pilotée par une classe sur `#posView` ; une barre `#cartBar` reste visible et délègue le paiement à `#btnPayModal`.

**Tech Stack:** HTML / CSS / JS sans framework (`src/RestaurantPos.Api/wwwroot/`), Playwright (`tests/RestaurantPos.Web.E2ETests/`).

**Spec:** `docs/superpowers/specs/2026-12-02-ipad-orientations-design.md`

## Global Constraints

- Disposition portrait : `@media (orientation: portrait), (max-width: 899px)`. Disposition large : `@media (orientation: landscape) and (min-width: 900px)`.
- Les ids existants (`btnPayModal`, `btnSendKitchen`, `summaryTtc`, `productsGrid`…) ne changent pas ; aucun test existant n'est modifié.
- Portrait : catalogue pleine largeur sur 3 colonnes ; tiroir d'environ 68 % de la hauteur ; `data-hand` sans effet.
- Tailles vérifiées : 744×1133, 820×1180, 834×1194, 1032×1376 (portrait) ; 1080×810, 1194×834 (paysage).
- Textes nouveaux dans `i18n/fr.json`, `en.json`, `ar.json` ; propriétés logiques (`inset-inline`) pour le RTL.
- Hors périmètre : iPhone, refonte des autres vues, app iPad native.

Écarts à la spec, à valider avec le plan :
- Pas de nouveau projet Playwright : `orientation.spec.ts` fixe ses tailles avec `setViewportSize` et tourne sur les deux projets existants.
- « Paysage inchangé » n'est pas tenable entre 900 et 1100 px (aujourd'hui en colonne, donc cassé) : ces écrans passent en disposition large.
- Portrait en 3 colonnes : les emplacements vides sont masqués, donc les positions personnalisées de la grille (4×4) sont tassées dans l'ordre.

## Review Focus

- Rotation avec tiroir ouvert : en paysage, tiroir fermé, pas de voile, panier visible (Task 3).
- Ticket long (20 lignes) : les lignes défilent, « Encaisser » reste dans l'écran (Task 3).
- Panier vide, appui sur « Encaisser » de la barre : toast « montant nul », pas de fenêtre de paiement (Task 2).
- Changement de vue avec tiroir ouvert : fermé au retour sur la caisse (Task 3).
- Arabe (RTL) en portrait : barre et tiroir entièrement dans l'écran (Task 3).

## Environnement de test

Depuis la racine, API sur base temporaire (lancer en arrière-plan, arrêter par son PID, jamais `pkill -f`) :

```bash
dotnet build src/RestaurantPos.Api
```

```bash
ASPNETCORE_ENVIRONMENT=Development ASPNETCORE_URLS=http://127.0.0.1:5099 \
Jwt__Secret="SuperSecretKeyForRestaurantPosSystemThatIsAtLeast32BytesLong!" \
ConnectionStrings__DefaultConnection="Data Source=$(mktemp -d)/t.db" \
dotnet src/RestaurantPos.Api/bin/Debug/net10.0/RestaurantPos.Api.dll
```

Tests, depuis `tests/RestaurantPos.Web.E2ETests` (noté `PW` ci-dessous) :

```bash
POS_WEB_URL=http://127.0.0.1:5099 npx playwright test orientation.spec.ts
```

---

### Task 0: Branche et correctifs en attente

**Files:** `wwwroot/app.js`, `wwwroot/styles.css` (déjà modifiés), spec et plan.

- [ ] **Step 1:** `git switch -c feat/orientations-ipad`
- [ ] **Step 2:** Commit `fix(web): grille produits dessinée en double ; hauteur 100dvh sur Safari iPad` (`app.js`, `styles.css`).
- [ ] **Step 3:** Commit `docs: spec et plan paysage / portrait iPad`. Ne pas ajouter `.archify/`, `.idea/`, `.openidea/`, `skills/`.

### Task 1: Points de rupture par orientation

**Files:**
- Modify: `src/RestaurantPos.Api/wwwroot/styles.css:259-271` (colonne), `:359-363` (row-reverse), grille produits
- Create: `tests/RestaurantPos.Web.E2ETests/tests/orientation.spec.ts`

**Interfaces:**
- Produces (dans la spec de test) : `PORTRAIT: [number, number][]`, `LANDSCAPE: [number, number][]`, `open(page, w, h)` (`setViewportSize`, puis `pairTill` et `loginWithPin(page, '1234')` de `helpers/pairing.ts`), `expectInViewport(page, locator)` (les 4 bords dans `viewportSize()`, tolérance 1 px).

- [ ] **Step 1: Tests en échec**

```ts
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
  // 3 clics synchrones sur les onglets de catégorie (page.evaluate), puis attente
  const names = await page.locator('#productsGrid .product-name').allTextContents();
  expect(names.length).toBeGreaterThan(0);
  expect(new Set(names).size).toBe(names.length);
});
```

- [ ] **Step 2:** `PW`. Attendu : FAIL (1080×810 en `column`, 4 colonnes en portrait).
- [ ] **Step 3: CSS.** Remplacer `(max-width: 1100px)` par la requête portrait et `(min-width: 1101px)` par la requête large. Ajouter un second bloc portrait en fin de fichier (avant `@media print`) : `html[data-hand] .app-shell { flex-direction: column; }`, `.main-col { min-height: 0; }`, `.pos-cart-panel { display: none; }` (provisoire, remplacé en Task 2), `.pos-catalog-panel { width: 100%; }`, `.products-grid { grid-template-columns: repeat(3, minmax(0, 1fr)); grid-template-rows: none; grid-auto-rows: minmax(110px, 1fr); overflow-y: auto; }`, `.product-card-empty { display: none; }`.
- [ ] **Step 4:** `PW`. Attendu : PASS.
- [ ] **Step 5:** Commit `feat(web): disposition large ou portrait selon l'orientation`.

### Task 2: Barre du ticket et tiroir

**Files:**
- Modify: `wwwroot/index.html` (dans `#posView`, après `.pos-layout`)
- Modify: `wwwroot/styles.css` (bloc portrait)
- Modify: `wwwroot/app.js` (`renderCart` ~l.2153, liaisons près de `btnPayModal` ~l.2661)
- Modify: `wwwroot/i18n/{fr,en,ar}.json`
- Test: `orientation.spec.ts`

**Interfaces:**
- Produces (DOM) : `#cartBar` contenant `button#btnCartToggle[aria-controls=cartPanel][aria-expanded]` (texte dans `#cartBarCount`), `#cartBarTotal`, `button#btnCartBarPay` ; `#cartScrim` ; `id="cartPanel"` ajouté à `.pos-cart-panel` ; `button#btnCartClose` premier enfant du panneau.
- Produces (JS) : `setCartDrawer(open: boolean): void` : bascule la classe `cart-open` sur `#posView`, `aria-expanded`, `role="dialog"` + `aria-modal` sur `#cartPanel` quand ouvert seulement ; focus sur `#btnCartClose` à l'ouverture, retour sur `#btnCartToggle` à la fermeture ; sans effet (ni focus) si l'état est déjà le bon.
- Clés i18n : `order.cart_bar_count` (« Articles : {count} » / « Items: {count} » / « الأصناف: {count} »), `order.cart_drawer_close` (« Fermer le ticket » / « Close ticket » / « إغلاق الفاتورة »).

- [ ] **Step 1: Tests en échec**

```ts
for (const [w, h] of PORTRAIT) test(`portrait ${w}x${h} : barre puis tiroir`, async ({ page }) => {
  await open(page, w, h);
  await expectInViewport(page, page.locator('#btnCartBarPay'));
  await expect(page.locator('#cartPanel')).toBeHidden();
  await page.locator('#productsGrid .product-card:not(:has-text("Options"))').first().click();
  await expect(page.locator('#cartBarCount')).toHaveText('Articles : 1');
  await expect(page.locator('#cartBarTotal')).toHaveText((await page.locator('#summaryTtc').textContent())!);
  await page.click('#btnCartToggle');
  for (const id of ['btnSendKitchen', 'btnHoldCart', 'btnDiscountModal', 'btnTransferModal', 'btnSplitBill', 'btnPayModal'])
    await expectInViewport(page, page.locator('#' + id));
});
test('panier vide : la barre refuse le paiement', async ({ page }) => {
  await open(page, 834, 1194);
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
```

- [ ] **Step 2:** `PW`. Attendu : FAIL (`#btnCartBarPay` introuvable).
- [ ] **Step 3: Implémenter.** CSS hors requêtes : `#cartBar, #cartScrim, #btnCartClose { display: none; }`. En portrait : `#posView.active { flex-direction: column; }`, `.pos-layout { flex: 1; min-height: 0; }`, `#cartBar` en flex, `flex: none`, `padding-bottom: max(12px, env(safe-area-inset-bottom))`, cibles ≥ 44 px ; `.pos-cart-panel` remplace `display: none` par `display: flex; position: fixed; inset-inline: 0; bottom: 0; width: auto; min-width: 0; height: 68%; height: 68dvh; z-index: 900; visibility: hidden; transform: translateY(100%)` ; `#posView.cart-open` rend le panneau visible et affiche `#cartScrim` (fixed, plein écran, z-index 890) ; `.cart-summary { flex: none; }` et `.cart-items-list { min-height: 0; }`. JS : `renderCart` met à jour `#cartBarCount` (somme des `quantity` de `state.cart`) et `#cartBarTotal` (même texte que `summaryTtc`) ; `#btnCartToggle` ouvre ; `#btnCartBarPay` appelle `elements.btnPayModal.click()`.
- [ ] **Step 4:** `PW`. Attendu : PASS. Si le bas du tiroir ne touche pas le bas de l'écran, un ancêtre porte un `transform` : le retirer en portrait.
- [ ] **Step 5:** Commit `feat(web): panier en tiroir et barre du ticket en portrait`.

### Task 3: Fermeture, rotation, cas limites

**Files:** Modify `wwwroot/app.js` (`switchView` l.463, liaisons du tiroir), `wwwroot/styles.css` ; Test `orientation.spec.ts`.

**Interfaces:** Consumes `setCartDrawer(open)`.

- [ ] **Step 1: Tests en échec** (834×1194 sauf mention)

```ts
const closed = async (page) => {
  await expect(page.locator('#cartPanel')).toBeHidden();
  await expect(page.locator('#btnCartToggle')).toHaveAttribute('aria-expanded', 'false');
};
test('fermeture : bouton, voile, Échap, glissement vers le bas', ...)
  // rouvrir entre chaque ; closed(page) après chaque ; voile : page.mouse.click(400, 100) ;
  // glissement : page.mouse down au centre de #btnCartClose, move y+150, up
test('Échap avec une fenêtre par-dessus : le tiroir reste', ...)
  // ajouter un article, ouvrir le tiroir, clic #btnDiscountModal, Escape : #cartPanel visible
test('rotation tiroir ouvert', ...)
  // 1194x834 : #cartScrim caché, #cartPanel visible et sans attribut role ; retour 834x1194 : closed(page)
test('changement de vue', ...)
  // tiroir ouvert ; dispatchEvent('click') sur #btnNavFloor puis #btnNavPos : closed(page)
test('ticket de 20 lignes', ...)
  // 744x1133 ; ajouter un article puis 19 clics 'plus' ou produits répétés jusqu'à quantité 20 ;
  // tiroir ouvert : expectInViewport(#btnPayModal) ; #cartBarCount = 'Articles : 20'
test('arabe', ...)
  // addInitScript localStorage 'pos_lang' = 'ar' ; html[dir=rtl] ; expectInViewport(#cartBar), puis tiroir ouvert : #cartPanel, #btnPayModal
```

- [ ] **Step 2:** `PW`. Attendu : FAIL sur fermeture, rotation, changement de vue.
- [ ] **Step 3: Implémenter.** `#btnCartClose` (poignée, `aria-label` via `order.cart_drawer_close`, `touch-action: none`) : clic ferme ; `pointerdown` / `pointerup` avec Δy > 80 px ferme. Clic sur `#cartScrim` ferme. `keydown` Escape ferme seulement si aucun `.modal-overlay.active`. `matchMedia` de la requête large, événement `change` : `setCartDrawer(false)`. `switchView` appelle `setCartDrawer(false)`.
- [ ] **Step 4:** `PW`. Attendu : PASS.
- [ ] **Step 5:** Commit `feat(web): fermeture du tiroir, rotation et cas limites`.

### Task 4: Non-régression et autres vues

**Files:** `orientation.spec.ts`, `wwwroot/styles.css` si nécessaire.

- [ ] **Step 1: Test** : pour 834×1194 et 1080×810, parcourir les 9 boutons `.nav-btn` (`dispatchEvent('click')`, PIN `9999`) ; pour chaque : `document.documentElement.scrollWidth <= innerWidth` et bas de `.view-panel.active` ≤ `innerHeight + 1`.
- [ ] **Step 2:** `PW` ; corriger seulement ce qui échoue, dans la requête concernée (débordement, pas de refonte).
- [ ] **Step 3:** Suite complète : `POS_WEB_URL=http://127.0.0.1:5099 npx playwright test`. Attendu : seuls les échecs déjà connus (`daily-summary` Chromium, happy hour selon l'heure) ; tout autre échec se corrige.
- [ ] **Step 4:** `dotnet test RestaurantPos.slnx`. Attendu : 0 échec.
- [ ] **Step 5:** Commit `test(web): non-régression des vues en portrait et paysage`.
- [ ] **Step 6:** Contrôle par l'utilisateur sur l'iPad réel (Safari avec ses barres) : seul moyen de confirmer `dvh` et le glissement.
