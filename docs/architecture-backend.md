# Architecture du backend et contrat entre clients

Extrait de `CLAUDE.md` (déplacé pour alléger le contexte). Le code reste la source de vérité.

## Vue d'ensemble

- **`src/`** : backend .NET 10 ASP.NET Core (`RestaurantPos.slnx`) : Domain / Application / Infrastructure / Api.
- **`src/RestaurantPos.Api/wwwroot/`** : client web tactile en JS sans framework (`app.js`, un seul gros fichier), servi en fichiers statiques par l'API. Le processus de l'API est le serveur local du restaurant : iPads et navigateurs du réseau local le joignent par IP ou Bonjour, et le client web a la même origine que l'API. C'est pourquoi il n'y a pas de politique CORS : n'en ajoutez pas, sauf si un client est hébergé sur une autre origine.
- **`ios/`** : client iPad natif SwiftUI (voir `docs/ios.md`).
- Le client .NET MAUI a été supprimé. `PLAN.md` mentionne encore MAUI, MediatR/CQRS et PostgreSQL ; le code n'utilise rien de cela (services simples et SQLite). Le code fait foi.
- Docs, specs (`specs/`), commentaires et textes d'interface surtout en français. Installation et déploiement dans toutes les configurations : `docs/installation.md`.

## Build

`Directory.Build.props` active `TreatWarningsAsErrors`, `EnforceCodeStyleInBuild` et `AnalysisLevel=latest-recommended` : toute violation d'analyseur ou de `.editorconfig` casse le build. Lancer `dotnet format RestaurantPos.slnx` avant de compiler en cas de doute ; il reformate aussi ~5 fichiers sans rapport (dérive préexistante) : annuler ces changements-là.

Lancer l'API en local (le port 5000 est pris par AirPlay sous macOS ; l'app iOS vise 5080 par défaut) :

```bash
ASPNETCORE_ENVIRONMENT=Development ASPNETCORE_URLS=http://0.0.0.0:5080 \
Jwt__Secret="<au moins 32 octets, propre à votre machine>" \
dotnet run --project src/RestaurantPos.Api
```

PIN de démonstration (amorcés en Development et Testing seulement) : `1234` manager, `2468` serveur, `5678` cuisine, `9999` admin. `ASPNETCORE_ENVIRONMENT=Development dotnet run --project src/RestaurantPos.Api -- --seed-test-data` amorce des données plus riches (voir aussi `scripts/seed_production_test_data.sh`).

## Tests

```bash
dotnet test tests/RestaurantPos.Api.Tests --filter "FullyQualifiedName~CheckoutE2ETests"   # une classe ou un test
cd tests/RestaurantPos.Web.E2ETests
POS_WEB_URL=http://localhost:5080 npm test                  # baseURL par défaut : :5000
npx playwright test tests/split-bill.spec.ts --project='iPad Pro 11'   # une seule spec
```

Les tests Playwright exigent l'API lancée et tournent en série (`workers: 1`) car ils partagent l'état du serveur.

## Couches

`Domain` (entités, `Money`, énumérations) ← `Application` (interfaces de service dans `Common/Interfaces`, DTO) ← `Infrastructure` (EF Core `AppDbContext`, implémentations dans `Services/`, `Security/`, `Printing/`) ← `Api`. Pas de MediatR : les routes sont des groupes Minimal API dans `Api/Endpoints/*Endpoints.cs` qui appellent directement les interfaces `I*Service` injectées. Toute l'injection de dépendances est dans `Program.cs`.

## Schéma

Pas de migrations EF. `Program.cs` appelle `EnsureCreated()` puis exécute du SQL brut idempotent (`ALTER TABLE ... ADD COLUMN` / `CREATE TABLE IF NOT EXISTS ...`) via `ApplySchema(db, log, sql)` pour les colonnes et tables ajoutées ensuite ; une instruction en échec est journalisée (`SchemaLogMessages`), pas avalée. **Toute nouvelle colonne ou entité exige l'appel `ApplySchema` correspondant**, sinon les bases SQLite existantes ne la reçoivent pas.

Pas de fournisseur EF InMemory : l'environnement `Testing` tourne sur un fichier SQLite temporaire par `PosApiApplicationFactory` (même bloc de schéma et mêmes triggers), et les tests unitaires utilisent `TestDb.Connection(name)` (SQLite `:memory:` avec le schéma et les triggers de production ; `TestDb.DropAppendOnlyTriggers` seulement pour simuler une altération). Les colonnes `DateTimeOffset` sont stockées en texte UTC (`AppDbContext.ConfigureConventions`) pour que SQLite puisse les comparer et les trier.

## Argent

Montants en centimes entiers (`Domain/ValueObjects/Money.cs`). Jamais de `float`/`double` pour l'argent. `PosKit` (iOS) arrondit comme `Money.FromDecimal` (.NET) et applique les mêmes règles de partage au centime. Tout changement d'arrondi se fait des deux côtés.

