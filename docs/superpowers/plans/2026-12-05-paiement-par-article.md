# Paiement par article : plan d'implémentation

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal :** payer une note par article (quantité choisie, partage entre convives) avec une sélection figée et signée dans chaque reçu, sur le serveur, l'iPad autonome, l'app iPad et le web.

**Architecture :** les reçus version 2 portent déjà toutes les lignes de la commande et la part payée de chacune. On remplace, quand le client choisit des articles, la répartition automatique de `ReceiptTaxCalculator` par la sélection ; on ajoute `PaidQuantity` et `SharedBy` aux lignes figées (signature version 3). `lines-quote` calcule, `pay` recalcule et refuse sans rien écrire si la somme diffère.

**Tech Stack :** .NET 10 (Minimal API, EF Core, xUnit, FluentAssertions), Swift 6 (PosKit, Swift Testing, SwiftUI), JS vanilla (`app.js`), Playwright.

**Spec :** [2026-12-05-paiement-par-article-design.md](../specs/2026-12-05-paiement-par-article-design.md) ; elle s'appuie sur [les reçus à lignes figées](../specs/2026-12-05-recus-lignes-signees-design.md) (livrés) et sur `docs/parite-dotnet-swift.md`.

## Global Constraints

- Argent en centimes entiers ; aucun `float`/`double`. Arrondi identique en .NET (`TaxAllocation.Allocate`, `Money`) et Swift (`OrderMath.allocate`).
- `Directory.Build.props` : `TreatWarningsAsErrors` ; fichiers `.cs` en CRLF (préserver fins de ligne et BOM) ; lancer `dotnet format` sans garder les ~5 fichiers préexistants reformatés.
- Aucune migration EF : `ApplySchema(db, log, sql)` dans `Program.cs` ; côté iPad une **nouvelle** migration V19 (`LocalSchemaV19.swift`), jamais de modification d'un script publié (V1 à V18).
- Signature version 3 = version 2 + `PaidQuantity` et `SharedBy` à la fin de chaque ligne ; tout nouveau reçu est écrit en version 3 ; les versions 1 et 2 se vérifient avec leur formule ; la version ne redescend jamais dans une chaîne.
- `ArchiveNotice` (.NET) et `LocalArchiveNotice` (Swift) : texte identique octet pour octet (champ `notice` de `archive_reference.json`).
- Messages d'erreur FR/EN/AR (`.resx` côté .NET, `L10n` côté Swift, i18n côté web) ; chiffres arabes respectés.
- Partage limité à 12 (`sharedBy` de 1 à 12). Comptoir et chambre exclus. Pourboire seulement sur le paiement qui solde.
- Le web et l'iPad ne calculent jamais le montant : ils appellent `lines-quote` (serveur) ou `LocalPosAPI.quoteLines` (mode autonome).
- Après chaque tâche : suites complètes (`dotnet test RestaurantPos.slnx`, `swift test --package-path ios/Packages/PosKit`) vertes ; fixtures régénérées avec les variables `WRITE_*` de `CLAUDE.md`. Pas d'attribution dans les messages de commit. Ne pas `git add` `.archify/`, `.idea/`, `.openidea/`, `skills/`.

## Review Focus

- Bouteille à 24,00 € prise « à 3 » puis « à 2 » puis « à 1 » : 8,00 + 8,00 + 8,00 ; une bouteille de 10,00 € « à 3 » : 3,33 + 3,34 + 3,33 au plus fort reste, somme exacte.
- Deux clients choisissent la même ligne (le second arrive après) : le second reçoit 409 `line_exhausted` et rien n'est écrit (ni reçu, ni règlement, ni journal).
- Commande avec remise de commande, ligne offerte, deux taux et supplément : Σ reçus = total, Σ TTC par taux = ventilation de la commande.
- Annulation d'un reçu par article puis re-paiement des mêmes articles ; annulation du dernier reçu d'une commande soldée (elle redevient payable).
- Libellé contenant `|`, `:`, accents et arabe, et partage `sharedBy` = 12 : la signature version 3 est identique en .NET et en Swift.
- Mélange : par article, puis parts égales, puis addition complète sur la même note ; ligne ajoutée après un premier reçu.
- Pourboire sur le dernier paiement par article ; titre-restaurant sur une sélection mixte.

