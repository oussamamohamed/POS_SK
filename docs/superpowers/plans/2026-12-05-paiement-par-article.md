# Paiement par article : plan d'implémentation

> **À reprendre (05/12/2026)** : écrit avant les [lignes figées dans chaque reçu](../specs/2026-12-05-recus-lignes-signees-design.md). `ReceiptLineAllocations` est remplacée par `FiscalReceiptLines` (quantité payée et `SharedBy` à ajouter) ; montant par ligne et solde sont ceux de cette spécification. Ne pas exécuter en l'état.

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** à une table, chaque client paie ses articles (éventuellement partagés), avec son reçu et sa TVA.

**Architecture:** la commande reste entière ; chaque reçu par article insère des lignes `ReceiptLineAllocations`. Le calcul (net par ligne, montant dû, TVA) est une fonction pure dans le Domain, recopiée dans `PosKit/Core` et vérifiée par une fixture de référence. Le web demande le montant au serveur.

**Tech Stack:** .NET 10 Minimal API + EF Core/SQLite, Swift 6 (PosKit, SwiftUI, iPadOS 17+), JS vanilla, xUnit, Swift Testing, XCUITest, Playwright.

**Spec:** `docs/superpowers/specs/2026-12-05-paiement-par-article-design.md`

## Global Constraints

- Montants en centimes entiers ; jamais `float`/`double`. Arrondis identiques .NET / Swift.
- `SignatureHash` et le format du JSON de TVA signé ne changent pas. Les fixtures fiscales existantes doivent rester identiques.
- Pas de migration EF : `ApplySchema` dans `Program.cs`. Mode autonome : migration **V18**, aucun script publié modifié.
- `sharedBy` de 1 à 12 ; `quantity` de 1 à la quantité de la ligne.
- Comptoir et chambre : pas de paiement par article.
- Libellés et erreurs FR/EN/AR. Sortie web échappée.
- Après chaque tâche : suite complète concernée, puis mise à jour de `docs/plans/2026-12-05-paiement-par-article-progress.md` (statut, nombres de tests .NET / PosKit / web, points ouverts).
- `dotnet format` reformate des fichiers sans rapport : les rétablir.
- Avant la tâche 1 : les changements non commités (démonstration iPad, bouton Split, documents) sont commités avec l'accord de l'utilisateur ; travail sur la branche `feature/paiement-par-article`. Jamais de `git add` de `.archify/`, `.idea/`, `.openidea/`, `skills/`. Aucune ligne d'attribution dans les messages de commit. Pas de push ni de fusion sans demande.

## Review Focus

1. Remise, puis ajout d'article après un premier paiement : aucun surpaiement, le dernier paiement solde à 0 centime.
2. Carte avec TPE et sélection invalide : refus **avant** tout débit.
3. Deux appareils paient le même article : le second est refusé sans reçu.
4. Annulation du reçu d'une personne après solde : ses articles redeviennent payables, la table est rouverte.
5. Facturation sur chambre du solde après des paiements par article : TVA par taux toujours exacte.

---

### Task 1: Calcul pur (.NET Domain)

**Files:**
- Create: `src/RestaurantPos.Domain/ValueObjects/LinePaymentMath.cs`
- Modify: `src/RestaurantPos.Domain/ValueObjects/ReceiptTaxCalculator.cs`
- Test: `tests/RestaurantPos.Domain.Tests/LinePaymentMathTests.cs`

**Interfaces — Produces:**
```csharp
public sealed record LineSelection(Guid OrderItemId, int Quantity, int SharedBy);
public sealed record LineAllocation(Guid OrderItemId, string ProductName, int Quantity, int SharedBy, decimal TaxRatePercent, long AmountCents, bool IsFoodVoucherEligible);
public static class LinePaymentMath
{
    public static IReadOnlyDictionary<Guid, long> LineNets(Order order);
    // null = sélection refusée
    public static IReadOnlyList<LineAllocation>? Quote(Order order, IReadOnlyDictionary<Guid, long> paidByLine, long fiscalDueCents, IReadOnlyList<LineSelection> selection);
}
// dans ReceiptTaxCalculator
public static ReceiptTax ComputeItemized(Order order, IReadOnlyList<LineAllocation> allocations);
public static ReceiptTax ComputeRemaining(Order order, long fiscalPaidCents, IReadOnlyDictionary<decimal, long> paidTtcByRate);
```

