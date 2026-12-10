# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

Restaurant POS for iPad with French NF525 fiscal compliance. Three pieces:

- **`src/`** — .NET 10 ASP.NET Core backend (`RestaurantPos.slnx`): Domain / Application / Infrastructure / Api.
- **`src/RestaurantPos.Api/wwwroot/`** — vanilla JS touch web client (`app.js`, single large file), served as static files by the API. The API process is the local server of the restaurant: iPads and browsers on the LAN reach it by IP or Bonjour, and the web client is same-origin with the API. That is why there is no CORS policy: do not add one unless a client is hosted on another origin.
- **`ios/`** — native SwiftUI iPad client (Swift 6, iPadOS 17+) at feature parity with the web client. See `ios/README.md`.

The .NET MAUI client was removed. `PLAN.md` still mentions MAUI, MediatR/CQRS, and PostgreSQL. The code uses none of these: it uses plain services and SQLite. Treat the code as the source of truth.

Project docs, specs (`specs/`), comments, and UI strings are mostly in French. Installation and deployment in every setup (dev, server + web clients, server + iPads, standalone iPad): `docs/installation.md`.

## Commands

### Backend (.NET)

```bash
dotnet build RestaurantPos.slnx
dotnet test RestaurantPos.slnx
dotnet test tests/RestaurantPos.Api.Tests --filter "FullyQualifiedName~CheckoutE2ETests"   # single class/test

# Run the API locally (port 5000 is taken by AirPlay on macOS; iOS app defaults to 5080)
ASPNETCORE_ENVIRONMENT=Development ASPNETCORE_URLS=http://0.0.0.0:5080 \
Jwt__Secret="SuperSecretKeyForRestaurantPosSystemThatIsAtLeast32BytesLong!" \
dotnet run --project src/RestaurantPos.Api
```

`Directory.Build.props` sets `TreatWarningsAsErrors` + `EnforceCodeStyleInBuild` + `AnalysisLevel=latest-recommended`, so any analyzer or `.editorconfig` style violation fails the build. Run `dotnet format RestaurantPos.slnx` before building if unsure. It currently also reformats ~5 unrelated files (pre-existing drift): revert those.

Demo PINs (seeded): `1234` manager, `2468` waiter, `5678` kitchen, `9999` admin. `ASPNETCORE_ENVIRONMENT=Development dotnet run --project src/RestaurantPos.Api -- --seed-test-data` seeds richer data (see also `scripts/seed_production_test_data.sh`).

### iOS

```bash
cd ios && xcodegen generate      # .xcodeproj is generated from project.yml — edit project.yml, never the .xcodeproj
./scripts/test.sh unit           # PosKit Swift Testing, ~1 s
./scripts/test.sh ui             # XCUITest on iPad simulator, ~8 min
POS_SERVER_URL=http://localhost:5080 ./scripts/test.sh ui   # + PairingUITests against the real .NET API (skipped without it)
POS_API_URL=http://localhost:5080 ./scripts/test.sh contract   # live flow against the real .NET API
cd Packages/PosKit && swift test --filter <TestName>           # single unit test
```

Test-only launch args: `-UITestMode` (demo SQLite database in memory, no server), `-UITestPaired` (start already paired), `-UITestPin 1234`, `-UITestSection <Router.Section>` (ex. `floor`, `kitchen`, `fiscal`, `admin`, `bookings`, `menu`, `takings`), `-UITestHappyHour`, `-UITestLocal` (mode autonome, base SQLite en mémoire avec données de démonstration), `-UITestLocalBlank` (mode autonome vierge : première configuration), `-UITestModeChoice` (écran « Serveur / Autonome »).

### Web E2E (Playwright)

```bash
cd tests/RestaurantPos.Web.E2ETests
POS_WEB_URL=http://localhost:5080 npm test                  # default baseURL is :5000
npx playwright test tests/split-bill.spec.ts --project='iPad Pro 11'   # single spec
```

Requires the API running. Tests run serially (`workers: 1`) because they share server state.

## Backend architecture

