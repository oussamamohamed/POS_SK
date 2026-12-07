# Sièges, suite active et libellés d'action — plan d'implémentation

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Siège par ligne de commande (partage de l'addition par siège), siège et suite actifs à la prise de commande, libellés « Envoyer – N articles » / « Payer – montant », sur .NET, web et iPad (serveur + autonome).

**Architecture:** `SeatNumber` (`int?`) devient un attribut de `OrderItem`, transporté par les DTO d'ajout et de ligne active, modifiable par une route dédiée tant que la ligne n'est pas envoyée en cuisine. Le paiement par article existant fait le partage : le siège ne sert qu'à pré-cocher. Aucune modification fiscale.

**Tech Stack:** .NET 10 Minimal API + EF Core SQLite, vanilla JS (`app.js`), Swift 6 / SwiftUI, PosKit (`LocalPosAPI` SQLite).

**Spec:** `docs/superpowers/specs/2026-12-07-sieges-suite-active-design.md`

## Global Constraints

- Siège : `null` (partagé / sans siège) ou entier 1..99 ; toute autre valeur → 400.
- Changement de siège d'une ligne envoyée en cuisine → 409 `{"code":"line_already_sent"}`.
- Aucun changement de `FiscalHashing`, du reçu v4, de `LineSelectionQuoting` / `FiscalReceiptMath.quote`, ni de `fiscal_reference.json` / `line_selection_reference.json`.
- Sans siège utilisé, le ticket s'affiche et se commande exactement comme aujourd'hui (web : liste plate ; iPad : sections par suite).
- Articles partagés jamais répartis automatiquement.
- Suite active remise à Direct et siège actif remis à « Partagé » (null) à chaque nouveau ticket.
- iPad autonome : nouvelle migration V21, jamais de modification d'un script publié.
- `dotnet format` avant build (warnings = erreurs) ; i18n FR/EN/AR pour chaque nouveau libellé ; `escapeHtml` pour toute valeur injectée dans le HTML web.
- Après chaque tâche : suites complètes (.NET, PosKit, et web E2E pour les tâches web), puis mise à jour de `docs/plans/sieges-suite-active-progress.md` (statut, compteurs de tests, remarques de revue ouvertes).

## Review Focus

1. Même produit à deux sièges différents (brouillon puis enregistré) → deux lignes distinctes, jamais fusionnées (web `addToCart`, `CartLine.canMerge`, fusion serveur `TableManagementService` ~l.416, `LocalPosAPI`). Tests : tâches 1, 4, 5, 8.
2. Changer le siège d'une ligne enregistrée puis envoyer en cuisine → le ticket cuisine porte le **nouveau** siège. Tests : tâches 2/3, 5.
3. « Siège 1 » au paiement sur une ligne déjà partiellement payée → seule la quantité restante est cochée, la ligne épuisée reste exclue. Test : tâche 6.
4. Mise en attente puis reprise d'une table à sièges → sièges conservés (serveur et autonome). Tests : tâches 1, 5.
5. Ancien client sans `seatNumber` dans le corps d'ajout → siège null, aucune erreur ; ancienne réponse sans `seatNumber` décodée côté Swift. Tests : tâches 1, 4.

---

### Task 1: .NET — siège sur la ligne de commande

**Files:**
- Modify: `src/RestaurantPos.Domain/Entities/Order.cs` (classe `OrderItem`, à côté de `Course` l.148)
- Modify: `src/RestaurantPos.Application/Common/Interfaces/ITableManagementService.cs` (`ActiveOrderLineDto`, `OrderItemInputDto`)
- Modify: `src/RestaurantPos.Infrastructure/Services/TableManagementService.cs` (création de ligne, fusion ~l.416, mapping DTO)
- Modify: `src/RestaurantPos.Api/Program.cs` (après l.600)
- Modify: `ios/Packages/PosKit/Tests/PosKitTests/Fixtures/table_order.json`, `active_order_by_item.json`, `table_order_discounted.json`
- Test: `tests/RestaurantPos.Api.Tests/TableEndpointsTests.cs`

**Interfaces:**
- Produces: `OrderItem.SeatNumber : int?` ; `OrderItemInputDto(..., int? SeatNumber = null)` et `ActiveOrderLineDto(..., int? SeatNumber = null)` (dernier paramètre de chacun) ; JSON `seatNumber`.

- [ ] **Step 1: Tests qui échouent** dans `TableEndpointsTests.cs` :
  - `AddItems_WithSeat_ReturnsSeatOnLine` : POST `/api/tables/{n}/items` avec `seatNumber: 2` → ligne active `seatNumber == 2`.
  - `AddItems_WithoutSeat_LeavesSeatNull` : corps sans le champ → `seatNumber == null`.
  - `AddItems_SeatOutOfRange_Returns400` : `0` puis `100` → 400.
  - `AddItems_SameProductTwoSeats_KeepsTwoLines` : même produit, sièges 1 et 2 → deux lignes de quantité 1.
  - `AddItems_SameProductSameSeat_Merges` : même produit siège 1 deux fois → une ligne de quantité 2.
  - `HoldAndRecall_KeepsSeats` : ligne siège 3, mise en attente puis reprise → `seatNumber == 3`.
- [ ] **Step 2:** `dotnet test tests/RestaurantPos.Api.Tests --filter "FullyQualifiedName~TableEndpointsTests"` → FAIL (propriété absente).
- [ ] **Step 3:** Ajouter la propriété, les deux paramètres DTO, la validation 1..99 (400, message existant des ajouts invalides), `SeatNumber` dans la clé de fusion, le mapping, et `ApplySchema(dbContext, schemaLog, "ALTER TABLE OrderItems ADD COLUMN SeatNumber INTEGER NULL;");`.
- [ ] **Step 4:** Ajouter `"seatNumber": null` à chaque ligne des trois fixtures, et `2` sur une ligne de `table_order.json` (décodage couvert en tâche 4).
- [ ] **Step 5:** `dotnet format RestaurantPos.slnx` (annuler les fichiers sans rapport), `dotnet test RestaurantPos.slnx` → PASS.
- [ ] **Step 6:** Commit `feat(api): numéro de siège par ligne de commande`.

### Task 2: .NET — changer le siège d'une ligne non envoyée

**Files:**
- Modify: `src/RestaurantPos.Application/Common/Interfaces/ITableManagementService.cs`
- Modify: `src/RestaurantPos.Infrastructure/Services/TableManagementService.cs`
- Modify: `src/RestaurantPos.Api/Endpoints/HospitalityEndpoints.cs` (après la route `discount`, l.127)
- Modify: `src/RestaurantPos.Infrastructure/Localization/SharedResource*.resx` (FR/EN/AR)
- Test: `tests/RestaurantPos.Api.Tests/HospitalityEndpointsTests.cs`

**Interfaces:**
- Produces: `enum SeatChangeResult { Updated, NotFound, AlreadySent }` (Application) ; `Task<SeatChangeResult> SetLineSeatAsync(Guid orderId, Guid itemId, int? seatNumber, CancellationToken ct = default)` sur `ITableManagementService` ; `POST /api/orders/{orderId}/items/{itemId}/seat`, corps `record SetLineSeatRequest(int? SeatNumber)`.

- [ ] **Step 1: Tests qui échouent** :
  - `SetSeat_UnsentLine_Updates` : ligne enregistrée non envoyée, `{ "seatNumber": 4 }` → 200, ligne active `seatNumber == 4`.
  - `SetSeat_Null_ClearsSeat` → 200, `seatNumber == null`.
  - `SetSeat_SentLine_Returns409` : après envoi cuisine → 409, `code == "line_already_sent"`.
  - `SetSeat_UnknownLine_Returns404`.
  - `SetSeat_OutOfRange_Returns400` (`0`, `100`).
  - `SetSeat_WaiterAllowed` : jeton du PIN `2468` → 200.
  - `SetSeat_OrderLockedByReceipt_ReturnsOrderLocked` : même réponse que `OrderLocked()` de la remise.
- [ ] **Step 2:** `dotnet test tests/RestaurantPos.Api.Tests --filter "FullyQualifiedName~HospitalityEndpointsTests"` → FAIL.
- [ ] **Step 3:** Implémenter `SetLineSeatAsync` (`PaymentSettlementRules.EnsureNoActiveReceiptAsync` comme `DiscountOrderItemAsync` ; `IsDispatched` → `AlreadySent`) et la route : `.RequireAuthorization()` (tout opérateur, contrairement à `discount` réservé au manager : changer un siège est un geste de serveur), pas d'`Idempotency-Key`, pas de fusion avec une ligne identique, pas de diffusion SignalR (la remise de ligne n'en fait pas). Clé d'erreur `errors.line_already_sent`.
- [ ] **Step 4:** Format, `dotnet test RestaurantPos.slnx` → PASS.
- [ ] **Step 5:** Commit `feat(api): changement de siège d'une ligne non envoyée`.

