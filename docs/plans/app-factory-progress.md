# App factory : avancement

Branche `chore/app-factory`. Un commit par étape. Suite complète lancée avant chaque commit :
`dotnet build` + `dotnet test RestaurantPos.slnx`, puis `ios/scripts/test.sh unit` (PosKit + PosPrinters).

| Étape | Statut | .NET (Domain / Infra / Api) | PosKit / PosPrinters | Web E2E |
|---|---|---|---|---|
| 0. Référence (main à jour) | ✔ | vert | 951 / 41 | non lancé |
| 1. CI réparée | ✔ | 109 / 609 / 617 | 951 / 41 | non lancé (workflow créé) |
| 2. Revue selon le risque | ✔ | 109 / 609 / 617 | 951 (1 instable) / 41 | non lancé |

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

## Points ouverts

- **Test instable (déjà présent sur main)** : `LANPrinterTransportTests` « adresse non joignable : connectTimeout rapide » dépasse 30 s dans la suite complète sous charge (machine à charge ~12), passe en 0,3 s seul. Un test API a aussi échoué une fois puis est repassé (617/617). Non corrigé : hors périmètre.
- **Crash ponctuel de l'hôte de tests .NET** : une exécution de `RestaurantPos.Api.Tests` s'est arrêtée à 307/617 (code 1, sans échec listé) ; trois relances complètes vertes, `--blame-crash` sans dump. À surveiller en CI.
- Les workflows n'ont pas encore tourné sur GitHub : le premier passage dira si `macos-15` + Xcode `latest-stable` compile PosKit (développé avec Xcode 26.6).
