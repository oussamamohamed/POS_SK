# Mode autonome iPad : historique des migrations et des sous-projets

Extrait de `CLAUDE.md` (déplacé pour alléger le contexte). Code : `ios/Packages/PosKit/Sources/PosKit/Local/` (`LocalMigrator.steps`, un fichier `LocalSchemaVnn.swift` par version).

## Règles

- Le mode autonome (`LocalPosAPI`, SQLite) réimplémente en Swift la logique du backend avec les mêmes tables et colonnes que `AppDbContext`. Spec : `docs/superpowers/specs/2026-10-06-ipad-standalone-design.md` (terminée).
- **Une migration publiée ne se modifie jamais** : tout changement de schéma, de règle métier, de message d'erreur ou d'arrondi côté .NET se reporte dans `Local/` par une **nouvelle** migration, avec ses tests dans `Tests/PosKitTests/Local/`.
- Propres à l'iPad (absentes de `AppDbContext`) : tables `LocalCounters`, `LocalPinFailures`, `LocalPinLockout` (verrouillage des PIN persistant) ; colonne `DailyFiscalClosures.CreatedAtUtc` (donc absente de `closures.json`) ; colonnes `PrinterConfigurations.TransportKind` et `DeviceIdentifier` (V10).
- Le poste autonome est toujours le terminal `T01` : comme le serveur, il ignore le terminal envoyé par le client.
- `LocalSeedMode.demo` (défaut, tests) amorce comptes et données de démonstration ; une installation réelle utilise `.blank` puis `completeFirstRun`.

## Sous-projets (tous terminés)

| Sous-projet | Contenu | Avancement archivé |
|---|---|---|
| 1 Socle local (1a–1e) | enveloppe SQLite, schéma, commandes, paiements, attentes, horloge, terminal `T01`, choix du mode | `docs/plans/archive/ipad-standalone-1*-progress.md` |
| 2 Fiscal NF525 | `FiscalReceipts`, `PaymentTenders`, `JournalEntries` avec triggers SQL d'immuabilité ; `FiscalHashing` et `FiscalReceiptMath` rejouent `fiscal_reference.json` | `ipad-standalone-2-progress.md` |
| 3 Clôtures et archives | 3a clôtures de période, 3b archives, 3c FEC, 3d vérification des chaînes et interface ; journée simulée rejouée (`LocalDaySimulationTests`) | `ipad-standalone-3*-progress.md` |
| 4 Impression | 4a document et rendu des tickets, 4b file d'impression et moteur, 4c imprimantes Star et Epson (`PosPrinters`), 4d écran Imprimantes | `ipad-standalone-4*-progress.md` |

## Migrations

| Version | Contenu |
|---|---|
| V1 | Socle : tables nommées d'après les `DbSet` de `AppDbContext` (Guid = TEXT majuscules, Money = INTEGER centimes, decimal = TEXT, DateTimeOffset = TEXT ISO 8601 UTC, enum = INTEGER) |
| V2 | Commandes de salle, cuisine, journaux de transfert et d'audit des remises |
| V3 | Mise en attente, avoirs, chambres d'hôtel, `LocalCounters`, `NonFiscalPayments` (provisoire, remplacé en V5) |
| V4 | Imprimantes (configuration), Happy Hour, `LocalPinFailures` et `LocalPinLockout` (verrous de PIN persistants) |
| V5 | Chaîne fiscale NF525 (`FiscalReceipts`, `PaymentTenders`, `JournalEntries` = JET) et triggers d'immuabilité |
| V6 | `FiscalReceipts.HtBreakdownJson` (HT par taux, non signé, posé à l'INSERT) |
| V7 | Clôtures journalières Z (`DailyFiscalClosures`) |
| V8 | Clôtures de période (`PeriodClosures`) |
| V9 | Archives fiscales (`FiscalArchives`, chaîne globale) |
| V10 | File d'impression `PrintJobs` ; `TransportKind` / `DeviceIdentifier` sur `PrinterConfigurations` |
| V11 | `Products.Cost` et `Reservations` (analyse du menu, réservations) |
| V12 | `Reservations.QuoteMinutes` (attente annoncée) |
| V13 | Allergènes et rupture automatique des produits (spec 023) |
| V14 | Ingrédients et fiches techniques (spec 023, lot B) |
| V15 | Mouvements de stock (ajout seul), ajustements de modificateurs, réglages du stock (spec 023, lot C) |
| V16 | Caisse et alertes (spec 024) |
| V17 | Annulation d'une ligne envoyée : `OrderLineVoids`, `KitchenTicketItems.OrderItemId` / `CancelledQuantity` |
| V18 | Reçus version 2 : `FiscalReceiptLines`, `ContextJson`, `HashVersion` |
| V19 | Reçus version 3 : `PaidQuantity` et `SharedBy` par ligne (paiement par article) |
| V20 | Reçus version 4 : `DiscountAmountCents` par ligne (remise en montant par article) |
| V21 | Siège par ligne : `OrderItems.SeatNumber`, `KitchenTicketItems.SeatNumber` |
| V22 | Cumul de l'exercice sur le Z : `DailyFiscalClosures.FiscalYearTotalCents`, Z signé en version 3 |