Règles : `LineNets` répartit chaque part de `CalculateTaxBreakdown` sur les lignes de son taux effectif avec `TaxAllocation.Allocate`, lignes triées par `Id` en texte majuscule (ordinal), pour départager les égalités pareil des deux côtés. `Quote` : valeur des unités = somme des `quantity` premières parts égales du net sur la quantité de la ligne (les premières portent le reste), plafonnée au reste de la ligne ; `quantity` = quantité de la ligne prend tout le reste ; montant = première part de la valeur divisée en `sharedBy`. Si la somme dépasse `fiscalDueCents`, retirer l'excédent des dernières allocations. Refus : sélection vide, ligne inconnue ou en double, bornes de `quantity` ou `sharedBy`, montant ≤ 0. Les deux calculs de TVA gardent tous les taux de la commande (0 si absent), dans l'ordre de la ventilation.

- [ ] **Step 1: Écrire les tests**
  - `Bouteille_a_trois` : ligne 2400, `sharedBy` 3 puis 2 puis 1 → 800, 800, 800.
  - `Reste_au_premier` : ligne 1000 → 334 (à 3), 333 (à 2), 333 (à 1).
  - `Unites` : quantité 2, net 1001, une unité → 501 ; puis une unité → 500.
  - `Remise_globale_pourcentage` : 1000 à 10 % et 1000 à 20 %, remise 10 % → nets 900 et 900.
  - `Remise_montant_un_centime` : 500 + 500, remise 0,01 → nets 500 et 499, somme 999.
  - `Offert_refuse`, `Sharedby_13_refuse`, `Quantite_trop_grande_refusee`, `Ligne_en_double_refusee` → `null`.
  - `Plafond_au_du` : net 500, `fiscalDueCents` 499 → 499.
  - `Tva_itemisee` : seule la ligne à 10 % choisie → TVA à 20 % = 0, TTC = montant, TTC − HT = Σ TVA.
  - `Tva_du_reste_solde_par_taux` : après un reçu par article, `ComputeRemaining` sur tout le reste → TTC par taux des deux reçus = ventilation de la commande.
  - `Ajout_apres_paiement` (Review Focus 1) : payer A avec remise 10 %, ajouter B, payer tout le reste → somme des reçus = TTC.
- [ ] **Step 2:** `dotnet test tests/RestaurantPos.Domain.Tests --filter LinePaymentMath` → échec de compilation.
- [ ] **Step 3:** Implémenter les signatures ci-dessus.
- [ ] **Step 4:** `dotnet test tests/RestaurantPos.Domain.Tests` → vert.
- [ ] **Step 5:** Commit `feat(domain): calcul du paiement par article`.

### Task 2: Persistance

**Files:**
- Create: `src/RestaurantPos.Domain/Entities/ReceiptLineAllocation.cs`
- Modify: `AppDbContext.cs`, `FiscalImmutabilityInterceptor.cs`, `src/RestaurantPos.Api/Program.cs` (après le dernier `ApplySchema`)
- Test: `tests/RestaurantPos.Infrastructure.Tests/ReceiptLineAllocationTests.cs`

**Interfaces — Produces:** entité `ReceiptLineAllocation { Guid Id; Guid ReceiptId; Guid OrderId; Guid OrderItemId; string ProductName; int Quantity; int SharedBy; decimal TaxRatePercent; Money Amount; }`, `DbSet ReceiptLineAllocations`, table du même nom avec index sur `OrderId`.

- [ ] **Step 1:** Tests : modifier puis supprimer une allocation lève `InvalidOperationException` contenant `NF525 INV-3` ; une base SQLite créée sans la table la reçoit au démarrage (patron des tests de schéma existants).
- [ ] **Step 2:** `dotnet test tests/RestaurantPos.Infrastructure.Tests --filter ReceiptLineAllocation` → échec.
- [ ] **Step 3:** Implémenter ; montant en centimes, comme `PaymentTender.Amount`.
- [ ] **Step 4:** Tests verts.
- [ ] **Step 5:** Commit `feat(db): table ReceiptLineAllocations`.

### Task 3: Encaissement et API

