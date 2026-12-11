# Remise en montant par article et reçu v4 — plan d'exécution

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Remise en euros sur une ligne de commande (serveur, web, iPad connecté, iPad autonome), signée dans un reçu version 4 et affichée sur le ticket imprimé avec la remise en %.

**Architecture:** Une colonne `DiscountAmountCents` (centimes, défaut 0) s'ajoute à `OrderItems` et `FiscalReceiptLines`, exclusive avec `DiscountPercent`. Le TTC de ligne devient `max(0, base − montant)` ; TVA, remise globale et paiement par article partent déjà du TTC de ligne. La version 4 de la signature ajoute ce champ en fin de ligne ; v1–v3 inchangées. Swift reproduit tout (migration V20).

**Tech Stack:** .NET 10 (EF Core SQLite, Minimal API, xUnit + FluentAssertions), vanilla JS + Playwright, Swift 6 (PosKit, Swift Testing, SwiftUI, XCUITest).

**Spec:** `docs/superpowers/specs/2026-12-07-remise-montant-ligne-recu-v4-design.md`

## Global Constraints

- Montants en centimes entiers (`Money`, `long`/`Int`) ; jamais `float`/`double` pour l'argent.
- Une ligne porte soit `DiscountPercent > 0`, soit `DiscountAmountCents > 0`, soit aucun ; une ligne offerte n'en porte aucun.
- Validation : valeur ≥ 0, 2 décimales au plus, % ≤ 100, motif obligatoire si valeur > 0, manager/admin, reçu actif → 409 `order_locked_by_receipt`, ligne offerte ou inconnue → 400. Messages : `errors.discount_value_precision`, `errors.discount_failed` (.NET) ; « La valeur de la remise est limitée à 2 décimales. », « Opération de remise échouée. » (Swift).
- Reçus v1, v2, v3 : formule et vérification inchangées. Nouveaux reçus : `HashVersion = 4`.
- Schéma .NET : `ApplySchema` dans `Program.cs`. Schéma iPad : nouvelle migration `schemaV20`, aucun script publié modifié.
- `Directory.Build.props` : warnings = erreurs ; `dotnet format` si doute (revert des ~5 fichiers sans rapport).
- Toute modification de `FiscalHashing`, `CheckoutPaymentService`, `ReceiptTaxCalculator`, `ArchiveNotice`, `TicketDocumentBuilder` ou des `.resx` impose de régénérer la fixture concernée (`WRITE_*_FIXTURE=1`) et de la rejouer côté Swift.
- i18n : FR/EN/AR pour toute clé ajoutée (web `i18n/*.json`, `.resx`, `Localizable.xcstrings`) ; échapper toute donnée injectée dans le HTML (`escapeHtml`).
- Après chaque tâche : suites complètes (.NET, PosKit, web quand le web est touché) et mise à jour de `docs/plans/archive/remise-montant-ligne-recu-v4-progress.md` (statut, nombres de tests .NET / PosKit / web, constats ouverts).

## Review Focus

1. Remise en € supérieure au total de la ligne : TTC 0, jamais négatif, ni dans le total ni dans la TVA ni dans le reçu ni sur le ticket (tests Tasks 1, 4).
2. Annulation partielle d'une ligne remisée en € : TTC replafonné, montant stocké inchangé (Task 1).
3. Avoir d'un reçu v4 : signature valide, `DiscountAmountCents` positif, TTC/HT négatifs, ligne Remise du ticket en `+` (Tasks 3, 4).
4. Paiement par article d'une ligne remisée en € puis du reste : Σ couvert = TTC de la ligne, au centime, identique .NET/Swift (Tasks 3, 7).
5. iPad à jour sur serveur ancien : aucune remise effacée par un corps sans `percent` (Task 6).

---

### Task 1: Domaine .NET — montant de remise de ligne

**Files:**
- Modify: `src/RestaurantPos.Domain/Entities/Order.cs` (`OrderItem`, `CalculateTotalTtc`)
- Modify: `src/RestaurantPos.Domain/Entities/OrderDiscounts.cs:21`
- Modify: `src/RestaurantPos.Api/Program.cs` (`ApplySchema`)
- Modify: `src/RestaurantPos.Application/Common/Interfaces/ITableManagementService.cs` (`ActiveOrderLineDto`), `src/RestaurantPos.Infrastructure/Services/TableManagementService.cs` (DTO l.288, fusion l.417)
- Test: `tests/RestaurantPos.Domain.Tests/OrderItemDiscountAmountTests.cs` (nouveau)