- **Layering:** `Domain` (entities, `Money`, enums) ← `Application` (service interfaces in `Common/Interfaces`, DTOs) ← `Infrastructure` (EF Core `AppDbContext`, service implementations in `Services/`, `Security/`, `Printing/`) ← `Api`. There is no MediatR. Endpoints are Minimal API groups in `Api/Endpoints/*Endpoints.cs` that call the injected `I*Service` interfaces directly. All DI registration happens in `Program.cs`.
- **Schema management:** there are no EF migrations. `Program.cs` calls `EnsureCreated()` and then runs idempotent raw SQL (`ALTER TABLE ... ADD COLUMN` / `CREATE TABLE IF NOT EXISTS ...`) through `ApplySchema(db, log, sql)` for columns and tables added later; a failing statement is logged (`SchemaLogMessages`), not swallowed. When you add a column or entity, add the matching `ApplySchema` call there too. Otherwise existing SQLite databases won't get the change. There is no EF InMemory provider: the `Testing` environment runs on a temporary SQLite file per `PosApiApplicationFactory` (same schema block and triggers), and unit tests use `TestDb.Connection(name)` (SQLite `:memory:` with production schema and triggers; `TestDb.DropAppendOnlyTriggers` only to simulate tampering). `DateTimeOffset` columns are stored as UTC text (`AppDbContext.ConfigureConventions`) so SQLite can compare and sort them.
- **Money:** amounts are integer cents (`Domain/ValueObjects/Money.cs`). Never use `float`/`double` for money. The iOS `PosKit` rounds the same way as .NET's `Money.FromDecimal` and uses the same split-to-the-cent rules. Any change to rounding must be made on both sides.
- **NF525 fiscal chains & immutability:** Five cryptographically chained entities (`FiscalReceipt` per terminal, `DailyFiscalClosure` per terminal, `TechnicalJournalEntry` globally, `FiscalPeriodClosure` per terminal/type, and `FiscalArchive` globally) all chain SHA-256 signatures starting from `GenesisHash` (`GENESIS_` followed by 64 zeros). Field order and formatting are strict (see `docs/fiscal.md`). Immutability is enforced at the EF Core level via `FiscalImmutabilityInterceptor` (`Modified` or `Deleted` states throw `InvalidOperationException`). Corrections are strictly append-only: voids create a new signed `FiscalReceipt` with negative amounts linked to the original through `VoidedReceiptId` (`IsVoid` is obsolete and never written; the historical original receipt is never updated or deleted) and log a `RECEIPT_VOIDED` JET entry. Reprints/duplicatas increment `DuplicateNumber` and enforce the « DUPLICATA n°N » mention and JET audit.
- **Realtime:** SignalR hubs at `/hubs/pos` (`PosHub`, typed `IPosHubClient`) and `/hubs/kitchen` (`KitchenHub`). Endpoints broadcast through `IHubContext` after mutations (e.g. `OnGridLayoutUpdated`). Both the web and iOS clients subscribe to these event names, so renaming one breaks both clients. `PosHub` is `[Authorize]`: the web client opens a second connection to `/hubs/pos` (token via `accessTokenFactory`, after login) besides `/hubs/kitchen`. `OnPrinterStatusChanged(printerId, printerName, isOnline, pendingCount)` is broadcast on `/hubs/pos`.
- **Printing:** `PrintDispatcher` enqueues `PrintJobs` after payment / kitchen send (never fails the business operation; `printQueued: false` if no printer resolved); `PrintWorker` (not registered in `Testing`) renders them as raster ESC/POS (`Infrastructure/Printing/`) and sends over TCP 9100. Station resolution: item → product → category → `HOT_KITCHEN`; clients send a null station for products without their own; category PUT: null/omitted = unchanged, `""` = clear. See `docs/impression.md`.
- **Backup:** same behaviour as the iPad (`LocalBackupService`). `BackupService` (singleton, one backup at a time) does the work; `GET /api/backup/status` and `POST /api/backup/run` (manager/admin) feed the web tab Paramétrage → Sauvegarde and the iPad section Réseau & terminal (`ServerBackupSection`, server mode only). `DatabaseBackupWorker` (not registered in `Testing`) checks hourly and backs up when the last `BACKUP_COMPLETED` JET entry is older than 24 h (or missing, so at first start): encrypted `pos-backup-<UTC>.posbak` (same `.posbak` format as the iPad, `BackupCrypto`), 14 kept, in `Backup:Path` (`backups/`). Needs `Backup:Passphrase` (env `Backup__Passphrase`, 8 chars min); without it nothing runs (startup warning). Results go to the JET (`BACKUP_COMPLETED` / `BACKUP_FAILED`, one failure entry per streak). Restore: stop the API, `Backup__Passphrase=… dotnet run --project src/RestaurantPos.Api -- --restore-backup <file.posbak> --to <new.db>` (refuses an existing destination, verifies the fiscal chains, leaves nothing on failure), then swap `new.db` with `restaurantpos.db` (delete `-wal`/`-shm`). The backup lives on the same disk by default: point `Backup:Path` to an external drive or a synced folder.
- **Auth:** operator PIN login → JWT (`Security/`), with PIN rate limiting. `Jwt:Secret` is required outside Development. `BonjourAdvertiserService` is a hosted service that announces the server on the LAN.

## Cross-client contract

The web client (`app.js`), the iOS `PosKit/Models` DTOs, and the .NET DTOs/entities are kept in sync by hand. `ios/Packages/PosKit/Tests/PosKitTests/Fixtures` holds captured real API responses that the Swift contract tests decode. When you change an API response shape, update those fixtures and the Swift models. Known quirk: order destination enum is `Takeaway = 0`, `EatIn = 1`, and the server defaults table orders to eat-in, except the `Comptoir` table (direct sales), which defaults to takeaway (`TableManagementService.DestinationForTable`).