**Files:**
- Modify: `ICheckoutPaymentService.cs`, `CheckoutPaymentService.cs`, `PaymentSettlementRules.cs`, `CheckoutEndpoints.cs`, `Program.cs` (records de requête), `ITableManagementService.cs`, `TableManagementService.cs`, `MealVoucherPolicyService.cs` et son interface, `SharedResource{,.fr,.ar}.resx`
- Test: `tests/RestaurantPos.Api.Tests/LinePaymentApiTests.cs`

**Interfaces — Consumes:** tâches 1 et 2.
**Produces:**
```csharp
Task<CheckoutResult> ProcessPaymentTendersAsync(Guid orderId, string terminalId, IReadOnlyList<PaymentTenderRequest> tenders,
    CancellationToken cancellationToken = default, IReadOnlyList<LineSelection>? lines = null);
// CheckoutResult gagne : string? ErrorKey = null
public static Task<IReadOnlyDictionary<Guid, long>> PaymentSettlementRules.PaidByLineAsync(AppDbContext db, Guid orderId, CancellationToken ct = default);
public static Task<bool> PaymentSettlementRules.HasItemizedReceiptAsync(AppDbContext db, Guid orderId, CancellationToken ct = default);
```
- `POST /api/checkout/lines-quote` `{orderId, lines:[{orderItemId, quantity, sharedBy}]}` → `{amount, foodVoucherEligibleAmount, vat:[{rate, amount}], lines:[{orderItemId, amount}]}`.
- `PaymentSettlementRequest` gagne `List<LineSelection>? Lines = null`.
- `ActiveOrderLineDto` gagne `decimal NetAmount = 0, decimal PaidAmount = 0`.
- Clés d'erreur : `errors.lines_unavailable`, `errors.lines_amount_mismatch`, `errors.lines_after_plain_payment`.

Règles : seuls comptent les reçus actifs. Paiement par article refusé s'il existe un reçu actif sans allocation. Somme des règlements = montant du devis, plus le pourboire (nouveau ou déjà dû) ; pourboire seulement si le devis solde le reste fiscal. Sur une commande ayant un reçu par article actif, tout reçu **sans** `lines` utilise `ComputeRemaining` (TTC payé par taux = TVA + HT des reçus actifs) ; les autres commandes gardent `Compute`. Le devis et les refus ont lieu dans l'endpoint **avant** l'appel au TPE, puis sont recalculés dans la transaction. Avec `lines`, aucune commande n'est créée à la volée. Titre-restaurant : plafond sur la part éligible du devis. Allocations insérées dans la transaction du reçu.

- [ ] **Step 1:** Tests d'API (patron `PaymentGuardApiTests`) :
  - trois personnes sur une bouteille : trois reçus de 800, table libérée au troisième, la commande active montre `paidAmount` 8 puis 16 ;
  - TVA mixte 10 % / 20 % : le reçu du plat n'a que du 10 % ; les chaînes se vérifient (comme `ChainVerificationApiTests`) ;
  - montant faux → 400 `errors.lines_amount_mismatch`, aucun reçu ;
  - ligne déjà soldée → 400 `errors.lines_unavailable`, aucun reçu (Review Focus 3) ;
  - sélection invalide par carte avec TPE factice : aucune demande envoyée au TPE (Review Focus 2, patron `CardTerminalPaymentTests`) ;
  - paiement simple partiel puis `lines` → `errors.lines_after_plain_payment` ;
  - article puis solde simple, et article puis `POST /api/hotel/room-charge` : Σ TTC par taux = ventilation (Review Focus 5) ; si la chambre n'utilise pas `ProcessPaymentTendersAsync`, y appliquer `ComputeRemaining` ;
  - pourboire sur devis partiel → 400 `errors.tip_only_on_final_payment` ; sur le dernier → accepté ;
  - annulation du reçu de la personne 1 après solde : table rouverte, `paidAmount` revient à 0 sur ses lignes (Review Focus 4) ;
  - même `Idempotency-Key` rejouée → un seul reçu ;
  - titre-restaurant au-dessus de la part éligible → refus.
- [ ] **Step 2:** `dotnet test tests/RestaurantPos.Api.Tests --filter LinePayment` → échec.
- [ ] **Step 3:** Implémenter.
- [ ] **Step 4:** `dotnet test RestaurantPos.slnx` → vert, fixtures fiscales inchangées (`git status`).
- [ ] **Step 5:** Commit `feat(api): paiement par article`.