**Interfaces:**
- Produces: `OrderItem.DiscountAmountCents : long` ; `ActiveOrderLineDto.DiscountAmount : decimal` (euros, après `DiscountPercent`).

- [ ] **Step 1: Tests qui échouent**

```csharp
[Fact] public void AmountDiscount_SubtractsFromTheWholeLine()      // 3 × 2,50 − 2,00 = 5,50
    => Item(250, 3, amount: 200).CalculateTotalTtc().AmountInCents.Should().Be(550);
[Fact] public void AmountDiscount_IsCappedAtTheLineTotal()         // 1 × 5,00 − 8,00 = 0
    => Item(500, 1, amount: 800).CalculateTotalTtc().AmountInCents.Should().Be(0);
[Fact] public void AmountDiscount_IsRecappedWhenQuantityDrops()    // 3 → 1 : 2,50 − 2,00 = 0,50, montant stocké 200
[Fact] public void CompWins() => Item(500, 1, amount: 200, comp: true).CalculateTotalTtc().AmountInCents.Should().Be(0);
[Fact] public void OrderDiscounts_CountsTheRealAmountSaved()       // 5,00 − 8,00 : remises = 500, pas 800
```

- [ ] **Step 2:** `dotnet test tests/RestaurantPos.Domain.Tests --filter OrderItemDiscountAmountTests` → FAIL (membre absent).
- [ ] **Step 3:** Ajouter `DiscountAmountCents` ; règle : offert → 0 ; % > 0 → règle actuelle ; montant > 0 → `max(0, base − montant)` ; sinon base. `OrderDiscounts` : `else if (item.DiscountPercent > 0 || item.DiscountAmountCents > 0)`. `ApplySchema(db, log, "ALTER TABLE OrderItems ADD COLUMN DiscountAmountCents INTEGER NOT NULL DEFAULT 0")`. DTO : `Money.FromCents(item.DiscountAmountCents).ToDecimal()`. Fusion : ajouter `&& i.DiscountAmountCents == 0`.
- [ ] **Step 4:** même commande → PASS ; `dotnet test RestaurantPos.slnx` → vert.
- [ ] **Step 5:** Commit `feat(domaine): remise en montant sur une ligne de commande`.

### Task 2: Route et service .NET — type + valeur

**Files:**
- Modify: `src/RestaurantPos.Application/Common/Interfaces/IHospitalityServices.cs`, `src/RestaurantPos.Infrastructure/Services/OrderDiscountService.cs`, `src/RestaurantPos.Api/Endpoints/HospitalityEndpoints.cs`, `src/RestaurantPos.Api/Program.cs` (`DiscountOrderItemRequest`)
- Test: `tests/RestaurantPos.Api.Tests/HospitalityEndpointsTests.cs`

**Interfaces:**
- Consumes: Task 1.
- Produces: `DiscountOrderItemAsync(Guid orderId, Guid orderItemId, DiscountType type, decimal value, string? reason, Guid operatorId, CancellationToken ct = default)` ; `record DiscountOrderItemRequest(decimal Percent, string? Reason, Guid? OperatorId, DiscountType? Type = null, decimal? Value = null)` — `Type` absent ⇒ pourcentage avec `Percent`.

- [ ] **Step 1: Test `LineAmountDiscount_AppliesClearsAndExcludesPercent`** (table, ligne 20,00 €) :
  - `{type:1, value:2.5, reason:"Fidélité"}` → 200, `totalTtc` 17.50, ligne `DiscountPercent` 0 et `DiscountAmount` 2.50 ; audit unique `DiscountType.FixedAmount`, `Value` 2.5, `AmountSaved` 250 ;
  - puis `{type:0, value:10, reason:"x"}` → 18.00, `DiscountAmount` 0 (exclusivité) ;
  - `{type:1, value:2.555, reason:"x"}`, `{type:1, value:-1, reason:"x"}`, `{type:1, value:2, reason:" "}` → 400 ;
  - `{type:1, value:0}` → 20.00 ;
  - `LineDiscount_AppliesPercentToOneLineValidatesAndClears` (ancien corps `{percent, reason}`) reste vert.