### Task 3: .NET — siège sur le ticket et l'écran cuisine

**Files:**
- Modify: `src/RestaurantPos.Application/Common/Interfaces/IKitchenRoutingService.cs` (`KitchenTicketItemDto`)
- Modify: `src/RestaurantPos.Infrastructure/Services/KitchenRoutingService.cs` (mapping du DTO)
- Modify: `src/RestaurantPos.Infrastructure/Printing/TicketDocumentBuilder.cs` (~l.434)
- Modify: `SharedResource*.resx` : clé `kitchen_ticket.seat` = `S{0}` (FR, EN, AR ; chiffres selon la règle AR existante des tickets)
- Modify: `ios/Packages/PosKit/Tests/PosKitTests/Fixtures/ticket_document_reference.json`, `kds_tickets.json`
- Test: `tests/RestaurantPos.Infrastructure.Tests/TicketDocumentReferenceFixtureTests.cs`, `tests/RestaurantPos.Api.Tests/HospitalityEndpointsTests.cs`

**Interfaces:**
- Produces: `KitchenTicketItemDto(..., int? SeatNumber = null)` (dernier paramètre), JSON `seatNumber` ; ligne « S2 » sur le ticket, après le nom de l'article.

- [ ] **Step 1: Tests qui échouent** : cas de référence « ligne siège 2 » dans `TicketDocumentReferenceFixtureTests` (texte attendu contient `S2`) ; ticket dont `OrderItemId` est null → aucune mention ; `KitchenTickets_ExposeSeat` (tickets cuisine → `seatNumber == 2`) ; `SetSeat_ThenDispatch_KitchenTicketHasNewSeat` : siège 1 → changé en 2 → envoi → élément cuisine `seatNumber == 2` (Review Focus 2).
- [ ] **Step 2:** `dotnet test tests/RestaurantPos.Infrastructure.Tests --filter "FullyQualifiedName~TicketDocumentReference"` → FAIL.
- [ ] **Step 3:** Retrouver la ligne de commande par `KitchenTicketItem.OrderItemId` (pas par `ProductId`) pour le siège ; ajouter la mention et le champ DTO.
- [ ] **Step 4:** `WRITE_TICKET_FIXTURE=1 dotnet test tests/RestaurantPos.Infrastructure.Tests --filter "FullyQualifiedName~TicketDocumentReference"` ; dans `kds_tickets.json`, ajouter `"seatNumber"` à chaque élément (une valeur `2`, les autres `null`).
- [ ] **Step 5:** `dotnet test RestaurantPos.slnx` → PASS. Commit `feat(cuisine): mention du siège sur le ticket et l'écran cuisine`.