### Task 4: Verrous après un paiement par article

**Files:** Modify `OrderDiscountService.cs`, `TableManagementService.cs` (`MergeTablesAsync`), `HospitalityEndpoints.cs`, `.resx` ; Test `tests/RestaurantPos.Api.Tests/LinePaymentLockTests.cs`

**Produces:** clé `errors.itemized_order_locked`, rendue par les routes remise, offert et fusion en 409 `{success:false, message}`.

- [ ] **Step 1:** Tests : remise globale, offert, fusion (commande source **ou** cible avec un reçu par article) → 409, rien modifié ; déplacement vers une table libre → 200 ; ajout d'article → 200 ; après annulation du reçu, remise de nouveau permise.
- [ ] **Step 2:** `dotnet test tests/RestaurantPos.Api.Tests --filter LinePaymentLock` → échec.
- [ ] **Step 3:** Garde avec `HasItemizedReceiptAsync` dans la transaction ; la fusion vers une table libre reste un transfert.
- [ ] **Step 4:** `dotnet test RestaurantPos.slnx` vert.
- [ ] **Step 5:** Commit `feat(api): verrous après paiement par article`.

### Task 5: Impression

**Files:** Modify `TicketDocumentBuilder.cs`, `PrintDispatcher.cs`, `CheckoutEndpoints.cs`, `.resx` ; Test `tests/RestaurantPos.Api.Tests/LinePaymentPrintTests.cs`

**Produces:** `TicketDocumentBuilder.Receipt(..., int? duplicateNumber = null, IReadOnlyList<ReceiptLineAllocation>? allocations = null)` ; clé `receipt.partial_title`.

Avec allocations : titre « paiement partiel » et une ligne par allocation à la place des articles : `"{q}x {nom}"` si `sharedBy` = 1, `"1/{n} {nom}"` si partagé avec `q` = 1, sinon `"{q}x 1/{n} {nom}"`. Sans allocations : document identique à aujourd'hui. L'endpoint imprime si demandé et (solde nul **ou** `lines` présent).

- [ ] **Step 1:** Tests : reçu partiel imprimé avec reste dû > 0, contient `1/3 ` et 8,00, pas les autres articles ; duplicata identique plus « DUPLICATA n°1 ».
- [ ] **Step 2:** `dotnet test tests/RestaurantPos.Api.Tests --filter LinePaymentPrint` → échec.
- [ ] **Step 3:** Implémenter ; `QueueTableReceiptAsync` et `QueueReceiptReprintAsync` chargent les allocations du reçu.
- [ ] **Step 4:** Ajouter un cas « reçu par article » à `ticket_document_reference.json` (`WRITE_TICKET_FIXTURE=1`), les cas existants inchangés ; `dotnet test RestaurantPos.slnx` vert.
- [ ] **Step 5:** Commit `feat(print): reçu par article`.

### Task 6: Calcul Swift et fixture de parité

**Files:** Create `ios/Packages/PosKit/Sources/PosKit/Core/LinePaymentMath.swift`, `tests/RestaurantPos.Infrastructure.Tests/LinePaymentReferenceFixtureTests.cs`, `ios/Packages/PosKit/Tests/PosKitTests/Fixtures/line_payment_reference.json`, `Tests/PosKitTests/LinePaymentMathTests.swift` ; Modify `Local/FiscalReceiptMath.swift`

**Produces:**
```swift
public struct LineSelection: Codable, Hashable, Sendable { public var orderItemId: UUID; public var quantity: Int; public var sharedBy: Int }
public struct LineAllocation: Hashable, Sendable {
    public let orderItemId: UUID; public let productName: String; public let quantity: Int; public let sharedBy: Int
    public let taxRatePercent: Decimal; public let amount: Money; public let isFoodVoucherEligible: Bool
}
public enum LinePaymentMath {
    public static func lineNets(lines: [CartLine], destination: OrderDestination, discount: OrderDiscount?) -> [UUID: Money]
    public static func quote(lines: [CartLine], destination: OrderDestination, discount: OrderDiscount?,
                             paidByLine: [UUID: Money], fiscalDue: Money, selection: [LineSelection]) -> [LineAllocation]?
}
// FiscalReceiptMath
static func itemizedAmounts(order: ActiveOrder, allocations: [LineAllocation]) -> FiscalReceiptAmounts
static func remainingAmounts(order: ActiveOrder, totalPaidCents: Int, tipCents: Int, priorFiscalTtcCents: Int, paidTtcByRate: [Decimal: Int]) -> FiscalReceiptAmounts
```
Les identifiants sont ceux des lignes serveur (`serverLineId`) ; le type de remise est celui qu'attend `OrderMath.totals` (reprendre son nom exact).