## Chaînes fiscales NF525 et immuabilité

Cinq entités chaînées (`FiscalReceipt` par terminal, `DailyFiscalClosure` par terminal, `TechnicalJournalEntry` globale, `FiscalPeriodClosure` par terminal et type, `FiscalArchive` globale) chaînent des signatures SHA-256 à partir de `GenesisHash` (`GENESIS_` suivi de 64 zéros). Ordre et format des champs stricts (voir `docs/fiscal.md`). L'immuabilité est imposée par `FiscalImmutabilityInterceptor` (EF Core : un état `Modified` ou `Deleted` lève `InvalidOperationException`) et par des triggers SQL d'ajout seul.

Corrections strictement en ajout : une annulation crée un nouveau `FiscalReceipt` signé aux montants négatifs, lié à l'original par `VoidedReceiptId` (`IsVoid` est obsolète et jamais écrit ; le reçu d'origine n'est jamais modifié ni supprimé), et écrit une entrée JET `RECEIPT_VOIDED`. Les réimpressions (duplicatas) incrémentent `DuplicateNumber`, imposent la mention « DUPLICATA n°N » et sont auditées au JET.

## Temps réel

Hubs SignalR `/hubs/pos` (`PosHub`, typé `IPosHubClient`) et `/hubs/kitchen` (`KitchenHub`). Les routes diffusent via `IHubContext` après une mutation (ex. `OnGridLayoutUpdated`). Les clients web et iOS s'abonnent à ces noms d'événements : en renommer un casse les deux clients. `PosHub` est `[Authorize]` : le client web ouvre une seconde connexion à `/hubs/pos` (jeton via `accessTokenFactory`, après connexion) en plus de `/hubs/kitchen`. `OnPrinterStatusChanged(printerId, printerName, isOnline, pendingCount)` est diffusé sur `/hubs/pos`.

## Impression

`PrintDispatcher` met des `PrintJobs` en file après paiement ou envoi cuisine (ne fait jamais échouer l'opération métier ; `printQueued: false` si aucune imprimante n'est résolue) ; `PrintWorker` (non enregistré en `Testing`) les rend en ESC/POS raster (`Infrastructure/Printing/`) et les envoie en TCP 9100. Résolution du poste : article → produit → catégorie → `HOT_KITCHEN` ; les clients envoient un poste nul pour un produit sans poste propre ; PUT de catégorie : null/absent = inchangé, `""` = effacé. Voir `docs/impression.md`.

## Sauvegarde

Même comportement que l'iPad (`LocalBackupService`). `BackupService` (singleton, une sauvegarde à la fois) fait le travail ; `GET /api/backup/status` et `POST /api/backup/run` (manager/admin) alimentent l'onglet web Paramétrage → Sauvegarde et la section iPad Réseau & terminal (`ServerBackupSection`, mode serveur seulement). `DatabaseBackupWorker` (non enregistré en `Testing`) vérifie toutes les heures et sauvegarde quand la dernière entrée JET `BACKUP_COMPLETED` a plus de 24 h (ou manque, donc au premier démarrage) : `pos-backup-<UTC>.posbak` chiffré (même format `.posbak` que l'iPad, `BackupCrypto`), 14 conservées, dans `Backup:Path` (`backups/`). Exige `Backup:Passphrase` (env `Backup__Passphrase`, 8 caractères minimum) ; sans elle rien ne tourne (avertissement au démarrage). Résultats au JET (`BACKUP_COMPLETED` / `BACKUP_FAILED`, une entrée d'échec par série).

Restauration : arrêter l'API, `Backup__Passphrase=… dotnet run --project src/RestaurantPos.Api -- --restore-backup <fichier.posbak> --to <nouvelle.db>` (refuse une destination existante, vérifie les chaînes fiscales, ne laisse rien en cas d'échec), puis remplacer `restaurantpos.db` par `nouvelle.db` (supprimer `-wal`/`-shm`). La sauvegarde est sur le même disque par défaut : pointer `Backup:Path` vers un disque externe ou un dossier synchronisé.

## Authentification

Connexion opérateur par PIN → JWT (`Security/`), avec limitation des essais de PIN. Hors Development et Testing, l'API refuse de démarrer si `Jwt:Secret` est absent, fait moins de 32 octets ou est un secret publié dans le dépôt (`Program.JwtSecretProblem`, testé par `ProductionStartupGuardTests`). Les données de démonstration (PIN connus) ne sont amorcées qu'en Development et Testing d'un build Debug (`Program.ShouldSeedDemoData`) ; ailleurs, `BootstrapAdminAsync` crée un seul administrateur. `BonjourAdvertiserService` (service hébergé) annonce le serveur sur le réseau local.

## Contrat entre clients