### Task 4: PosKit — modèles, API HTTP et en mémoire

**Files:**
- Modify: `ios/Packages/PosKit/Sources/PosKit/Models/OrderModels.swift` (ligne serveur l.60, requête d'ajout l.215)
- Modify: `ios/Packages/PosKit/Sources/PosKit/Core/OrderMath.swift` (`CartLine` l.8, `canMerge` l.70, init depuis la ligne serveur)
- Modify: `ios/Packages/PosKit/Sources/PosKit/Models/OperationsModels.swift` (`KitchenTicketItem` l.37)
- Modify: `Networking/PosAPI.swift` (l.122), `Networking/HTTPPosAPI.swift` (l.473), `Testing/InMemoryPosAPI.swift` (l.923) ; `Local/LocalPosAPI+Unsupported.swift` lève une erreur en attendant la tâche 5
- Test: `ios/Packages/PosKit/Tests/PosKitTests/ContractDecodingTests.swift`, tests `OrderMath` et `InMemoryPosAPI` existants

**Interfaces:**
- Consumes: JSON `seatNumber` (tâches 1, 3), route `/seat` (tâche 2).
- Produces: `seatNumber: Int?` sur la ligne serveur, la requête d'ajout, `CartLine`, `KitchenTicketItem` (`decodeIfPresent`) ; `func setLineSeat(orderId: UUID, lineId: UUID, seatNumber: Int?) async throws` sur `PosAPI` ; `APIError` reconnaissant `line_already_sent`.

- [ ] **Step 1: Tests qui échouent** : décodage de `table_order.json` (une ligne `seatNumber == 2`, les autres nil) et `kds_tickets.json` ; ligne JSON sans le champ → nil ; `canMerge` faux pour deux `CartLine` identiques sauf le siège ; `InMemoryPosAPI.setLineSeat` sur ligne envoyée lève `line_already_sent`.
- [ ] **Step 2:** `cd ios/Packages/PosKit && swift test --filter ContractDecodingTests` → FAIL.
- [ ] **Step 3:** Implémenter champs, `canMerge`, encodage de la requête, `setLineSeat` HTTP (`POST orders/{id}/items/{lineId}/seat`, corps `{ "seatNumber": … }` avec `null` explicite) et en mémoire.
- [ ] **Step 4:** `cd ios && ./scripts/test.sh unit` → PASS. Commit `feat(poskit): siège sur les lignes et API de changement`.

### Task 5: PosKit autonome — migration V21 et parité

**Files:**
- Create: `ios/Packages/PosKit/Sources/PosKit/Local/LocalSchemaV21.swift`
- Modify: `Local/LocalMigrator.swift` (`schemaV21` ajouté à `steps`)
- Modify: `Local/LocalOrderRepository.swift`, `Local/LocalFloorRepository+Orders.swift` (lecture, écriture, clé de fusion), `Local/LocalPosAPI+Discounts.swift` (`setLineSeat` à côté de `discountItem`), `Local/LocalPosAPI+Kitchen.swift`
- Modify: `ios/Packages/PosKit/Sources/PosKit/Printing/TicketBuilder.swift` (mention « S2 », miroir de la tâche 3) et sa chaîne localisée
- Test: `ios/Packages/PosKit/Tests/PosKitTests/Local/LocalSeatTests.swift` (nouveau), test de référence ticket existant

**Interfaces:**
- Consumes: modèles de la tâche 4.
- Produces: `static let schemaV21 = "ALTER TABLE OrderItems ADD COLUMN SeatNumber INTEGER NULL;"` ; `LocalPosAPI.setLineSeat` avec les règles et erreurs de la tâche 2 (tout opérateur, pas de `requireManager`).

- [ ] **Step 1: Tests qui échouent** (`LocalSeatTests`) : ajout avec siège → relu ; même produit à deux sièges → deux lignes ; `setLineSeat` ligne non envoyée → mis à jour, ligne envoyée → erreur `line_already_sent`, siège 100 → erreur ; changement puis envoi → ticket cuisine siège 2 ; mise en attente puis reprise → siège conservé ; migration V21 appliquée à une base V20. Le test de référence `ticket_document_reference.json` passe avec le cas siège de la tâche 3.
- [ ] **Step 2:** `swift test --filter LocalSeatTests` → FAIL.
- [ ] **Step 3:** Implémenter.
- [ ] **Step 4:** `./scripts/test.sh unit` → PASS. Commit `feat(autonome): siège par ligne (V21)`.

### Task 6: PosKit — siège et suite actifs dans `TicketStore`

**Files:**
- Modify: `ios/Packages/PosKit/Sources/PosKit/Stores/TicketStore.swift` (`add` l.131, `selectItem` l.513, remise à zéro l.123)
- Test: tests `TicketStore` existants

**Interfaces:**
- Consumes: `CartLine.seatNumber`, `PosAPI.setLineSeat`, `lineRemaining(_:)`.
- Produces sur `TicketStore` :
  - `var activeSeat: Int?` (nil = Partagé) et `var activeCourse: CourseType` (`.direct`), remis à chaque nouveau ticket.
  - `var seats: [Int]` = 1…max(couverts, plus grand siège des lignes, sièges ajoutés) ; `func addSeat()` ajoute le suivant et le rend actif ; `var usesSeats: Bool` = une ligne a un siège ou `addSeat` appelé.
  - `add(_:selection:course:)` : `course` devient optionnel ; nil → `activeCourse` ; la ligne reçoit `activeSeat`.
  - `func setSeat(_ lineId: UUID, to seat: Int?) async` : brouillon → local ; enregistrée non envoyée → `api.setLineSeat` puis rechargement ; envoyée → sans effet.
  - `var pendingSendCount: Int` = somme des quantités des lignes non envoyées.
  - `func toggleSeatForPayment(_ seat: Int)` : pour chaque ligne de ce siège avec `lineRemaining > 0`, `selectItem(lineId, quantity: line.quantity, sharedBy: 1)` ; si elles sont toutes déjà sélectionnées, les retire.
- [ ] **Step 1: Tests qui échouent** : siège actif 2 + suite active Dessert → ligne siège 2 / Dessert ; nouveau ticket → actifs remis ; `addSeat` avec 2 couverts → `seats == [1,2,3]` ; `pendingSendCount` ; `setSeat` brouillon (local) et enregistré (appel vérifié sur `InMemoryPosAPI`) ; `toggleSeatForPayment` exclut une ligne épuisée et sélectionne une ligne partiellement payée ; deuxième appel → désélection.
- [ ] **Step 2:** `swift test --filter TicketStore` → FAIL.
- [ ] **Step 3:** Implémenter.
- [ ] **Step 4:** `./scripts/test.sh unit` → PASS. Commit `feat(poskit): siège et suite actifs dans le ticket`.

### Task 7: iPad — interface

**Files:**
- Modify: `ios/RestaurantPOS/Features/Order/OrderScreen.swift` (sélecteur segmenté de suite au-dessus de la grille ; le toucher l.96 appelle `add` sans suite ; le menu contextuel l.152–154 reste)
- Modify: `ios/RestaurantPOS/Features/Order/TicketPanel.swift` (l.26–42 et `activeCourses` l.88 : sections par siège si `usesSeats`, suite en `CourseTag` sur la ligne ; sinon inchangé ; en-tête touchable = siège actif, surligné ; « + Siège » ; changement de siège par menu de ligne ; bouton d'envoi l.228 libellé avec `pendingSendCount`, désactivé à 0)
- Modify: `ios/RestaurantPOS/Features/Payment/ItemSelectionView.swift` (boutons « Siège N » pour les sièges ayant un reste)
- Modify: vue de la section `kitchen` (mention « S2 »)
- Modify: catalogue de chaînes de l'app (FR/EN/AR) : `order.send_kitchen_button_count`, `order.seat_shared`, `order.seat_n`, `order.add_seat`, `order.change_seat`, `payment.by_item.seat_n`
- Test: `ios/RestaurantPOSUITests/OrderFlowUITests.swift`

- [ ] **Step 1: Test UI qui échoue** `testSeatSplitPayment` (`-UITestMode -UITestPaired -UITestPin 1234`) : table, « + Siège » ×2, siège 1 → produit A, siège 2 → produit B ; « Envoyer – 2 articles » visible ; envoi ; paiement par article → « Siège 1 » → total = prix de A.
- [ ] **Step 2:** `./scripts/test.sh ui` → FAIL sur `testSeatSplitPayment`.
- [ ] **Step 3:** Implémenter (corps longs découpés en sous-vues).
- [ ] **Step 4:** `./scripts/test.sh unit` et `./scripts/test.sh ui` → PASS ; capture simulateur iPad Pro 13" d'une table à 2 sièges, paysage et portrait.
- [ ] **Step 5:** Commit `feat(ipad): sièges, suite active et libellé d'envoi`.

### Task 8: Web — interface

**Files:**
- Modify: `src/RestaurantPos.Api/wwwroot/app.js` (`addToCart` l.1853 et clé de fusion l.1876 ; lignes envoyées l.1988 ; lignes serveur l.2123 ; `renderCart` l.2174 ; `cycleCourse` l.2316 reste ; paiement par article l.2887–2950 ; écran cuisine)
- Modify: `src/RestaurantPos.Api/wwwroot/index.html` (sélecteur de suite au-dessus de la grille ; `btnSendKitchen` l.183 ; `btnPayModal` l.201 ; conteneur des boutons siège dans `itemPayModal`)
- Modify: `src/RestaurantPos.Api/wwwroot/styles.css`
- Modify: dictionnaires i18n web FR/EN/AR (mêmes libellés que l'iPad, nommage des clés existant)
- Test: `tests/RestaurantPos.Web.E2ETests/tests/seat-split.spec.ts` (nouveau)

**Interfaces:**
- Consumes: JSON `seatNumber`, route `/seat`.
- Produces: `state.activeSeat` (null = Partagé), `state.activeCourse` (`'Direct'`), `state.extraSeats`, remis à chaque nouveau ticket ; `addToCart(product, course = state.activeCourse, …)` pose `seatNumber: state.activeSeat` et ne fusionne qu'à siège égal.

- [ ] **Step 1: Tests E2E qui échouent** (`seat-split.spec.ts`) : table, « + Siège » ×2, siège 1 → A, siège 2 → B, « Partagé » → C ; bouton « Envoyer – 3 articles » ; envoi ; « Payer – {total} » ; paiement par article → « Siège 1 » coche seulement A ; payer en espèces ; reste = B + C. Second test : changer le siège d'une ligne enregistrée non envoyée (quitter puis revenir sur la table) → siège relu.
- [ ] **Step 2:** API lancée (commande du CLAUDE.md, port 5080), `cd tests/RestaurantPos.Web.E2ETests && POS_WEB_URL=http://localhost:5080 npx playwright test tests/seat-split.spec.ts --trace off` → FAIL.
- [ ] **Step 3:** Implémenter (en-têtes de siège seulement si un siège est utilisé, sinon liste plate actuelle ; tout nom ou libellé injecté passe par `escapeHtml`).
- [ ] **Step 4:** `POS_WEB_URL=http://localhost:5080 npm test -- --trace off` → PASS ; capture iPad Pro 11 paysage.
- [ ] **Step 5:** Commit `feat(web): sièges, suite active et libellés d'action`.

### Task 9: Documentation

**Files:**
- Modify: `CLAUDE.md` (migrations `Local/` jusqu'à V21 : siège par ligne ; route `/seat` sans clé d'idempotence)
- Modify: `docs/parite-dotnet-swift.md` (siège : DTO, route, règle 1..99, ticket cuisine)
- Create/Modify: `docs/plans/sieges-suite-active-progress.md`

- [ ] **Step 1:** Mettre à jour les trois fichiers.
- [ ] **Step 2:** Suites complètes .NET, PosKit, web E2E → PASS ; compteurs consignés dans le fichier d'avancement.
- [ ] **Step 3:** Commit `docs: sièges par ligne et suite active`.