- [ ] **Step 1:** Test .NET qui écrit la fixture avec `WRITE_LINE_PAYMENT_FIXTURE=1` (sinon compare) : les cas de la tâche 1, entrées et sorties (nets, allocations, JSON de TVA et de HT). Test Swift `reproduitLaReferenceDotNet` qui rejoue chaque cas à l'identique.
- [ ] **Step 2:** `swift test --package-path ios/Packages/PosKit --filter LinePayment` → échec.
- [ ] **Step 3:** Implémenter.
- [ ] **Step 4:** Même commande → vert.
- [ ] **Step 5:** Commit `feat(ios): calcul du paiement par article`.

### Task 7: Mode autonome

**Files:** Create `Local/LocalSchemaV18.swift`, `Local/LocalPosAPI+LinePayments.swift` ; Modify `LocalMigrator.swift`, `LocalPaymentRepository.swift`, `LocalPosAPI+Payments.swift`, `LocalPosAPI+Discounts.swift`, la fusion de tables et la facturation chambre locales, `LocalPosAPI+PrintDispatch.swift`, `Printing/TicketBuilder.swift`, `Networking/PosAPI.swift`, `Models/OrderModels.swift`, `Core/OrderMath.swift` ; Test `Tests/PosKitTests/Local/LocalLinePaymentTests.swift`

**Produces:**
```swift
// PosAPI ; extension par défaut levant APIError.notFound, remplacée par HTTP et InMemory à la tâche 8
func quoteLines(orderId: UUID, lines: [LineSelection]) async throws -> LineQuote
public struct LineQuote: Codable, Hashable, Sendable { amount: Money; foodVoucherEligibleAmount: Money; vat: [{rate, amount}]; lines: [{orderItemId, amount}] }
// PaymentRequest : var lines: [LineSelection]?   (omis du JSON si nil)
// ligne de commande serveur et CartLine : netAmount: Money?, paidAmount: Money?
```

Mêmes règles, mêmes messages que les `.resx` français. V18 : table aux colonnes de la tâche 2 et triggers `TR_ReceiptLineAllocations_NoUpdate` / `_NoDelete`. La garde locale « partiellement réglée » sur remise et offert reste telle quelle (plus stricte).

- [ ] **Step 1:** Porter les tests pertinents des tâches 3 à 5 (bouteille à trois, TVA mixte + chaîne vérifiée, refus, annulation, verrou de fusion, solde simple après article, impression) ; plus : base V17 migrée en V18 sans perte, `UPDATE` sur une allocation refusé.
- [ ] **Step 2:** `swift test --package-path ios/Packages/PosKit --filter LocalLinePayment` → échec.
- [ ] **Step 3:** Implémenter.
- [ ] **Step 4:** `swift test --package-path ios/Packages/PosKit` vert.
- [ ] **Step 5:** Commit `feat(ios): paiement par article en mode autonome`.

### Task 8: Réseau, mode test et store

**Files:** Modify `Networking/HTTPPosAPI.swift`, `Testing/InMemoryPosAPI*.swift`, `Stores/TicketStore.swift`, fixtures de commande active ; Test `Tests/PosKitTests/LinePaymentStoreTests.swift`

**Produces:**
```swift
// TicketStore
func prepareLinePayment() async -> Bool                      // envoie les brouillons, recharge net et payé
func quote(_ selection: [LineSelection]) async -> LineQuote?
func payLines(_ selection: [LineSelection], method: PaymentMethod, amount: Money, tendered: Money, printReceipt: Bool, tip: Money) async -> CheckoutOutcome?
```