Le mode autonome de l'iPad (`LocalPosAPI`, SQLite, `ios/Packages/PosKit/Sources/PosKit/Local/`, terminé : spec `docs/superpowers/specs/2026-10-06-ipad-standalone-design.md`) réimplémente en Swift la logique du backend avec les mêmes tables et colonnes que `AppDbContext`. Les tables `LocalCounters`, `LocalPinFailures` et `LocalPinLockout` (verrouillage des PIN persistant) sont propres à l'iPad et absentes de `AppDbContext`. La colonne `DailyFiscalClosures.CreatedAtUtc` est propre à l'iPad (absente de l'entité .NET, donc de `closures.json`). Les reçus fiscaux (`FiscalReceipts`, `PaymentTenders`, `JournalEntries`) existent depuis le sous-projet 2, avec des triggers SQL d'immuabilité ; sous-projet 3 terminé : 3a clôtures de période, 3b archives, 3c FEC, 3d vérification des chaînes et interface. Le poste autonome est toujours le terminal `T01` : comme le serveur, il ignore le terminal envoyé par le client. `LocalSeedMode.demo` (défaut, tests) amorce comptes et données de démonstration ; une installation réelle utilise `.blank` puis `completeFirstRun`. Toute modification de schéma, de règle métier, de message d'erreur ou d'arrondi côté .NET doit être reportée dans `Local/` (nouvelle migration, jamais de modification d'un script publié) et dans ses tests `Tests/PosKitTests/Local/`.

**Parité .NET/Swift, impression, stock, tableau de bord : détails dans `docs/parite-dotnet-swift.md` (à lire avant de toucher à ces zones).** Caisse, alertes, tendances et résumé de fin de journée : `docs/caisse-alertes.md` (fixtures `cash_reference.json` avec `WRITE_CASH_FIXTURE=1`, `insights_reference.json` avec `WRITE_INSIGHTS_FIXTURE=1`). Règles à retenir :
- Fiscal : `ReceiptLineSelection` (sélection `{orderItemId, quantity, sharedBy}` d'un paiement par article, reçu signé version 3, repris en version 4) est calculé par `LineSelectionQuoting` et son miroir Swift `FiscalReceiptMath.quote` ; toute modification impose de régénérer `line_selection_reference.json`. Toute modification de `FiscalHashing`, `CheckoutPaymentService`, `ExecutePeriodClosureAsync`, `FiscalArchiveService`, `FecExportService`, `FiscalChainVerificationService`, `ReceiptTaxCalculator`, `ReceiptContextBuilder`, `ArchiveNotice` ou des charges utiles du JET impose de régénérer les fixtures (`fiscal_reference.json`, `period_closure_reference.json`, `archive_reference.json`, `fec_reference.json`, avec `WRITE_*_FIXTURE=1`) et de reporter le changement dans `ios/Packages/PosKit/Sources/PosKit/Local/` (nouvelle migration, jamais de modification d'un script publié).
- Impression : modification de `TicketDocumentBuilder`, `EscPosTextRenderer`, `PrintDispatcher`, `PrintQueueProcessor`, `PrintJob`, `ReportPrintDataService` ou des `.resx` imposent de régénérer `ticket_document_reference.json` / `report_print_data_reference.json` et de reporter dans `Local/` et `Printing/`. Aucun vrai transport d'imprimante en test UI.
- Stock : `RecipeCostCalculator`, `RecipeExpander`, `StockConsumption`, `StockService`, ticket cuisine imposent de régénérer `recipe_cost_reference.json` / `stock_day_reference.json` (voir `docs/stock.md`). Réglages du stock via `/api/stock/settings`, pas `/api/settings`.
- Fixtures `reservations_*`, `menu_analysis`, `products_with_cost`, `takings*` sont capturées sur l'API .NET : à recapturer si les DTO changent.
- Les migrations de `Local/` vont jusqu'à V22 (cumul de l'exercice sur le Z : `DailyFiscalClosures.FiscalYearTotalCents`, Z signé en version 3 ; V21 : siège par ligne : `OrderItems.SeatNumber`, `KitchenTicketItems.SeatNumber` ; V20 : reçus version 4 : `DiscountAmountCents` par ligne, remise en montant par article ; V19 : reçus version 3 : `PaidQuantity` et `SharedBy` par ligne, paiement par article ; V18 : reçus version 2 : `FiscalReceiptLines`, `ContextJson`, `HashVersion` ; V17 : annulation d'une ligne envoyée : `OrderLineVoids`, `KitchenTicketItems.OrderItemId` / `CancelledQuantity` ; V16 : caisse et alertes, spec 024). Le poste autonome est le terminal `T01`.