- [ ] **Step 2:** `dotnet test tests/RestaurantPos.Api.Tests --filter HospitalityEndpointsTests` → FAIL.
- [ ] **Step 3:** Service : valider selon `type` (% ≤ 100) ; poser la valeur choisie (`DiscountAmountCents = Money.FromDecimal(value).AmountInCents` ou `DiscountPercent`) et remettre l'autre à 0 ; audit avec le `DiscountType` reçu. Endpoint : `type = req.Type ?? Percentage`, `value = req.Value ?? req.Percent` ; contrôle de précision sur `value`.
- [ ] **Step 4:** PASS ; suite .NET verte.
- [ ] **Step 5:** Commit `feat(api): remise de ligne en pourcentage ou en montant`.

### Task 3: Reçu signé v4 (.NET) et fixtures fiscales

**Files:**
- Modify: `src/RestaurantPos.Domain/Entities/FiscalReceipt.cs` (`FiscalReceiptLine`), `src/RestaurantPos.Domain/ValueObjects/ReceiptTaxCalculator.cs` (`ReceiptLineDraft` l.18, l.168), `src/RestaurantPos.Infrastructure/Services/CheckoutPaymentService.cs` (l.151, 157, 301, 307), `src/RestaurantPos.Infrastructure/Services/FiscalHashing.cs`, `src/RestaurantPos.Infrastructure/Services/ArchiveNotice.cs`, `src/RestaurantPos.Api/Program.cs` (`ApplySchema`)
- Modify (générateurs) : `tests/RestaurantPos.Infrastructure.Tests/FiscalReferenceFixtureTests.cs`, `LineSelectionReferenceFixtureTests.cs`, `ArchiveReferenceFixtureTests.cs`, `FecReferenceFixtureTests.cs`
- Test: `tests/RestaurantPos.Infrastructure.Tests/FiscalHashingTests.cs`, tests du paiement existants (`CheckoutPaymentService`)

