# App factory : avancement

Branche `chore/app-factory`. Un commit par étape. Suite complète lancée avant chaque commit :
`dotnet build` + `dotnet test RestaurantPos.slnx`, puis `ios/scripts/test.sh unit` (PosKit + PosPrinters).

| Étape | Statut | .NET (Domain / Infra / Api) | PosKit / PosPrinters | Web E2E |
|---|---|---|---|---|
| 0. Référence (main à jour) | ✔ | vert | 951 / 41 | non lancé |
| 1. CI réparée | ✔ | 109 / 609 / 617 | 951 / 41 | non lancé (workflow créé) |
| 2. Revue selon le risque | ✔ | 109 / 609 / 617 | 951 (1 instable) / 41 | non lancé |
| 3. Mémoire triée | ✔ | 109 / 609 / 617 | 951 (1 instable) / 41 | non lancé |
| 4. Règles des agents | ✔ | 109 / 609 / 617 | 951 / 41 (tout vert) | non lancé |
| 5. Sécurité | ✔ | 109 / 609 / 631 (+14), voir instabilité | 951 / 41 (tout vert) | non lancé |

## Étape 1 : CI

- `ios.yml` : chemins `ios/Packages/PosKit`, tests UI par `ios/scripts/test.sh ui` (installe `xcodegen`, prend le premier simulateur iPad du runner, rapport `ios/build/test-results/ui.xcresult`).
- **Écart à la demande** : PosKit importe CryptoKit, CommonCrypto, Network, Security et SQLite3, il ne compile pas sous Linux. Les jobs `poskit` et `live-contract` passent donc sur `macos-15` ; le `docker run swift:6.1-noble` du contrat live est remplacé par `swift test --package-path ios/Packages/PosKit --filter LiveAPI` (pas de Docker sur les runners macOS).
- `dotnet.yml` : build + tests sur push et PR. Les tests de fixtures (`*ReferenceFixtureTests`, `ReportPrintDataReferenceFixtureTests`, `StockDaySimulationTests`) sont dans la solution et comparent sans variable `WRITE_*` : aucune étape dédiée nécessaire. `TZ=Europe/Paris` pour les tickets.
- `web-e2e.yml` : API démarrée comme `live-contract`, attente de `/api/health`, puis Playwright (`iPad Pro 11`, WebKit).
- `actionlint` : aucun avertissement.

## Étape 2 : revue selon le risque

- `.github/CODEOWNERS` : revue de `@oussamamohamed` sur le fiscal (.NET, fichier par fichier), `Money` et ses miroirs Swift, `Local/`, `Printing/` (.NET et Swift), `Program.cs` et `AppDbContext.cs`, `Security/` (Api et Infrastructure), appairage, idempotence, `BackupCrypto`, fixtures `*_reference.json`, et `.github/`, `CLAUDE.md`, constitution.
- `.github/pull_request_template.md` : checklist parité, fixtures, migration `Local/` ajoutée, `ApplySchema`, i18n FR/EN/AR, tests.
- `risk-label.yml` : même périmètre en regex ; pose `revue-humaine` ou `auto-merge-ok` (crée les labels au besoin). Liste paginée avec l'ancien chemin des renommages ; liste incomplète ou erreur d'API → `revue-humaine` (prudent par défaut, suite à la revue de sécurité automatique). Motif testé en local.

## Étape 3 : mémoire triée