- [ ] **Step 1:** Tests : route `POST checkout/lines-quote` et champ `lines` encodés (patron `StubURLProtocol`) ; avec `InMemoryPosAPI`, deux paiements soldent la table ; même clé d'idempotence réutilisée après un échec réseau ; recapturer sur l'API la fixture de commande active avec `netAmount` / `paidAmount`.
- [ ] **Step 2:** `swift test --package-path ios/Packages/PosKit --filter LinePaymentStore` → échec.
- [ ] **Step 3:** Implémenter.
- [ ] **Step 4:** PosKit vert ; `POS_API_URL=http://localhost:5080 ./scripts/test.sh contract` vert.
- [ ] **Step 5:** Commit `feat(ios): paiement par article côté store`.

### Task 9: Écran iPad

**Files:** Create `ios/RestaurantPOS/Features/Payment/LineSplitSection.swift` ; Modify `PaymentSheet.swift`, `Localizable.xcstrings` ; Test `ios/RestaurantPOSUITests/LinePaymentUITests.swift`

Troisième choix « Par article » (table seulement). Identifiants : `payment.mode`, `bylines.line.<nom>`, `bylines.units.<nom>.plus|minus`, `bylines.shared.<nom>.plus|minus`, `bylines.total`. Après encaissement : sélection vidée, `sharedBy` proposé = précédent − 1 (minimum 1). Chambre et pourboire partiel masqués. Feuille élargie (`.presentationSizing(.page)` à partir d'iOS 18, `frame(minWidth:)` avant) : titre et choix non tronqués. Libellés FR/EN/AR, VoiceOver.

- [ ] **Step 1:** Tests UI : T6, Entrecôte + Tiramisu, « Par article », cocher le Tiramisu à 2 → `bylines.total` contient `3,75`, valider, ligne à moitié payée ; payer le reste → table « Libre ». Même parcours avec `launchStandalone()`.
- [ ] **Step 2:** `./scripts/test.sh ui` limité à `LinePaymentUITests` → échec.
- [ ] **Step 3:** Implémenter dans une vue séparée.
- [ ] **Step 4:** `./scripts/test.sh ui` vert ; captures en paysage, portrait et arabe.
- [ ] **Step 5:** Commit `feat(ios): écran de paiement par article`.

### Task 10: Web

**Files:** Modify `wwwroot/index.html` (modale de partage), `app.js`, `i18n.js`, le CSS de la modale ; Test `tests/RestaurantPos.Web.E2ETests/tests/line-payment.spec.ts`

Bouton `btnSplitByItem` dans `splitBillModal`, nouvelle modale `itemSplitModal` ; montant toujours issu de `lines-quote` ; `lines` ajouté à la charge de `/api/checkout/pay` (donc à la clé d'idempotence). Comme sur iPad : ligne payée grisée, ligne entamée avec son reste, sélection vidée après encaissement et `sharedBy` proposé = précédent − 1 (minimum 1). Noms d'articles échappés. Remise, offert et fusion : afficher le message 409 du serveur.

- [ ] **Step 1:** Spec Playwright : bouteille à trois ; deux personnes aux TVA différentes ; article payé grisé après rechargement de page ; nom d'article contenant `<img onerror>` affiché en texte ; portrait et paysage.
- [ ] **Step 2:** API lancée, `POS_WEB_URL=http://localhost:5080 npx playwright test tests/line-payment.spec.ts` → échec.
- [ ] **Step 3:** Implémenter.
- [ ] **Step 4:** `npm test` vert.
- [ ] **Step 5:** Commit `feat(web): paiement par article`.

### Task 11: Documentation et vérification finale

**Files:** Modify `docs/fiscal.md`, `docs/parite-dotnet-swift.md`, `docs/impression.md`, `CLAUDE.md` (V18, fixture `line_payment_reference.json`), fichier de suivi.

- [ ] **Step 1:** Documenter règles, table, fixture, et la réserve de conformité (détail des articles hors signature, archives et FEC : à valider avant usage réel).
- [ ] **Step 2:** `dotnet test RestaurantPos.slnx`, `swift test --package-path ios/Packages/PosKit`, `./scripts/test.sh ui`, `./scripts/test.sh contract`, `npm test` : tout vert, nombres reportés dans le suivi.
- [ ] **Step 3:** Commit `docs: paiement par article`.