Le client web (`app.js`), les DTO iOS `PosKit/Models` et les DTO/entités .NET sont synchronisés à la main. `ios/Packages/PosKit/Tests/PosKitTests/Fixtures` contient des réponses réelles de l'API capturées que les tests de contrat Swift décodent. Quand la forme d'une réponse change, mettre à jour ces fixtures et les modèles Swift. Particularité : l'énumération de destination d'une commande vaut `Takeaway = 0`, `EatIn = 1` ; le serveur met les commandes de table sur place par défaut, sauf la table `Comptoir` (vente directe), à emporter par défaut (`TableManagementService.DestinationForTable`).

## Idempotence

L'annulation de ligne (`POST /api/orders/{orderId}/items/{itemId}/void`) accepte un en-tête facultatif `Idempotency-Key` (un UUID par intention utilisateur, réutilisé en cas de nouvel essai ; réussites gardées 7 jours dans `OrderLineVoidRequests`) ; reprendre cette convention pour toute autre mutation à dédoublonner. `POST /api/checkout/pay`, `/api/orders/counter/checkout`, `/api/tables/{n}/items`, `/api/hotel/room-charge` et `/api/checkout/void/{id}` utilisent le même en-tête via `IdempotencyFilter<TRequest>` (table `IdempotentRequests` ; l'ajouter avec `.AddEndpointFilter<IdempotencyFilter<…>>()` après le filtre d'appareil). Remise et offert de commande sont idempotents par nature (ils fixent une valeur) : pas de clé.

## Appareil appairé

Les routes qui écrivent un reçu (`POST /api/checkout/pay`, `/api/checkout/void/{id}`, `/api/orders/counter/checkout`, `/api/sync/receipt`) exigent un appareil appairé : en-tête `X-Device-Token`, obtenu par `POST /api/devices/pair` avec un code généré dans le back-office (Gestion → Appareils). Le serveur prend `terminalId` de l'appareil (`T01`, `T02`…) et ignore celui du corps. Un jeton absent, inconnu ou révoqué renvoie `401 {"code":"device_not_paired"}` ; les deux clients affichent alors leur écran d'appairage. Le serveur s'annonce en Bonjour comme `_restaurantpos._tcp` (nom = `Discovery:ServerName`). Un reçu ne peut être annulé que depuis l'appareil qui l'a émis (l'annulation s'écrit dans la chaîne de cet appareil) ; les reçus émis avant l'appairage (`POS_A`, `POS_MAIN_TERM`…) ne peuvent pas être annulés par l'API.

## Fixtures de référence (parité .NET/Swift)

Détails par domaine : `docs/parite-dotnet-swift.md` (à lire avant de toucher au fiscal, à l'impression, au stock ou au tableau de bord). Caisse, alertes, tendances et résumé de fin de journée : `docs/caisse-alertes.md` (`cash_reference.json` avec `WRITE_CASH_FIXTURE=1`, `insights_reference.json` avec `WRITE_INSIGHTS_FIXTURE=1`).

- **Fiscal** : `ReceiptLineSelection` (sélection `{orderItemId, quantity, sharedBy}` d'un paiement par article, reçu signé version 3, repris en version 4) est calculé par `LineSelectionQuoting` et son miroir Swift `FiscalReceiptMath.quote` ; toute modification impose de régénérer `line_selection_reference.json`. Toute modification de `FiscalHashing`, `CheckoutPaymentService`, `ExecutePeriodClosureAsync`, `FiscalArchiveService`, `FecExportService`, `FiscalChainVerificationService`, `ReceiptTaxCalculator`, `ReceiptContextBuilder`, `ArchiveNotice` ou des charges utiles du JET impose de régénérer `fiscal_reference.json`, `period_closure_reference.json`, `archive_reference.json`, `fec_reference.json` (`WRITE_*_FIXTURE=1`) et de reporter le changement dans `ios/Packages/PosKit/Sources/PosKit/Local/` (nouvelle migration, jamais de modification d'un script publié).
- **Impression** : toute modification de `TicketDocumentBuilder`, `EscPosTextRenderer`, `PrintDispatcher`, `PrintQueueProcessor`, `PrintJob`, `ReportPrintDataService` ou des `.resx` impose de régénérer `ticket_document_reference.json` / `report_print_data_reference.json` et de reporter dans `Local/` et `Printing/`. Aucun vrai transport d'imprimante en test UI.
- **Stock** : `RecipeCostCalculator`, `RecipeExpander`, `StockConsumption`, `StockService` et le ticket cuisine imposent de régénérer `recipe_cost_reference.json` / `stock_day_reference.json` (voir `docs/stock.md`). Réglages du stock via `/api/stock/settings`, pas `/api/settings`.
- Les fixtures `reservations_*`, `menu_analysis`, `products_with_cost`, `takings*` sont capturées sur l'API .NET : à recapturer si les DTO changent.
- Les tests `*ReferenceFixtureTests` comparent sans variable d'environnement : ils tournent dans `dotnet test RestaurantPos.slnx` et dans la CI (`.github/workflows/dotnet.yml`).