---

### Task 1 : Calcul de la sélection (.NET, domaine)

**Files :**
- Create : `src/RestaurantPos.Domain/ValueObjects/ReceiptLineSelection.cs`
- Modify : `src/RestaurantPos.Domain/ValueObjects/ReceiptTaxCalculator.cs`
- Test : `tests/RestaurantPos.Domain.Tests/ReceiptLineSelectionTests.cs`

**Interfaces :**
- Produces :
  - `public sealed record ReceiptLineSelection(Guid OrderItemId, int Quantity, int SharedBy);`
  - `public sealed record SelectionQuote(long TotalCents, IReadOnlyDictionary<Guid, long> AmountByItem);`
  - `public sealed class LineSelectionException(string code) : Exception` avec `Code` : `invalid_selection` (liste vide, quantité hors `1..quantité de la ligne`, `sharedBy` hors `1..12`, ligne inconnue ou offerte, ligne répétée), `line_exhausted` (reste de la ligne à 0).
  - `ReceiptTaxCalculator.QuoteSelection(Order order, IReadOnlyList<ReceiptLineSelection> selection, IReadOnlyDictionary<Guid, long>? coveredByItem) : SelectionQuote`
  - `ReceiptTaxCalculator.Compute(Order order, long fiscalPaidCents, IReadOnlyDictionary<Guid,long>? coveredByItem = null, IReadOnlyList<ReceiptLineSelection>? selection = null) : ReceiptTax` ; avec une sélection, `covered[i]` = montant de la ligne dans `QuoteSelection` et `fiscalPaidCents` doit égaler `TotalCents` (sinon `LineSelectionException("amount_mismatch")`).
  - `ReceiptLineDraft` gagne `int PaidQuantity, int SharedBy` (fin du constructeur ; 0 et 1 hors sélection).

- [ ] **Step 1 : tests rouges** (`ReceiptLineSelectionTests`) : `Bottle24_SharedBy3_Then2_Then1_PaysEightEachTime` (net 2400 ; montants 800, 800, 800, reste final 0) ; `Bottle10_SharedBy3_SplitsToTheCent` (333/334/333 sur trois reçus successifs, Σ 1000) ; `QuantityTwoOfThree_PaysTwoThirdsOfTheNet` (net 3000 pour 3 unités, quantité 2 : 2000) ; `AmountIsCappedToTheLineRemainder` ; `ExhaustedLine_ThrowsLineExhausted` ; `CompLine_ThrowsInvalidSelection` ; `SharedByThirteen_ThrowsInvalidSelection` ; `TwoRatesWithOrderDiscount_SumOfReceiptsEqualsOrderTotalAndTtcPerRate` (note 10 % + 20 %, remise 10 %, payée en trois sélections) ; `Compute_WithSelection_CoveredEqualsQuoteAndTotalsAreTheSum` ; `Compute_WithSelection_ThrowsAmountMismatch`.
- [ ] **Step 2 : les voir échouer** : `dotnet test tests/RestaurantPos.Domain.Tests --filter ReceiptLineSelectionTests` → ne compile pas (types absents).
- [ ] **Step 3 : implémenter** `QuoteSelection` : net par ligne comme dans `Compute` (même boucle `Spread` : la sortir en méthode privée partagée, pas de second calcul) ; valeur des unités = `splitEqually(net, quantité ligne)` sommé sur `Quantity` unités, plafonnée au reste (`net − covered`) ; montant = première part de `splitEqually(valeur, sharedBy)`. Dans `Compute`, si `selection` est donnée, remplacer `TaxAllocation.Allocate(paid, remaining)` par les montants du devis (lignes non choisies : 0), puis le reste du calcul (TVA, HT, lignes) est inchangé ; renseigner `PaidQuantity`/`SharedBy` des lignes choisies.
- [ ] **Step 4 : tests verts** : même commande, tout passe ; puis `dotnet test RestaurantPos.slnx` vert.
- [ ] **Step 5 : commit** `feat(fiscal): calcul d'une sélection d'articles pour un reçu`.