Line void (`POST /api/orders/{orderId}/items/{itemId}/void`) takes an optional `Idempotency-Key` header (one UUID per user intent, reused on retry; successes kept 7 days in `OrderLineVoidRequests`); reuse that convention for any other mutation that needs deduplication. `POST /api/checkout/pay`, `/api/orders/counter/checkout`, `/api/tables/{n}/items`, `/api/hotel/room-charge` and `/api/checkout/void/{id}` use the same header through `IdempotencyFilter<TRequest>` (table `IdempotentRequests`; add it with `.AddEndpointFilter<IdempotencyFilter<…>>()` after the device filter). Order discount and comp are idempotent by nature (they set a value), so they have no key.

Receipt-writing routes (`POST /api/checkout/pay`, `/api/checkout/void/{id}`, `/api/orders/counter/checkout`, `/api/sync/receipt`) require a paired device: header `X-Device-Token`, obtained from `POST /api/devices/pair` with a code generated in the back-office (Gestion → Appareils). The server takes `terminalId` from the device (`T01`, `T02`…) and ignores the body's. A missing, unknown or revoked token returns `401 {"code":"device_not_paired"}`; both clients then show their pairing UI. The server announces itself over Bonjour as `_restaurantpos._tcp` (name = `Discovery:ServerName`). A receipt can only be voided from the device that issued it (the void is written into that device's chain); receipts issued before pairing (`POS_A`, `POS_MAIN_TERM`…) cannot be voided through the API.

## iOS architecture (summary)

All logic lives in the `PosKit` Swift package (Core math, Codable models, `PosAPI` protocol + `HTTPPosAPI`, minimal SignalR client, `@Observable` stores). SwiftUI views in `RestaurantPOS/` only talk to stores, never to the network. There is no in-memory backend: `-UITestMode` runs on `LocalPosAPI` (SQLite `:memory:` with demo data, also as the "server" in server mode; pairing and server backup are server-only and unsupported there), and store tests use `SpyPosAPI` (test target: a real `LocalPosAPI` behind a layer that records calls and idempotency keys, injects latency, errors and lost responses, and replays a known key like `IdempotencyFilter`). The server API only *appends* order lines, so the iPad keeps a local draft ticket and sends it only on kitchen send, payment, discount, hold, transfer, or table change.

## Spec workflow

Features are specified with spec-kit (`.specify/`, `specs/NNN-*/` with spec/plan/tasks). The speckit skills are in `.agents/skills/`.

## Git & PRs
- `gh` CLI may not be installed and the GitHub MCP connector may be offline or misauthenticated. Check once with `which gh` and an MCP ping before trying to open a PR. If neither works, push the branch and output a ready-to-paste PR title and body plus the compare URL. Do not retry repeatedly.
- Unless told otherwise, commit directly to the branch the user names. If the user says 'commit to main', do not create a new branch.
- After merging a branch into main, ask whether to delete the merged local and remote branches.
## iPad app
- The canonical iPad POS app is the native SwiftUI app using the PosKit package (not MAUI or Flutter). When merging branches, keep its existing design. Ask before choosing between competing app versions.
- Device pairing requires a code-signed build. Never build with CODE_SIGNING_ALLOWED=NO when testing pairing or discovery.
- To run in the simulator (from `ios/`, skill `/sim` does it all): `xcodegen generate && xcodebuild -project RestaurantPOS.xcodeproj -scheme RestaurantPOS -destination 'platform=iOS Simulator,id=<udid de « iPad Pro 13-inch (M5) »>' -derivedDataPath build/DerivedData CODE_SIGNING_ALLOWED=NO build`, puis `xcrun simctl install <udid> build/DerivedData/Build/Products/Debug-iphonesimulator/RestaurantPOS.app` et `xcrun simctl launch <udid> com.restaurantpos.ipad [-UITestMode -UITestPaired -UITestPin 1234 -UITestSection bookings]` (`xcrun simctl list devices available` donne l'UDID). Une capture : `xcrun simctl io <udid> screenshot out.png`. Les réglages d'apparence mémorisés survivent à une réinstallation sans `xcrun simctl uninstall`.
- Avoid type names that collide with SwiftUI or Foundation (e.g. Category, GridLayout). Break up large SwiftUI view bodies to avoid type-checker timeouts.
## Plan execution
- When executing a multi-task plan, update `docs/plans/<plan>-progress.md` after each task, recording the task status, the test counts (.NET / PosKit / web) and any open review findings. Then a session cut off by usage limits can resume from that file.
- For each task, run the full test suite before marking it done. Common review findings to self-check: XSS escaping in web output, auth tokens on SignalR hubs, DbContext lifetime and scoping, and i18n key naming consistency (FR/EN/AR, Arabic digits).