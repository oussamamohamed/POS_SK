# Export CSV des ventes — plan

> **For agentic workers:** REQUIRED SUB-SKILL: superpowers:executing-plans (exécution en session).

**Goal:** exporter les ventes en écritures comptables CSV, une par jour (serveur, web, iPad autonome).

**Architecture:** `FecExportService` et `LocalFecWriter` produisent déjà les lignes comptables par reçu ; on les extrait en une fonction commune au FEC et au CSV, qui les cumule par (jour local, compte).

**Tech Stack:** .NET 10, JS sans framework, Swift 6 / PosKit.

**Spec:** `docs/superpowers/specs/2026-12-08-export-csv-ventes-design.md`

## Global Constraints

- En-tête `Date;Journal;Pièce;Compte;Libellé;Débit;Crédit`, BOM UTF-8, CRLF, `;`, virgule décimale, date `JJ/MM/AAAA`, journal `VT`, pièce `VT` + `AAAAMMJJ`.
- Solde par jour et compte ; ligne nulle omise ; tri par jour puis numéro de compte.
- Nom `ventes-AAAAMMJJ-AAAAMMJJ.csv` ; JET `SALES_CSV_EXPORTED` charge `{From, To, FileName}` (dates `AAAA-MM-JJ`, après remise en ordre).
- `fec_reference.json` ne change pas.

## Review Focus

- Vente après minuit local : jour local (fixture).
- Vente et annulation le même jour : aucune ligne (test dédié).
- Dates inversées : remises en ordre (fixture).
- Débit = crédit chaque jour pour des reçus conformes (test).
- Serveur dont la locale écrit autrement les nombres : virgule quand même (formatage invariant, couvert par la fixture).

## Task 1 : .NET

**Files:** `IFecExportService.cs`, `FecExportService.cs`, `FiscalEndpoints.cs`, `JournalEventTypes.cs` ; test `FecReferenceFixtureTests.cs` ; fixture `sales_csv_reference.json`.

**Produces:** `Task<FecExportResult> GenerateSalesCsvAsync(DateOnly from, DateOnly to, CancellationToken)` ; `GET /api/fiscal/sales-csv?from&to`.

- [ ] Tests (mêmes reçus que le FEC, `TZ=Europe/Paris`) : fixture `{exports:[{name,from,to,fileName,csvText,csvBase64}]}` ; débit = crédit par jour (hors reçu 11) ; vente + annulation même jour → en-tête seul. Échec attendu.
- [ ] Extraire les lignes par reçu, implémenter le CSV, l'endpoint (JET) ; `WRITE_SALES_CSV_FIXTURE=1` pour écrire la fixture ; la relire à la main.
- [ ] `dotnet test RestaurantPos.slnx` vert, `fec_reference.json` inchangée. Commit.

## Task 2 : web

**Files:** `index.html`, `app.js`, `i18n/{fr,en,ar}.json` ; test `tests/RestaurantPos.Web.E2ETests`.

- [ ] Test Playwright : le bouton `#btnExportSalesCsv` télécharge `ventes-*.csv`. Échec attendu.
- [ ] Bouton à côté du FEC, mêmes dates, libellé JET. Test vert. Commit.

## Task 3 : iPad

**Files:** `PosAPI.swift`, `HTTPPosAPI.swift`, `InMemoryPosAPI.swift`, `LocalPosAPI+Fec.swift`, `LocalFecExporter.swift`, `LocalFecWriter`, `LocalJournalEvents.swift`, `OperationsStores.swift`, `FiscalArchiveCards.swift`, `Localizable.xcstrings` ; tests `LocalFecReferenceTests.swift`, `LocalFecAPITests.swift`.

**Produces:** `exportSalesCsv(from: Date, to: Date) -> (fileName: String, data: Data)`.

- [ ] Tests : parité octet pour octet avec `sales_csv_reference.json` en `Europe/Paris` ; JET écrit, refusé au non-responsable. Échec attendu.
- [ ] Implémenter, bouton `fec.salesCsv` dans `FecExportCard`.
- [ ] `./scripts/test.sh unit` vert, build iPad, capture de la carte. Commit.