---

### Task 2 : Colonnes, signature version 3, archives (.NET)

**Files :**
- Modify : `src/RestaurantPos.Domain/Entities/FiscalReceipt.cs` (`FiscalReceiptLine`), `src/RestaurantPos.Infrastructure/Services/FiscalHashing.cs`, `src/RestaurantPos.Infrastructure/Services/CheckoutPaymentService.cs` (copie des lignes, avoir), `src/RestaurantPos.Infrastructure/Services/FiscalChainVerificationService.cs` si la version est testée en dur, `src/RestaurantPos.Infrastructure/Services/ArchiveNotice.cs`, `src/RestaurantPos.Api/Program.cs` (`ApplySchema`), `docs/fiscal.md`
- Test : `tests/RestaurantPos.Infrastructure.Tests/FiscalHashingTests.cs`, `FiscalChainVerificationTests.cs`, `FiscalArchiveServiceTests.cs`, `ArchiveReferenceFixtureTests.cs`, `FiscalReferenceFixtureTests.cs`

**Interfaces :**
- Consumes : `ReceiptLineDraft.PaidQuantity/SharedBy` (Task 1).
- Produces : `FiscalReceiptLine.PaidQuantity` (`int`, 0) et `SharedBy` (`int`, 1) ; `FiscalHashing.ReceiptCanonical(FiscalReceipt r)` qui choisit la forme selon `r.HashVersion` (2 : forme actuelle ; 3 : forme 2 avec premier champ `3` et `l.PaidQuantity, l.SharedBy` après `CoveredHtCents`) ; `ReceiptHash` et la vérification l'utilisent ; tout reçu créé par `ProcessPaymentTendersAsync` a `HashVersion = 3`.