**Interfaces:**
- Consumes: Task 1.
- Produces: `FiscalReceiptLine.DiscountAmountCents : long` (positif aussi dans l'avoir) ; `FiscalHashing.ReceiptCanonicalV4(FiscalReceipt)` ; `ReceiptLineDraft` gagne `long DiscountAmountCents` juste après `DiscountPercent`.

- [ ] **Step 1: Tests**
  - `V4_SignsTheLineDiscountAmount` : deux reçus v4 identiques sauf `DiscountAmountCents` (0 / 200) → signatures différentes ; le canonique v4 = canonique v3 avec `3:200` ajouté en fin de chaque ligne.
  - `V3_ReceiptStillVerifiesWithItsFormula` : reçu `HashVersion = 3` avec `DiscountAmountCents = 200` → `ReceiptHash` = hash v3 (champ ignoré).
  - `Checkout_IssuesV4WithTheLineAmount` : ligne 3 × 2,50 − 2,00 réglée 5,50 → reçu `HashVersion` 4, `DiscountAmountCents` 200, `LineTtcCents` 550 ; son avoir → `DiscountAmountCents` 200, `LineTtcCents` −550, chaîne vérifiée valide.
- [ ] **Step 2:** tests ciblés → FAIL.
- [ ] **Step 3:** Champ partout ; `HashVersion = 4` aux deux émissions ; `ReceiptCanonical` : `if (version >= 4) Add(text, l.DiscountAmountCents);` après `PaidQuantity, SharedBy` ; `ReceiptHash` : `>= 4` → v4. `ArchiveNotice` : décrire `DiscountAmountCents` et la version 4. `ApplySchema` : `ALTER TABLE FiscalReceiptLines ADD COLUMN DiscountAmountCents INTEGER NOT NULL DEFAULT 0`.
- [ ] **Step 4:** Un scénario par générateur : commande avec ligne 3 × 2,50 − 2,00 (fiscal : paiement total + avoir ; sélection : 1 unité payée = 184, puis les 2 autres = 366 ; archive et FEC : la journée contenant ce reçu). Régénérer, chacun puis relance sans variable → PASS :
  - `WRITE_FISCAL_FIXTURE=1 dotnet test tests/RestaurantPos.Infrastructure.Tests --filter FiscalReferenceFixtureTests`
  - `WRITE_LINESEL_FIXTURE=1 dotnet test tests/RestaurantPos.Infrastructure.Tests --filter LineSelectionReferenceFixtureTests`
  - `WRITE_ARCHIVE_FIXTURE=1 dotnet test tests/RestaurantPos.Infrastructure.Tests --filter ArchiveReferenceFixtureTests`
  - `WRITE_FEC_FIXTURE=1 dotnet test tests/RestaurantPos.Infrastructure.Tests --filter FecReferenceFixtureTests`
- [ ] **Step 5:** Suite .NET verte. Les tests Swift de référence échouent jusqu'à Task 7 : le noter dans la progression. Commit `feat(fiscal): reçu signé version 4 avec la remise en montant de chaque ligne`.

### Task 4: Ticket imprimé .NET — ligne Remise

**Files:**
- Modify: `src/RestaurantPos.Infrastructure/Printing/TicketDocumentBuilder.cs` (`AppendFrozenLines` l.309, chemin non figé l.292)
- Modify: `src/RestaurantPos.Infrastructure/Localization/SharedResource.resx`, `.fr.resx`, `.ar.resx`
- Modify: `tests/RestaurantPos.Infrastructure.Tests/TicketDocumentReferenceFixtureTests.cs`
- Run: `python3 ios/scripts/gen_ticket_texts.py` (régénère `ios/Packages/PosKit/Sources/PosKit/Printing/TicketTexts.swift`)

**Interfaces:**
- Consumes: Task 3.
- Produces: clé `receipt.line_discount` = « Remise » / « Discount » / « خصم ». Rendu, juste après la ligne de prix unitaire d'une ligne remisée non offerte, hors paiement par article : `TicketColumns("  " + label + (DiscountPercent > 0 ? $" -{pct} %" : ""), Amount(LineTtcCents − UnitPriceCents × Quantity))` (négatif pour une vente, positif pour un avoir ; jamais au-delà de la base).

- [ ] **Step 1:** Scénarios de fixture `receipt_line_discount_percent` (1 × 7,50, −10 %), `receipt_line_discount_amount` (3 × 2,50, −2,00), `receipt_line_discount_capped` (1 × 5,00, −8,00 → `Remise -5,00 €`) ; test `FrozenLines_ShowTheLineDiscount` : après `2,50 € x 3, 10 %` vient `Remise` / `-2,00 €` ; aucune ligne Remise en paiement par article ni pour une ligne offerte ; avoir → `+2,00 €`.
- [ ] **Step 2:** → FAIL.
- [ ] **Step 3:** Implémenter ; clé dans les trois `.resx` ; `python3 ios/scripts/gen_ticket_texts.py`.
- [ ] **Step 4:** `WRITE_TICKET_FIXTURE=1 dotnet test tests/RestaurantPos.Infrastructure.Tests --filter TicketDocumentReferenceFixtureTests` puis sans variable → PASS ; suite .NET verte.
- [ ] **Step 5:** Commit `feat(impression): ligne Remise sous chaque ligne remisée du ticket`.

### Task 5: Web — remise en € sur une ligne

**Files:**
- Modify: `src/RestaurantPos.Api/wwwroot/app.js` (modale Remise ~l.2600-2715, `postLineDiscount`, `lineCents`, badge `.line-discount-badge`, mapping des lignes ~l.2125 `discountAmount`), `index.html` (`?v=` de `app.js`), `i18n/{fr,en,ar}.json` (`order.discount_target_line` : « Remise : {qty}x {name} ({total} €) », « Discount: … », « خصم: … »)
- Test: `tests/RestaurantPos.Web.E2ETests/tests/discount-summary.spec.ts`

**Interfaces:**
- Consumes: Task 2 (corps `{type, value, reason, percent}`).

- [ ] **Step 1:** Test `une remise en € sur un seul article baisse ce seul article` : deux produits, cible index 1, bouton `5.00 €` visible, valeur `1`, unité `FixedAmount` → badge `-1.00 €`, TTC = avant − 100 centimes, HT + TVA = TTC, retrait → TTC initial. Le test % existant n'attend plus les boutons € masqués.
- [ ] **Step 2:** API neuve (base jetable), `POS_WEB_URL=http://127.0.0.1:<port> npx playwright test tests/discount-summary.spec.ts --project='iPad Pro 11'` → FAIL.
- [ ] **Step 3:** Cible ligne : boutons € et unité actifs ; envoi `{ type, value, reason, percent: type === 0 ? value : undefined }` ; `lineCents` : montant → `max(0, base − Math.round(discountAmount × 100))` ; badge `-X%` ou `-X.XX €`.
- [ ] **Step 4:** PASS ; suite web complète verte sur base neuve.
- [ ] **Step 5:** Commit `feat(web): remise en montant sur un article`.

### Task 6: PosKit — modèles, calcul et API

**Files:**
- Modify: `ios/Packages/PosKit/Sources/PosKit/Models/OrderModels.swift` (`OrderLine.discountAmount`), `Core/OrderMath.swift` (`CartLine.discountAmount`, `lineTotal`, `init(serverLine:)`), `Core/OrderDiscounts.swift`, `Core/CashMath.swift`, `Networking/PosAPI.swift`, `Networking/HTTPPosAPI.swift`, `Testing/InMemoryPosAPI.swift`, `Stores/TicketStore.swift`
- Test: fichiers existants de `OrderMath`, `OrderDiscounts`, `HTTPPosAPI` et `TicketStore` dans `ios/Packages/PosKit/Tests/PosKitTests/`

**Interfaces:**
- Produces: `CartLine.discountAmount: Money` (défaut `.zero`) ; `OrderLine.discountAmount: Money?` (`nil` = serveur ancien) ; `PosAPI.discountItem(orderId: UUID, lineId: UUID, type: DiscountType, value: Decimal, reason: String, operatorId: UUID?) async throws` (remplace la signature en %) ; `TicketStore.discountLine(lineId: UUID, type: DiscountType, value: Decimal, reason: String) async -> Bool` ; `TicketStore.supportsLineAmountDiscount: Bool` (vrai si une ligne serveur a `discountAmount != nil`).

- [ ] **Step 1:** Tests : `lineTotal` 3 × 2,50 − 2,00 = 550 ; plafond 500 − 800 = 0 ; `OrderDiscounts` compte 500 ; ligne JSON sans `discountAmount` → `nil` ; `HTTPPosAPI` encode `{type:0,value:10,percent:10,…}` pour un % et `{type:1,value:2,…}` sans `percent` pour un montant ; `supportsLineAmountDiscount` faux sur une commande sans le champ.
- [ ] **Step 2:** `cd ios/Packages/PosKit && swift test --filter <noms>` → FAIL.
- [ ] **Step 3:** Implémenter (règle identique au .NET, centimes via `Money`) ; `InMemoryPosAPI` : même validation et exclusivité ; `LocalPosAPI` : adapter l'appel à la nouvelle signature (logique complète en Task 7).
- [ ] **Step 4:** PASS ; `swift test` complet : seuls les tests de référence fiscale et ticket (Tasks 7-8) peuvent échouer, listés dans la progression.
- [ ] **Step 5:** Commit `feat(poskit): remise en montant sur une ligne (modèles, calcul, API)`.

### Task 7: PosKit autonome — V20, reçu v4, archive, FEC

**Files:**
- Create: `ios/Packages/PosKit/Sources/PosKit/Local/LocalSchemaV20.swift`
- Modify: `Local/LocalMigrator.swift` (`steps` += `schemaV20`), `Local/LocalOrderRepository.swift` (écriture l.55, lecture l.127, `setLineDiscount`), `Local/LocalPosAPI+Discounts.swift` (`discountItem` type + valeur), `Local/LocalPosAPI+Orders.swift` (fusion : exclure les lignes remisées en montant), `Local/FiscalHashing.swift` (v4, après l.120), `Local/FiscalReceiptMath.swift`, `Local/LocalFiscalRepository.swift` (l.229 `hashVersion: 4`, colonne), `Local/LocalFiscalRepository+ArchiveContent.swift`, `Local/LocalArchiveNotice.swift`
- Test: `Tests/PosKitTests/Local/LocalDiscountTests.swift`, `Local/LocalMigratorTests.swift`, `FiscalHashingTests.swift`, `FiscalReceiptMathTests.swift`, `LocalSelectionReferenceTests.swift`, `LocalFecReferenceTests.swift`, `ArchiveReferenceSupport.swift`

**Interfaces:**
- Consumes: Task 3 (fixtures), Task 6 (signature `discountItem`).
- Produces: `schemaV20` = `ALTER TABLE OrderItems ADD COLUMN DiscountAmountCents INTEGER NOT NULL DEFAULT 0;` + même colonne sur `FiscalReceiptLines`.

- [ ] **Step 1:** Tests : `lineAmountDiscountAppliesIsAuditedAndExcludesPercent` (burger 1950 + café 850, −2,50 € sur le burger → 2550, audit type 1 valeur 2.5 économie 250, puis % → montant remis à 0, 0 retire) ; migration d'une base V19 contenant un reçu v3 → V20 : reçu intact et vérifié, colonnes présentes ; `FiscalHashingTests` rejoue les reçus v4 de `fiscal_reference.json` ; références sélection, archive, FEC rejouées.
- [ ] **Step 2:** → FAIL.
- [ ] **Step 3:** Implémenter ; `FiscalHashing` Swift : `if version >= 4 { fields += ["\(l.discountAmountCents)"] }`.
- [ ] **Step 4:** `swift test` complet → vert, sauf référence ticket (Task 8).
- [ ] **Step 5:** Commit `feat(autonome): remise en montant, migration V20, reçu signé version 4`.

### Task 8: PosKit impression — ligne Remise

**Files:**
- Modify: `ios/Packages/PosKit/Sources/PosKit/Printing/TicketInputs.swift` (`TicketReceiptLine` l.48 : `discountPercent`, `discountAmountCents`, `isComp` si absents), `Printing/TicketBuilder.swift` (~l.424), `Local/LocalPosAPI+PrintDispatch.swift` (remplissage)
- Test: `Tests/PosKitTests/TicketReferenceFixture.swift` et le test qui rejoue `ticket_document_reference.json`

**Interfaces:**
- Consumes: Task 4 (fixture, `TicketTexts.swift` régénéré).

- [ ] **Step 1:** Rejouer la fixture : scénarios `receipt_line_discount_*` → FAIL constaté.
- [ ] **Step 2:** Implémenter la même ligne que le .NET (mêmes conditions, même montant).
- [ ] **Step 3:** `swift test` complet → vert.
- [ ] **Step 4:** Commit `feat(impression-ipad): ligne Remise sous chaque ligne remisée`.

### Task 9: App iPad — écran Remise et badge

**Files:**
- Modify: `ios/RestaurantPOS/Features/Order/OrderSheets.swift` (`DiscountSheet`), `ios/RestaurantPOS/Features/Order/TicketPanel.swift` (badge l.346), `ios/RestaurantPOS/Resources/Localizable.xcstrings` (`order.discount_line_option %lld %@ %@` : « Remise : %lld× %@ (⁦%@⁩) » / « Discount: … » / « خصم: … »)
- Test: `ios/RestaurantPOSUITests/OrderFlowUITests.swift`

**Interfaces:**
- Consumes: Task 6 (`discountLine`, `supportsLineAmountDiscount`).

- [ ] **Step 1:** XCUITest `testLineAmountDiscount` (`-UITestMode -UITestPaired -UITestPin 1234`) : cible ligne via `discount.target`, préréglage `5 €`, `discount.apply` → badge du montant sur la ligne, total réduit de 5 €.
- [ ] **Step 2:** `xcodebuild test … -only-testing:RestaurantPOSUITests/OrderFlowUITests/testLineAmountDiscount` → FAIL.
- [ ] **Step 3:** `Target.linePercent` → `lineDiscount(UUID)` ; préréglages € et unité actifs si `ticket.supportsLineAmountDiscount`, sinon % seul ; badge `GlobalDiscount(type:value:).label` selon % ou montant.
- [ ] **Step 4:** test ciblé PASS ; build simulateur réussi ; `./scripts/test.sh unit` vert.
- [ ] **Step 5:** Commit `feat(ipad): remise en montant sur un article`.

### Task 10: Vérification finale et docs

**Files:**
- Modify: `docs/parite-dotnet-swift.md` (reçu v4, V20), `CLAUDE.md` (migrations jusqu'à V20, reçus version 4), `docs/fiscal.md` (format v4)
- Modify: `docs/plans/archive/remise-montant-ligne-recu-v4-progress.md`

- [ ] **Step 1:** `dotnet test RestaurantPos.slnx`, `cd ios && ./scripts/test.sh unit`, suite Playwright complète sur base neuve, `./scripts/test.sh ui` → tout vert ; nombres notés dans la progression.
- [ ] **Step 2:** Une phrase par doc, au style existant.
- [ ] **Step 3:** Commit `docs: reçu signé version 4 et migration V20`.
