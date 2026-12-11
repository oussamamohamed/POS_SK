# Lignes figées et signées dans chaque reçu : plan d'implémentation

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** chaque reçu garde ses lignes et son en-tête, signés ; toute altération de ces données ou des cumuls d'un Z est détectée.

**Architecture:** le calcul des lignes vit dans `Domain` (C#) et `Local/` (Swift), vérifié par une fixture commune. Le reçu porte `Lines`, `ContextJson` et `HashVersion = 2` ; la signature version 2 est une suite de champs préfixés par leur longueur. Les anciens reçus restent en version 1.

**Tech Stack:** .NET 10, EF Core + SQLite (`ApplySchema`), Swift 6 / PosKit (SQLite), JS sans framework.

**Spec:** [docs/superpowers/specs/2026-12-05-recus-lignes-signees-design.md](../specs/2026-12-05-recus-lignes-signees-design.md)

## Global Constraints

- Montants en centimes entiers. Répartitions par `TaxAllocation.Allocate` / `OrderMath.allocate` (plus fort reste, ex æquo départagés par l'ordre).
- `TreatWarningsAsErrors` : zéro avertissement.
- Aucun script de migration publié n'est modifié ; l'iPad ajoute la migration V18.
- Version 1 inchangée : formule, vérification et impression des anciens reçus.
- Signature version 2 : chaque champ `<octets UTF-8>:<valeur>` concaténé ; SHA-256 hexadécimal majuscule ; identifiants minuscules format `D` ; décimaux invariants sans zéros inutiles (`10`, `5.5`) ; booléens `0`/`1` ; dates `O` ; champ absent = `0:`.
- Messages FR/EN/AR.
- Fixtures partagées : variables `WRITE_FISCAL_FIXTURE`, `WRITE_PERIOD_FIXTURE`, `WRITE_ARCHIVE_FIXTURE`, `WRITE_FEC_FIXTURE`, `WRITE_TICKET_FIXTURE`, `WRITE_REPORT_PRINT_FIXTURE` (`=1`). Les tests PosKit liés à une fixture régénérée sont rouges entre la tâche serveur et la tâche iPad jumelle (3→4, 7→8, 9→10) ; nulle part ailleurs.
- Après chaque tâche : `dotnet test RestaurantPos.slnx`, `cd ios/Packages/PosKit && swift test`, mise à jour de `docs/plans/archive/2026-12-05-recus-lignes-signees-progress.md` (statut, compteurs, remarques ouvertes).
- Aucune ligne d'attribution dans les commits. Ne jamais ajouter `.archify/`, `.idea/`, `.openidea/`, `skills/`.
- Avant la tâche 1 : les modifications en attente sur `main` sont commitées avec l'accord de l'utilisateur, puis branche `feature/recus-signes`.

## Review Focus

- Comptoir avec reçu existant et destination différente : refus **avant** tout débit TPE (tâche 5).
- Commande portant un reçu version 1, payée après mise à jour : paiement accepté, chaîne mixte valide (tâche 3, et tâche 4 sur l'iPad).
- Nom de produit contenant `:`, `|`, retour à la ligne, accents, arabe, emoji : mêmes octets signés en C# et en Swift (tâche 2).
- Deux reçus partiels, annulation du premier, nouveau paiement : couverture de chaque ligne de nouveau exacte (tâche 3).
- Pourboire sur le paiement qui solde : les lignes couvrent le TTC fiscal, jamais le pourboire (tâche 3).

---

### Task 1: Calcul des lignes d'un reçu (C# et Swift)

**Files:**
- Modify: `src/RestaurantPos.Domain/ValueObjects/ReceiptTaxCalculator.cs`
- Modify: `ios/Packages/PosKit/Sources/PosKit/Local/FiscalReceiptMath.swift`
- Test: `tests/RestaurantPos.Domain.Tests/ReceiptTaxCalculatorTests.cs`
- Create: `tests/RestaurantPos.Infrastructure.Tests/ReceiptV2ReferenceFixtureTests.cs` (variable `WRITE_RECEIPT_V2_FIXTURE`, modèle : `FiscalReferenceFixtureTests`), `ios/Packages/PosKit/Tests/PosKitTests/Fixtures/receipt_v2_reference.json`, `ios/Packages/PosKit/Tests/PosKitTests/Local/ReceiptV2ReferenceTests.swift`

**Interfaces:**
- Produces:
  - `record ReceiptLineDraft(int LineNumber, Guid OrderItemId, string Label, string Details, int Quantity, long UnitPriceCents, decimal DiscountPercent, bool IsComp, decimal TaxRatePercent, long LineTtcCents, long LineHtCents, long CoveredTtcCents, long CoveredHtCents)`
  - `ReceiptTax` gagne `IReadOnlyList<ReceiptLineDraft> Lines`
  - `ReceiptTaxCalculator.Compute(Order order, long fiscalPaidCents, IReadOnlyDictionary<Guid, long>? coveredByItem = null)`
  - Swift : `struct ReceiptLineAmounts` (mêmes champs), `FiscalReceiptAmounts.lines`, `amounts(order:totalPaidCents:tipCents:priorFiscalTtcCents:coveredByItem: [UUID: Int] = [:])`

Algorithme :
1. Lignes triées par `OrderedAtUtc` puis `Id` (Swift : ordre de saisie de la commande), numérotées à partir de 1.
2. Pour chaque taux effectif, la part TTC du taux (`CalculateTaxBreakdown`) répartie sur ses lignes au prorata de `CalculateTotalTtc()` → `LineTtcCents`. `LineHtCents = TaxBreakdownItem.Calculate(taux, LineTtcCents).TaxableBaseCents`.
3. `restes = max(0, LineTtcCents − couvert)` ; `CoveredTtcCents = Allocate(payé, restes)`, toutes lignes ensemble.
4. TTC par taux = Σ couverts ; TVA et HT du taux par `TaxBreakdownItem.Calculate` ; HT du taux réparti sur ses lignes au prorata des couverts → `CoveredHtCents`.
5. `VatByRate` / `HtByRate` gardent tous les taux de la commande, y compris à 0.

`UnitPriceCents = UnitPrice + ModifiersPriceExtra`. `Details = string.Join(", ", SelectedModifiers)`.

- [ ] **Step 1: Tests qui échouent** (C#)

```csharp
[Fact] public void Partial_CoversEachLineProRata()
// lignes 2400 et 600 à 10 %, payé 1500
// CoveredTtc = [1200, 300] ; CoveredHt = [1091, 273] ; TtcCents = 1500 ; HtCents = 1364
[Fact] public void ThreeEqualParts_CoverEveryLineExactly()
// mêmes lignes, 3 fois 1000 en cumulant coveredByItem → chaque reçu [800, 200], cumul [2400, 600]
[Fact] public void TwoRates_GlobalDiscount_Partial()
// 2000 à 10 %, 1000 à 5,5 %, remise 10 % : LineTtc = [1800, 900] ; payé 1000 → Covered = [667, 333], HtCents = 922
[Fact] public void CompLine_IsListedWithZero()
// ligne IsComp : présente, LineTtc = 0, CoveredTtc = 0
[Fact] public void FullPayment_MatchesOrderBreakdown()
// VatByRate identique à order.CalculateTaxBreakdown()
```

- [ ] **Step 2:** `dotnet test tests/RestaurantPos.Domain.Tests` → échec de compilation sur `Lines`.
- [ ] **Step 3:** implémenter l'algorithme en C#. Ajuster les attentes existantes de `ReceiptTaxCalculatorTests` seulement si l'écart est d'un centime et dû à la répartition par ligne ; le noter dans le suivi.
- [ ] **Step 4:** fixture : scénarios ci-dessus plus une suite de trois paiements inégaux ; la générer (`WRITE_RECEIPT_V2_FIXTURE=1`), écrire `ReceiptV2ReferenceTests.swift` (mêmes lignes → mêmes champs, `taxBreakdownJson`, `htBreakdownJson`).
- [ ] **Step 5:** implémenter côté Swift ; les deux suites au vert. Si une fixture fiscale existante change dès cette tâche (ventilation d'un reçu partiel), la régénérer ici et le noter.
- [ ] **Step 6: Commit** `feat(fiscal): répartition d'un reçu sur les lignes de la commande`

---

### Task 2: Signature version 2 (C# et Swift)

**Files:**
- Modify: `src/RestaurantPos.Domain/Entities/FiscalReceipt.cs`
- Modify: `src/RestaurantPos.Infrastructure/Services/FiscalHashing.cs`
- Modify: `ios/Packages/PosKit/Sources/PosKit/Local/FiscalHashing.swift`
- Test: `tests/RestaurantPos.Infrastructure.Tests/FiscalHashingTests.cs`, les fichiers de fixture de la tâche 1

**Interfaces:**
- Produces:
  - `FiscalReceipt` : après `Tenders`, dans cet ordre, `int HashVersion { get; set; } = 1`, `string? ContextJson`, `List<FiscalReceiptLine> Lines { get; init; } = []`
  - `class FiscalReceiptLine { Guid Id; Guid ReceiptId; int LineNumber; Guid OrderItemId; string Label; string Details; int Quantity; long UnitPriceCents; decimal DiscountPercent; bool IsComp; decimal TaxRatePercent; long LineTtcCents; long LineHtCents; long CoveredTtcCents; long CoveredHtCents; }`
  - `DailyFiscalClosure` : `int HashVersion = 1` en dernière propriété
  - `record ReceiptContext(string TableNumber, int Destination, string OperatorName, string CompanyName, string AddressLines, string Siret, string VatNumber, string SoftwareVersion, string CertificateNumber)` + `string ToJson()` (camelCase, ordre de déclaration) ; Swift : `ReceiptContext.json` via `FiscalJSON.object`/`string`
  - `FiscalHashing.ReceiptCanonicalV2(FiscalReceipt)`, `ReceiptHash(FiscalReceipt)` (choisit selon `HashVersion`), `ClosureCanonicalV2(DailyFiscalClosure)`, `ClosureHash(DailyFiscalClosure)` ; Swift équivalents

Ordre des champs, reçu : `2`, précédent, terminal, séquence, numéro, `OrderId`, `VoidedReceiptId`, TTC, HT, date, `TaxBreakdownJson`, `HtBreakdownJson`, `ContextJson`, nombre de règlements, puis par règlement (mode entier, montant, remis, rendu ; triés sur ces quatre valeurs), nombre de lignes, puis par ligne triée par `LineNumber` : `LineNumber`, `OrderItemId`, `Label`, `Details`, `Quantity`, `UnitPriceCents`, `DiscountPercent`, `IsComp`, `TaxRatePercent`, `LineTtcCents`, `LineHtCents`, `CoveredTtcCents`, `CoveredHtCents`.

Z : `2`, précédent, terminal, `ClosureSequence`, début, fin, TTC, HT, `PerpetualGrandTotalCents`, `TaxesSummaryJson`, `TenderTotalsJson`, `SealedByUserId`, `SealedByUserName`.

- [ ] **Step 1: Tests qui échouent**

```csharp
[Fact] public void Canonical_PrefixesUtf8ByteLength()
// reçu minimal, terminal "T01" : la chaîne commence par "1:2" et contient "3:T01" ; un label "é:|\n" est encodé "5:é:|\n"
[Fact] public void ReceiptHash_Version1_Unchanged()
// HashVersion = 1 : égal à FiscalHashing.ComputeReceiptHash(...)
[Theory] public void EveryField_ChangesHash(...)
// modifier un à un : règlement (mode, montant), ligne (libellé, quantité, couvert), HT, numéro, OrderId, ContextJson
[Fact] public void ClosureHash_CoversPerpetualTotalAndTenders()
```

- [ ] **Step 2:** `dotnet test tests/RestaurantPos.Infrastructure.Tests --filter FiscalHashing` → échec.
- [ ] **Step 3:** implémenter en C#.
- [ ] **Step 4:** ajouter à la fixture v2 un reçu (libellés `A:B|C`, `Crème brûlée\nsans sucre`, `قهوة 🍕`), son `ContextJson`, sa chaîne canonique et son hash, et un Z ; test Swift d'égalité chaîne et hash.
- [ ] **Step 5:** implémenter en Swift ; suites vertes. Les nouvelles propriétés ne sont pas encore persistées : les marquer ignorées par EF jusqu'à la tâche 3.
- [ ] **Step 6: Commit** `feat(fiscal): signature version 2 des reçus et des clôtures Z`

---

### Task 3: Serveur — écrire et vérifier les reçus version 2

**Files:**
- Modify: `src/RestaurantPos.Infrastructure/Persistence/AppDbContext.cs`, `FiscalImmutabilityInterceptor.cs`
- Modify: `src/RestaurantPos.Api/Program.cs` (`ApplySchema`)
- Modify: `src/RestaurantPos.Infrastructure/Services/CheckoutPaymentService.cs`, `NF525FiscalAuditService.cs`, `FiscalChainVerificationService.cs`
- Create: `src/RestaurantPos.Infrastructure/Services/ReceiptContextBuilder.cs`
- Test: `CheckoutPaymentServiceTests.cs`, `ChainVerificationTests.cs`, `FiscalImmutabilityInterceptorTests.cs`, `FiscalScenarios.cs`

**Interfaces:**
- Consumes: tâches 1 et 2.
- Produces: `ReceiptContextBuilder.BuildAsync(AppDbContext db, Order order, CancellationToken ct) : Task<ReceiptContext>` (réglages bruts, nom de l'opérateur de `order.OperatorId` ou `""`) ; rupture `version_downgrade`.

Règles : `coveredByItem` = Σ `CoveredTtcCents` des lignes des reçus de `PaymentSettlementRules.ActiveReceiptsAsync`. Annulation : lignes copiées avec `Quantity`, `LineTtcCents`, `LineHtCents`, `CoveredTtcCents`, `CoveredHtCents` opposés, nouvel `Id` ; `ContextJson` copié, ou construit si l'original est en version 1 (alors sans lignes). Numéro, séquence et chaîne inchangés. Z créé en version 2. `VerifyReceiptsChain`, `VerifyZClosuresChain` et `ValidateAuditChainIntegrityAsync` chargent `Tenders` et `Lines`, utilisent `ReceiptHash` / `ClosureHash`.

Schéma : table `FiscalReceiptLines` (colonnes de la tâche 2, FK `ReceiptId`, index sur `ReceiptId`) ; `FiscalReceipts.HashVersion INTEGER NOT NULL DEFAULT 1`, `FiscalReceipts.ContextJson TEXT NULL` ; `DailyFiscalClosures.HashVersion INTEGER NOT NULL DEFAULT 1`.

- [ ] **Step 1: Tests qui échouent**

```csharp
Pay_WritesVersion2ReceiptWithLines        // 2400 + 600, paiement 1500 : 2 lignes, couverts 1200/300, contexte non vide
Pay_ThenVoid_ThenPay_RestoresCoverage     // 2 x 1000 sur 3000, annuler le 1er, solder : Σ couverts actifs = [2400, 600]
Pay_WithTip_LinesExcludeTip               // dû 3000 + pourboire 200, règlement 3200 : Σ couverts = 3000
Void_CopiesLinesNegated
Pay_OrderWithVersion1Receipt_Succeeds     // reçu v1 inséré avec ComputeReceiptHash, puis paiement : chaîne valide
Verify_Version1AfterVersion2_Breaks       // kind == "version_downgrade"
Verify_TamperedLine_Tender_Ht_Number_Context_Breaks     // un cas chacun, kind == "signature_mismatch"
Verify_TamperedClosurePerpetualOrTenders_Breaks
Interceptor_RejectsLineUpdateAndDelete
```

L'altération réutilise le mécanisme de `VerifyChainsAsync_ReceiptSignatureTampered_DetectsBreak`.

- [ ] **Step 2:** lancer ces tests → échec.
- [ ] **Step 3:** schéma, entités, intercepteur.
- [ ] **Step 4:** écriture (paiement, annulation, Z) puis vérification.
- [ ] **Step 5:** régénérer `fiscal_reference.json`, `period_closure_reference.json`, `fec_reference.json`, `archive_reference.json` ; relire le diff : seuls les reçus partiels changent de ventilation, d'au plus un centime. `dotnet test` vert.
- [ ] **Step 6:** vérifier sur une base SQLite neuve qu'`ApplySchema` ne journalise aucun échec, puis sur une base créée par `main` que `POST /api/fiscal/verify` reste valide après démarrage et un paiement.
- [ ] **Step 7: Commit** `feat(fiscal): reçus avec lignes figées, signés et vérifiés`

---

### Task 4: iPad — migration V18, reçus et vérification

**Files:**
- Create: `ios/Packages/PosKit/Sources/PosKit/Local/LocalSchemaV18.swift`
- Modify: `Local/LocalMigrator.swift`, `LocalFiscalRepository.swift`, `LocalFiscalRepository+PeriodChains.swift`, `LocalPosAPI+Payments.swift`, `LocalPosAPI+CounterCheckout.swift`
- Test: `LocalFiscalSchemaTests.swift`, `LocalFiscalPaymentTests.swift`, `LocalChainVerificationTests.swift`

**Interfaces:**
- Consumes: `ReceiptLineAmounts`, `ReceiptContext`, hash version 2.
- Produces: `LocalFiscalRepository.coveredByItem(orderId:) -> [UUID: Int]`, `lines(receiptId:)`, `hasActiveReceipt(orderId:) -> Bool` ; `appendReceipt(…, context: ReceiptContext, …)`.

V18 : mêmes colonnes que la tâche 3, plus triggers `TR_FiscalReceiptLines_NoUpdate` / `NoDelete` (`RAISE(ABORT, …)`, comme ceux de `PaymentTenders`). Dates signées passées par `FiscalHashing.roundedToMilliseconds`, y compris le début de période du Z.

- [ ] **Step 1:** transposer en Swift les neuf tests de la tâche 3 (triggers à la place de l'intercepteur ; pour altérer, procéder comme les tests de vérification existants), plus la migration d'une base V17 contenant un reçu.
- [ ] **Step 2:** `swift test --filter Local` → échec.
- [ ] **Step 3:** migration, écriture, vérification.
- [ ] **Step 4:** `swift test` entièrement vert, fixtures de la tâche 3 comprises.
- [ ] **Step 5: Commit** `feat(ios): reçus avec lignes figées en mode autonome (V18)`

---

### Task 5: Serveur et web — refus après encaissement

**Files:**
- Create: `src/RestaurantPos.Application/Common/Interfaces/OrderLockedByReceiptException.cs`
- Modify: `OrderDiscountService.cs`, `TableManagementService.cs` (`MergeTablesAsync`), `Api/Endpoints/HospitalityEndpoints.cs`, `CounterSaleEndpoints.cs`
- Modify: `Infrastructure/Localization/SharedResource{,.fr,.ar}.resx`, `Api/wwwroot/app.js`
- Test: `tests/RestaurantPos.Api.Tests/ReceiptLockTests.cs` (nouveau), `tests/RestaurantPos.Web.E2ETests/tests/receipt-lock.spec.ts` (nouveau)

**Interfaces:**
- Produces: `OrderLockedByReceiptException : InvalidOperationException` ; HTTP 409 `{ success: false, code: "order_locked_by_receipt", message }`.

Textes `errors.order_locked_by_receipt` :
- FR : « Un reçu existe déjà sur cette commande : fusion, remise, gratuité et changement sur place / à emporter sont impossibles. »
- EN : « A receipt already exists for this order: merging, discounts, comps and eat-in/takeaway changes are not allowed. »
- AR : « يوجد إيصال لهذا الطلب: لا يمكن دمج الطاولات أو تطبيق خصم أو تقديم مجاني أو تغيير نوع الطلب. »

Gardés si `ActiveReceiptsAsync` non vide : remise (pose et retrait), gratuité, fusion (commande source ou cible), `POST /api/orders/{id}/destination` et la destination de l'encaissement comptoir (seulement si elle diffère ; contrôle placé avant `cardTerminal.ChargeAsync`).

- [ ] **Step 1: Tests qui échouent** : `Merge_SourcePaid_409`, `Merge_TargetPaid_409`, `Discount_AfterPartial_409`, `RemoveDiscount_AfterPartial_409`, `Comp_AfterPartial_409`, `Destination_Changed_409`, `Destination_Same_200`, `CounterCheckout_DestinationChanged_409_TerminalNotCalled` (TPE espion : zéro appel), `AddItems_AfterPartial_200`, `TransferToFreeTable_AfterPartial_200`, `Discount_AfterVoidOfOnlyReceipt_200`. Chaque 409 vérifie aussi que la commande est inchangée.
- [ ] **Step 2:** échec constaté.
- [ ] **Step 3:** gardes dans les transactions des services ; les endpoints traduisent l'exception.
- [ ] **Step 4:** web : sur réponse non `ok` de remise, gratuité, retrait de remise, fusion et destination, afficher `data.message` par `showToast` (texte, jamais HTML). Test Playwright : remise après paiement partiel → message visible, total inchangé.
- [ ] **Step 5:** `dotnet test` et `npm test` verts.
- [ ] **Step 6: Commit** `feat: refuser fusion, remise et changement de destination après encaissement`

---

### Task 6: iPad — mêmes refus

**Files:**
- Modify: `Local/LocalOrderRepository+Payments.swift`, `LocalPosAPI+Discounts.swift`, `LocalPosAPI+Transfer.swift`, `LocalPosAPI+CounterCheckout.swift`, fichier portant le changement de destination
- Test: `LocalFiscalPaymentTests.swift` ; `InMemoryPosAPI` si un test de store en dépend

**Interfaces:**
- Produces: `APIError.localOrderLockedByReceipt` (409, texte FR ci-dessus), qui remplace `localOrderPartiallyPaid`.

- [ ] **Step 1:** transposer les tests de la tâche 5 (hors web) ; fusion : la cible payée est aussi refusée. En mode serveur, un test `HTTPPosAPI` vérifie que le message du 409 `order_locked_by_receipt` remonte à l'écran pour la remise et la fusion.
- [ ] **Step 2:** échec constaté.
- [ ] **Step 3:** remplacer `paidCents == 0` par `!hasActiveReceipt`, garder destination et fusion.
- [ ] **Step 4:** `swift test` vert ; vérifier au simulateur que l'app affiche le message.
- [ ] **Step 5: Commit** `feat(ios): refus après encaissement en mode autonome`

---

### Task 7: Serveur — tickets et duplicatas depuis les données figées

**Files:**
- Modify: `Infrastructure/Printing/TicketDocumentBuilder.cs`, `PrintDispatcher.cs` (les requêtes de reçu incluent `Lines`), `Infrastructure/Localization/SharedResource*.resx`
- Test: `TicketDocumentBuilderTests.cs`, `DuplicatePrintTests.cs`

**Interfaces:**
- Consumes: `Lines`, `ContextJson`.
- Produces: signatures publiques de `TicketDocumentBuilder` inchangées ; nouvelles clés `receipt.partial_payment`, `receipt.covered`.

Reçu version 2 avec lignes : en-tête (y compris version et certificat) et mode depuis `ContextJson` ; par `FiscalReceiptLine` : quantité, libellé, total `LineTtcCents`, puis les détails s'ils existent, puis « prix unitaire × quantité, taux » ; si Σ couverts < Σ totaux : mention `receipt.partial_payment` et ligne `receipt.covered` avec Σ couverts. `Order` et réglages ne servent plus qu'à la langue et au retrait comptoir. Version 1 : sortie identique à aujourd'hui. Mêmes valeurs de repli d'en-tête qu'aujourd'hui quand un champ figé est vide.

- [ ] **Step 1: Tests qui échouent** : `Duplicate_UnchangedAfterSettingsAndOrderEdits` (documents égaux hors bloc DUPLICATA), `Receipt_Partial_ShowsCoveredAmount`, `Receipt_Full_NoPartialMention`, `Receipt_Version1_Unchanged`, `Reprint_OrderMissing_StillListsLines`.
- [ ] **Step 2:** échec constaté.
- [ ] **Step 3:** implémenter.
- [ ] **Step 4:** régénérer `ticket_document_reference.json` (et `report_print_data_reference.json` si le test le demande) ; `dotnet test` vert.
- [ ] **Step 5: Commit** `feat(impression): ticket et duplicata depuis les données figées`

---

### Task 8: iPad — même impression

**Files:**
- Modify: `Sources/PosKit/Printing/TicketBuilder.swift`, `TicketInputs.swift`, `TicketTexts.swift`, `Local/LocalPosAPI+PrintDispatch.swift`
- Test: test de la fixture ticket, `LocalPrintDispatchTests.swift`

**Interfaces:**
- Produces: `TicketReceipt` gagne `hashVersion`, `context`, `lines`.

- [ ] **Step 1:** test de duplicata inchangé après modification des réglages ; la fixture régénérée est déjà rouge.
- [ ] **Step 2:** échec constaté.
- [ ] **Step 3:** transposer la tâche 7.
- [ ] **Step 4:** `swift test` vert ; aucun transport d'imprimante réel.
- [ ] **Step 5: Commit** `feat(ios): impression depuis les données figées`

---

### Task 9: Serveur — archives complètes et notice

**Files:**
- Modify: `Infrastructure/Services/FiscalArchiveService.cs`
- Create: `Infrastructure/Services/ArchiveNotice.cs` (constante `Text`, UTF-8 sans BOM, fins de ligne `\n`)
- Test: `FiscalArchiveServiceTests.cs`

`receipts.json` : requête avec `Lines` triées par `LineNumber`. ZIP : `LISEZMOI.txt` ajouté avant `manifest.json`, listé dans `files` avec son empreinte. La notice, en français, décrit chaque fichier et champ, les montants en centimes, les deux versions de signature (reçu et Z), les chaînes du journal, des périodes et des archives, et la méthode de vérification pas à pas.

- [ ] **Step 1: Tests qui échouent** : `Archive_ReceiptsContainLinesContextVersion`, `Archive_ContainsFrenchNoticeListedInManifest` (empreinte exacte), `Archive_AllowsRecomputingReceiptHash` (recalcul à partir du seul JSON de l'archive).
- [ ] **Step 2:** échec constaté.
- [ ] **Step 3:** implémenter.
- [ ] **Step 4:** régénérer `archive_reference.json` ; `dotnet test` vert.
- [ ] **Step 5: Commit** `feat(fiscal): lignes et notice dans les archives`

---

### Task 10: iPad — mêmes archives

**Files:**
- Modify: `Local/LocalFiscalRepository+ArchiveContent.swift`
- Create: `Local/LocalArchiveNotice.swift` (texte identique octet pour octet)
- Test: `LocalArchiveContentReferenceTests.swift`

- [ ] **Step 1:** la fixture d'archive régénérée est rouge ; ajouter l'assertion d'égalité de `LISEZMOI.txt` (empreinte portée par la fixture).
- [ ] **Step 2:** transposer la tâche 9 (`receiptJSON` : `HashVersion`, `ContextJson`, `Lines` dans l'ordre de l'entité ; `dailyClosureJSON` : `HashVersion`).
- [ ] **Step 3:** `swift test` entièrement vert.
- [ ] **Step 4: Commit** `feat(ios): lignes et notice dans les archives`

---

### Task 11: Réception et documentation

**Files:**
- Modify: `docs/fiscal.md` (version 2, retrait de l'affirmation « garantit les quatre conditions », écarts restants), `docs/conformite/verification-2026-12-05.md` (section « Après correction »), `docs/parite-dotnet-swift.md`, `CLAUDE.md` (V18, fixture v2)

- [ ] **Step 1:** rejouer les altérations de la vérification sur une base SQLite jetable via l'API : A (fusion) refusée ; 1 à 6 détectées ; 7, 8 et 10 encore non détectées. Consigner le tableau réel.
- [ ] **Step 2:** `dotnet test RestaurantPos.slnx`, `swift test`, `./scripts/test.sh ui`, `./scripts/test.sh contract`, `npm test` : consigner les compteurs.
- [ ] **Step 3:** mettre à jour les documents, sans déclarer le logiciel conforme.
- [ ] **Step 4:** noter dans la spécification et le plan du paiement par article qu'ils sont à reprendre.
- [ ] **Step 5: Commit** `docs(fiscal): reçus version 2 et écarts restants`