- [ ] **Step 1 : tests rouges** : `ReceiptHash_Version3_ChangesWhenPaidQuantityOrSharedByChange` ; `ReceiptHash_Version2_StillVerifiesAnExistingReceipt` (reçu v2 construit à la main, signature calculée avec l'ancienne forme) ; `NewReceipts_AreVersion3` ; `Verify_AcceptsV1ThenV2ThenV3_AndRejectsADowngrade` ; `Void_CopiesLinesWithNegatedQuantitiesAndPaidQuantity_SameSharedBy` ; `Archive_ReceiptsContainPaidQuantityAndSharedBy` ; l'archive de référence porte un reçu v3 ; la notice cite les deux champs et la formule 3.
- [ ] **Step 2 : les voir échouer.**
- [ ] **Step 3 : implémenter** : propriétés, `ApplySchema` (`ALTER TABLE FiscalReceiptLines ADD COLUMN PaidQuantity INTEGER NOT NULL DEFAULT 0` et `... SharedBy INTEGER NOT NULL DEFAULT 1`), forme version 3, `HashVersion = 3` à la création, copie dans l'avoir (`PaidQuantity` de signe opposé, `SharedBy` identique, comme les autres quantités), notice (champs `PaidQuantity`/`SharedBy`, formule 3, `HashVersion` « 1, 2 ou 3 »), `docs/fiscal.md`. Régénérer : `WRITE_FISCAL_FIXTURE=1`, `WRITE_PERIOD_FIXTURE=1`, `WRITE_ARCHIVE_FIXTURE=1`, `WRITE_FEC_FIXTURE=1` (voir `CLAUDE.md`).
- [ ] **Step 4 : tests verts** : `dotnet test RestaurantPos.slnx` ; les tests Swift de parité sont rouges jusqu'à la tâche 5 (noter dans le suivi).
- [ ] **Step 5 : commit** `feat(fiscal): reçus version 3 (quantité payée et partage par ligne)`.

---

### Task 3 : API serveur : `pay` avec sélection, `lines-quote`, lignes de commande

**Files :**
- Modify : `src/RestaurantPos.Api/Program.cs` (DTO), `src/RestaurantPos.Api/Endpoints/CheckoutEndpoints.cs` (ou le fichier qui porte `/api/checkout/pay`), `src/RestaurantPos.Application/Common/Interfaces/ICheckoutPaymentService.cs` et `ITableManagementService.cs` (DTO de ligne), `src/RestaurantPos.Infrastructure/Services/CheckoutPaymentService.cs`, `TableManagementService.cs`, ressources `.resx` (FR/EN/AR)
- Test : `tests/RestaurantPos.Api.Tests/PayByItemApiTests.cs` (nouveau), `tests/RestaurantPos.Infrastructure.Tests/CheckoutPaymentServiceTests.cs`

**Interfaces :**
- Consumes : `ReceiptTaxCalculator.QuoteSelection/Compute` (Task 1), version 3 (Task 2).
- Produces :
  - `public record LineSelectionRequest(Guid OrderItemId, int Quantity, int SharedBy);` et `PaymentSettlementRequest(..., decimal TipAmount = 0m, List<LineSelectionRequest>? Lines = null)`.
  - `POST /api/checkout/lines-quote` body `{orderId, lines:[{orderItemId, quantity, sharedBy}]}` → 200 `{amount, vatByRate:{"10":euros}, mealVoucherEligibleAmount, lines:[{orderItemId, amount}]}` (euros, 2 décimales) ; 400 `{code:"invalid_selection"}` ; 409 `{code:"line_exhausted"}` ; n'écrit rien.
  - `POST /api/checkout/pay` avec `lines` : somme des règlements moins pourboire = montant du devis, sinon 400 `{code:"amount_mismatch"}` ; mêmes 400/409 ; rien n'est écrit sur refus.
  - Lignes de `ActiveTableOrderDto` : `NetAmount` et `PaidAmount` (euros) = net de la ligne et part couverte par les reçus actifs.

- [ ] **Step 1 : tests rouges** (`PayByItemApiTests`, appareil appairé comme `CheckoutE2ETests`) : `PayByItem_BottleSharedByThree_IssuesReceiptWithPaidQuantityAndSharedBy` (reçu 8,00 € ; ligne de la bouteille : `CoveredTtcCents` 800, `PaidQuantity` 1, `SharedBy` 3 ; autres lignes couvertes 0) ; `PayByItem_ThenEqualParts_ThenRest_SettlesTheOrderExactly` ; `Quote_DoesNotWrite_AndMatchesPay` ; `Pay_WithWrongAmount_Returns400AmountMismatch_AndWritesNothing` ; `SecondClientOnExhaustedLine_Returns409LineExhausted_AndWritesNothing` ; `ActiveOrderLines_ExposeNetAndPaidAmount` ; `VoidOfAByItemReceipt_MakesItsLinesPayableAgain` ; `Tip_OnlyOnTheSettlingByItemPayment` ; `MealVoucher_CapUsesEligibleAmountOfTheSelection` ; `Counter_And_RoomCharge_IgnoreOrRefuseLines` (comptoir et chambre n'acceptent pas `lines`).
- [ ] **Step 2 : les voir échouer** : `dotnet test tests/RestaurantPos.Api.Tests --filter PayByItemApiTests`.
- [ ] **Step 3 : implémenter** : lire `lines`, appeler `QuoteSelection` avant tout écrit, contrôler le montant, passer la sélection à `Compute` ; mapper `LineSelectionException` vers 400/409 (ressources FR/EN/AR) ; `lines-quote` dans le groupe `checkout` avec la même autorisation que `pay` ; idempotence (`IdempotencyFilter<PaymentSettlementRequest>`) : la clé de requête inclut `lines` (vérifier que le contenu entre dans l'empreinte, sinon l'y ajouter).
- [ ] **Step 4 : tests verts** + suite complète.
- [ ] **Step 5 : commit** `feat(paiement): payer par article, devis serveur et montants par ligne`.

---

### Task 4 : Impression par article (.NET)

**Files :**
- Modify : `src/RestaurantPos.Infrastructure/Printing/TicketDocumentBuilder.cs`, `PrintDispatcher.cs` (impression à la demande d'un reçu partiel), `.resx` (« Part n/m », mention de paiement partiel)
- Test : `tests/RestaurantPos.Infrastructure.Tests/TicketDocumentBuilderTests.cs`, `TicketDocumentReferenceFixtureTests.cs`

**Interfaces :**
- Consumes : lignes version 3 (Task 2).
- Produces : un reçu dont au moins une ligne a `PaidQuantity > 0` n'affiche que ses lignes à `CoveredTtcCents ≠ 0`, chacune `"1/3 Bordeaux  8,00"` (`SharedBy > 1`) ou `"2 x Entrecôte  26,00"`, plus la mention de paiement partiel s'il reste un solde ; `requestReceiptPrint` imprime un reçu par article même si la commande n'est pas soldée ; le duplicata est identique.

- [ ] **Step 1 : tests rouges** : `PartialByItemTicket_ListsOnlyChosenLines_WithShareFraction` ; `ByItemReceipt_PrintsOnRequestEvenWhenOrderIsNotSettled` ; `Duplicate_IsIdenticalExceptTheDuplicateMention` ; `ClassicReceipt_PrintsAsBefore` ; `Arabic_And_English_Labels`.
- [ ] **Step 2 : les voir échouer.**
- [ ] **Step 3 : implémenter** ; régénérer `ticket_document_reference.json` (`WRITE_TICKET_FIXTURE=1`, voir `docs/impression.md`) avec un scénario par article.
- [ ] **Step 4 : tests verts** + suite complète (Swift de parité rouge jusqu'à la tâche 6).
- [ ] **Step 5 : commit** `feat(impression): ticket d'un reçu par article`.

---

### Task 5 : Mode autonome : migration V19, calcul, signature (Swift)

**Files :**
- Create : `ios/Packages/PosKit/Sources/PosKit/Local/LocalSchemaV19.swift`, `ios/Packages/PosKit/Tests/PosKitTests/Fixtures/line_selection_reference.json` (générée par le .NET)
- Modify : `LocalMigrator.swift`, `FiscalReceiptMath.swift`, `FiscalHashing.swift`, `LocalFiscalRepository.swift` (écriture et lecture des lignes, vérification), `LocalFiscalRepository+ArchiveContent.swift`, `LocalArchiveNotice.swift`
- Test : `Tests/PosKitTests/Local/FiscalHashingTests.swift`, `FiscalReceiptMathTests.swift`, `LocalSelectionReferenceTests.swift` (nouveau), `LocalArchiveContentReferenceTests.swift`, `LocalMigrationTests.swift`
- Modify (.NET) : `tests/RestaurantPos.Infrastructure.Tests/LineSelectionReferenceFixtureTests.cs` (nouveau, génère la fixture avec `WRITE_LINESEL_FIXTURE=1`)

**Interfaces :**
- Consumes : formules des tâches 1 et 2, notice .NET.
- Produces : `LocalSchemaV19` (`ALTER TABLE FiscalReceiptLines ADD COLUMN PaidQuantity INTEGER NOT NULL DEFAULT 0` et `... SharedBy INTEGER NOT NULL DEFAULT 1`) ; `FiscalReceiptMath.quote(selection:[LineSelection], lines:..., covered:...) throws -> SelectionQuote` ; `FiscalHashing.receipt` version 3 ; `struct LineSelection: Codable, Hashable, Sendable { orderItemId: UUID; quantity: Int; sharedBy: Int }` (dans `Models`, partagé avec la tâche 6) ; erreurs `LineSelectionError.invalidSelection | .lineExhausted | .amountMismatch`.

- [ ] **Step 1 : tests rouges** : `V19AddsColumnsWithDefaults_AndKeepsOldReceiptsVerifiable` ; `ReceiptHashV3_MatchesDotNetFixture` (libellés avec `|`, `:`, accents, arabe, `sharedBy` 12) ; `SelectionReference_MatchesDotNet` (bouteille 24 € à 3/2/1, 10 € à 3, deux taux avec remise, ligne épuisée, ligne offerte) ; `ArchiveContentReference_MatchesNoticeAndLines` (octet pour octet).
- [ ] **Step 2 : les voir échouer** (`swift test --filter LocalSelectionReferenceTests`).
- [ ] **Step 3 : implémenter** les miroirs ; générer la fixture : `WRITE_LINESEL_FIXTURE=1 dotnet test tests/RestaurantPos.Infrastructure.Tests --filter LineSelectionReferenceFixtureTests` ; régénérer `fiscal_reference.json` et `archive_reference.json` si la tâche 2 ne l'a pas fait ; `LocalFiscalRepository` écrit les reçus en version 3.
- [ ] **Step 4 : tests verts** : PosKit complet ; .NET complet.
- [ ] **Step 5 : commit** `feat(ios): reçus version 3 et calcul d'une sélection (mode autonome)`.

---

### Task 6 : Mode autonome et clients réseau : `pay` avec sélection, devis, lignes

**Files :**
- Modify : `Models/OrderModels.swift` (`PaymentRequest.lines`, `OrderLine.netAmount/paidAmount`), `Networking/PosAPI.swift` (`quoteLines`), `HTTPPosAPI`, `Local/LocalPosAPI+Payments.swift`, `LocalOrderRepository+Payments.swift`, `LocalPrintDispatch` (ticket par article), `InMemoryPosAPI`, `Core/PaymentPlan.swift` (état de sélection), `Core/L10n` (messages)
- Test : `Tests/PosKitTests/Local/LocalPayByItemTests.swift` (nouveau), `ContractDecodingTests.swift` + fixtures capturées (`lines_quote.json`, `active_order_by_item.json`), `PaymentPlanTests.swift`, `LocalPrintDispatchTests.swift`

**Interfaces :**
- Consumes : tâche 5 ; contrat HTTP de la tâche 3.
- Produces : `PosAPI.quoteLines(orderId: UUID, lines: [LineSelection]) async throws -> LinesQuote` (`amount: Money`, `vatByRate: [String: Money]`, `mealVoucherEligibleAmount: Money`, `lines: [QuotedLine]`) ; `PaymentRequest.lines: [LineSelection]?` ; `ActiveOrder.OrderLine.netAmount`, `paidAmount: Money` ; `PaymentPlan` gagne `struct ItemSelection` (choix par ligne : `quantity`, `sharedBy`, valeur par défaut du `sharedBy` suivant = précédent − 1) ; messages localisés des refus.

- [ ] **Step 1 : tests rouges** : `LocalPayByItem_BottleSharedBy3_IssuesReceiptV3` ; `LocalPayByItem_AmountMismatch_WritesNothing` ; `LocalPayByItem_ExhaustedLine_409` ; `LocalPayByItem_MixedWithEqualPartsAndRest_SettlesExactly` ; `LocalPayByItem_VoidThenRepay` ; `LocalPayByItem_TicketListsShareFraction` ; `PaymentPlan_NextSharedBy_IsPreviousMinusOne` ; `ContractDecoding_LinesQuoteAndOrderAmounts` (fixtures capturées sur l'API .NET de la tâche 3).
- [ ] **Step 2 : les voir échouer.**
- [ ] **Step 3 : implémenter** : `LocalPosAPI.pay` lit `lines`, calcule avec `FiscalReceiptMath.quote`, contrôle le montant et refuse sans écrire, écrit les lignes `PaidQuantity`/`SharedBy` ; `quoteLines` local ; `HTTPPosAPI` ; `InMemoryPosAPI` (pour l'UI) ; journée simulée **non** modifiée ici (tâche 7).
- [ ] **Step 4 : tests verts** : PosKit complet, `POS_API_URL=http://localhost:5080 ./scripts/test.sh contract` contre une API de la branche.
- [ ] **Step 5 : commit** `feat(ios): payer par article (mode autonome et réseau)`.

---

### Task 7 : Journée simulée par article (.NET puis iPad)

**Files :**
- Modify : `tests/RestaurantPos.Api.Tests/DaySimulation/DayScenario.cs` (`DayOperation.ItemPayments`), `DayRunner.cs`, `DayScenarioGenerator.cs`, `DayLedgerOracle.cs`, `DayFrozenReceiptTests.cs` ; `ios/Packages/PosKit/Tests/PosKitTests/Local/LocalDaySimulationTests.swift` ; fixtures `day_scenario.json`, `report_print_data_reference.json`
- Test : `DayItemPaymentTests.cs` (nouveau), `LocalDaySimulationTests.swift`

**Interfaces :**
- Consumes : API (tâche 3), `LocalPosAPI` (tâche 6).
- Produces : `DayItemPayment(int PaymentIndex, IReadOnlyList<DayItemSelection> Items, IReadOnlyList<DayTender> Tenders)` et `DayItemSelection(int Line, int Quantity, int SharedBy)` ; `DayOperation.ItemPayments` (remplace `Payments` pour cette commande) ; cas imposés `p0` à `p5` : bouteille à trois puis deux puis seule ; ligne entamée (2 sur 3 unités) ; mélange par article, parts égales et solde ; annulation d'un reçu par article puis re-paiement ; remise refusée après un paiement par article ; deux taux, remise de commande et supplément.

- [ ] **Step 1 : tests rouges** : `EveryItemPaymentOrder_SumsOfReceiptsEqualTheOrder_AndTtcPerRateEqualsTheBreakdown` ; `ItemPaymentReceipts_AreVersion3_WithPaidQuantityAndSharedBy_AndRecomputeSignatures` ; `ExhaustedLineAttempt_Returns409_XUnchanged` ; côté Swift `lesPaiementsParArticleSuiventLeNet` (X, Z, FEC, reçus, chaînes valides).
- [ ] **Step 2 : les voir échouer.**
- [ ] **Step 3 : implémenter** oracle (reste par ligne, montants), runner (appel `lines-quote` puis `pay` avec `lines`), générateur, rejeu Swift ; régénérer avec `WRITE_FISCAL_FIXTURE=1 WRITE_REPORT_PRINT_FIXTURE=1`.
- [ ] **Step 4 : tests verts** : `dotnet test RestaurantPos.slnx` ; `swift test --package-path ios/Packages/PosKit --filter LocalDaySimulationTests`.
- [ ] **Step 5 : commit** `test(simulation): paiements par article dans la journée simulée`.

---

### Task 8 : App iPad : « Par article » dans l'encaissement

**Files :**
- Modify : `ios/RestaurantPOS/Features/Payment/PaymentSheet.swift` (+ une vue `ItemSelectionView.swift` nouvelle dans le même dossier), `Stores/TicketStore.swift`, `Core/L10n` (FR/EN/AR), `ios/RestaurantPOSUITests/` (+ `project.yml` si de nouveaux fichiers) ; `InMemoryPosAPI`
- Test : `RestaurantPOSUITests/PayByItemUITests.swift` (nouveau), `Tests/PosKitTests/Stores/TicketStorePayByItemTests.swift`

**Interfaces :**
- Consumes : `PosAPI.quoteLines`, `PaymentRequest.lines`, `PaymentPlan.ItemSelection` (tâche 6).
- Produces : mode « Par article » dans `PaymentSheet` (liste des lignes avec case, `quantity` et `sharedBy`, panneau « Cette personne », bouton Encaisser) ; feuille d'encaissement élargie (titre et choix non tronqués) ; accessibilité VoiceOver.

- [ ] **Step 1 : tests rouges** : `TicketStore_PayByItem_QuotesThenPaysWithSelection_AndClearsSelection` ; `TicketStore_NextSharedBy_IsPreviousMinusOne` ; UI : `testPayByItemSharedBottleThenRestSettlesTheTable` (sans serveur, `-UITestMode -UITestPaired -UITestPin 1234 -UITestSection floor`) ; `testPaidLineIsGreyedAndPartialLineShowsRemainder` ; `testSheetTitleAndChoicesAreNotTruncated` (iPad 13 pouces).
- [ ] **Step 2 : les voir échouer** (`./scripts/test.sh unit`, puis le test UI ciblé).
- [ ] **Step 3 : implémenter** ; `xcodegen generate` après ajout de fichiers ; vérifier au simulateur (skill `/sim`) : capture de la feuille élargie et du mode par article.
- [ ] **Step 4 : tests verts** : `./scripts/test.sh unit`, `./scripts/test.sh ui`.
- [ ] **Step 5 : commit** `feat(ios): écran Paiement par article`.

---

### Task 9 : Web : « Par article » dans l'encaissement

**Files :**
- Modify : `src/RestaurantPos.Api/wwwroot/app.js` (encaissement, près de `splitIntoParts`), `wwwroot/index.html`, `wwwroot/styles.css`, fichiers i18n FR/EN/AR (clés `payment.by_item.*`, nommage identique aux clés voisines)
- Test : `tests/RestaurantPos.Web.E2ETests/tests/pay-by-item.spec.ts` (nouveau)

**Interfaces :**
- Consumes : `lines-quote` et `pay` avec `lines` (tâche 3) ; `netAmount`, `paidAmount` des lignes.
- Produces : troisième choix « Par article » ; liste de lignes (case, quantité, « à n »), total « Cette personne », ligne payée grisée, ligne entamée avec son reste ; échappement HTML de tous les libellés (XSS) ; chiffres arabes.

- [ ] **Step 1 : test rouge** (`pay-by-item.spec.ts`, projet `iPad Pro 11 (Chromium)`) : `shared bottle then remaining settles the table` ; `paid line is disabled, partial line shows remainder` ; `product name with HTML is escaped` ; `arabic digits and RTL`.
- [ ] **Step 2 : le voir échouer** : `cd tests/RestaurantPos.Web.E2ETests && POS_WEB_URL=http://localhost:5091 npx playwright test tests/pay-by-item.spec.ts --project='iPad Pro 11 (Chromium)'` (API de la branche).
- [ ] **Step 3 : implémenter** ; vérifier visuellement dans le navigateur intégré (capture).
- [ ] **Step 4 : tests verts** : suite web complète sur le projet Chromium ; les échecs connus (`insights`, `needs` autour de minuit) se rejouent seuls.
- [ ] **Step 5 : commit** `feat(web): écran Paiement par article`.

---

### Task 10 : Documentation, suivi, réception

**Files :**
- Modify : `docs/fiscal.md`, `docs/parite-dotnet-swift.md`, `docs/conformite/verification-2026-12-05.md` (section par article), `CLAUDE.md` (migrations jusqu'à V19, règle Fiscal : `ReceiptLineSelection`, signature version 3, fixture `line_selection_reference.json`), `docs/plans/archive/2026-12-05-paiement-par-article-progress.md` (nouveau, mis à jour à chaque tâche), spec : statut « livré »
- Test : aucune nouvelle ; toutes les suites.

- [ ] **Step 1 : relire** `docs/fiscal.md` : signature v3 et sélection documentées, notice à relire par l'organisme certificateur rappelée.
- [ ] **Step 2 : réception** : .NET, PosKit, contrat (`POS_API_URL=… ./scripts/test.sh contract`), UI iPad, web Chromium ; altérations rejouées sur une base : `PaidQuantity`, `SharedBy` et un montant couvert modifiés en base sont détectés par la vérification des chaînes.
- [ ] **Step 3 : mettre à jour** `CLAUDE.md` et les docs ; marquer la spec et ce plan livrés.
- [ ] **Step 4 : commit** `docs(fiscal): paiement par article livré`.