- `CLAUDE.md` : 18,3 Ko → ~4,2 Ko (rôle du projet, commandes, 8 règles d'or, index « où lire quoi », règle des leçons, Git/PR, exécution de plan). Le secret JWT de dev n'y figure plus.
- Détail déplacé dans `docs/architecture-backend.md` (vue d'ensemble, build, tests, couches, schéma, argent, NF525, temps réel, impression, sauvegarde, auth, contrat, idempotence, appairage, fixtures), `docs/ios.md` (architecture PosKit, commandes, arguments `-UITest*`, simulateur, appairage signé) et `docs/historique-migrations.md` (règles du mode autonome, sous-projets 1 à 4, migrations V1 à V22).
- Contrôle : les 245 identifiants entre accents graves de l'ancien `CLAUDE.md` ont été cherchés dans les nouveaux fichiers ; tous présents, sauf 3 reformulés (commande de restauration traduite, commande `xcodebuild` coupée en lignes).
- Fusionné : la règle « parité » de l'ancien `CLAUDE.md` (paragraphe mode autonome + « Règles à retenir ») et celle de `docs/parite-dotnet-swift.md` sont résumées en une règle d'or (n° 3), le détail reste dans `architecture-backend.md` § Fixtures ; les deux paragraphes « iPad app » (app canonique, appairage signé) sont fusionnés dans `docs/ios.md` § Architecture et Simulateur et résumés dans `CLAUDE.md` § Git et PR.
- `docs/lessons.md` : 8 leçons datées, chacune avec un commit ou un test.
- 23 avancements de plans terminés archivés (`git mv` vers `docs/plans/archive/`) ; restent actifs : `stock` (tâches à faire), `sieges-suite-active` (XCUITest non exécutée), `ipad-orientations` (contrôle sur iPad réel), `app-factory`. Liens mis à jour dans 26 docs et specs.

## Étape 4 : règles des agents

- `docs/agents-workflow.md` : file = issues GitHub via `speckit-taskstoissues` ; 1 agent = 1 worktree = 1 zone (table des zones) ; 2 agents au maximum ; jamais deux sur `app.js` ni sur le fiscal ; 2 tentatives puis issue avec diagnostic ; une PR par tâche. Indexé dans `CLAUDE.md`.
- Plan de découpage de `app.js` en modules ES natifs, 5 phases, un module par PR (non commencé). Plages de lignes approximatives.

## Étape 5 : sécurité

Constats avant correction (`Program.cs`) :
- En Production, le secret de dev publié dans l'ancien `CLAUDE.md` était **accepté** ; un secret court aussi. Seuls « vide » et le préfixe `ProdSecretKey` étaient refusés, et ce contrôle était dans le configurateur paresseux de `AddJwtBearer` : il ne jouait qu'à la première requête authentifiée, pas au démarrage.
- Un build **Debug** lancé dans un autre environnement que Development amorçait les PIN de démo (`#if DEBUG` sans condition d'environnement). Le seed CLI et `/api/admin/seed-test-data` étaient déjà réservés à Development/Testing.

Corrections :
- `Program.JwtSecretProblem` : absent, moins de 32 octets, préfixe `ProdSecretKey` ou secret publié (liste des 5 secrets d'exemple vus dans le dépôt et son historique) → `InvalidOperationException` **avant** `Build()`, hors Development/Testing.
- `Program.ShouldSeedDemoData` : démo seulement en Development/Testing d'un build Debug ; sinon `BootstrapAdminAsync`.
- `ProductionStartupGuardTests` (14 cas, dont un démarrage réel en Production refusé) ; rouges avant, verts après. Build Release vérifié.
- `docs/installation.md` et `docs/architecture-backend.md` mis à jour.

Historique Git (`git log --all -p`, sans réécriture) :
- Seul fichier `appsettings*` / `.env` jamais commité : `appsettings.Production.json`, qui contenait `ProdSecretKeyForRestaurantPosSystem2026AtLeast32BytesLong!` (commit `e5700fd`, 2026-09-14), vidé par `928f44f` (2026-10-12). Préfixe désormais refusé.
- Secrets JWT d'exemple dans l'historique : `SuperSecretKeyForRestaurantPosSystemThatIsAtLeast32BytesLong!`, `SuperSecretKeyForPOSRestaurant2026SecureDevKey!`, `CiContractTestsSecretKey_AtLeast32BytesLong!`, `UneCleDeTestDAuMoins32CaracteresIci!` : tous refusés hors Development/Testing.
- Aucune clé réelle trouvée (Stripe live, clé privée PEM, AWS, jeton GitHub ou Slack, clé Google) ; les `rk_live_51abc` sont des faux dans des tests.

## Points ouverts

- **Test instable (déjà présent sur main)** : `LANPrinterTransportTests` « adresse non joignable : connectTimeout rapide » dépasse 30 s dans la suite complète sous charge (machine à charge ~12), passe en 0,3 s seul. Un test API a aussi échoué une fois puis est repassé (617/617). Non corrigé : hors périmètre.
- **Tests API instables (préexistant)** : `ObjectDisposedException` sur `SQLitePCL.sqlite3` et `UNIQUE constraint failed: DiningTables.TableNumber`, 0 à 3 échecs selon la passe, sur des tests différents (ex. `ReservationApiTests.Seating_opens_the_table…`). Reproduit **sans** le nouveau test (2 échecs sur 3 passes). Piste : fabriques parallèles et `SqliteConnection.ClearAllPools()` global dans `PosApiApplicationFactory.Dispose`, depuis le passage à SQLite partout (`33e89e4`). Non corrigé (hors périmètre).
- **Crash ponctuel de l'hôte de tests .NET** : une exécution de `RestaurantPos.Api.Tests` s'est arrêtée à 307/617 (code 1, sans échec listé) ; trois relances complètes vertes, `--blame-crash` sans dump. À surveiller en CI.
- `.specify/memory/constitution.md` dit encore que `Testing` utilise EF InMemory (faux depuis `33e89e4`) : à amender (procédure d'amendement de la constitution, hors périmètre).
- Les workflows n'ont pas encore tourné sur GitHub : le premier passage dira si `macos-15` + Xcode `latest-stable` compile PosKit (développé avec Xcode 26.6).
