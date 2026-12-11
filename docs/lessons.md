# Leçons vérifiées

Une leçon n'entre ici que si un test ou un commit la prouve. Revue mensuelle : supprimer les leçons expirées ou devenues fausses, prolonger les autres. Sources : `docs/revues/`, `docs/plans/archive/*-progress.md`.

| Date | Zone | Règle | Preuve (commit / test) | Expiration |
|---|---|---|---|---|
| 2026-12-10 | Tests .NET | Ne jamais tester sur EF InMemory : SQLite (fichier ou `:memory:`) avec le schéma et les triggers de production. InMemory masquait transactions, triggers et tri des `DateTimeOffset`. | `33e89e4` ; `TestDb.Connection`, `PosApiApplicationFactory` | 2027-06 |
| 2026-12-10 | Tests iPad | Pas de backend en mémoire côté Swift : `-UITestMode` et tests de stores sur `LocalPosAPI` (SQLite), espionné par `SpyPosAPI`. | `5178f15` | 2027-06 |
| 2026-10-28 | Web | Toute donnée affichée via `innerHTML` passe par `escapeHtml` (XSS stockée, revue C2). | `e24961a` ; `tests/xss.spec.ts` | 2027-04 |
| 2026-10-28 | Sécurité | Seed de démonstration et PIN connus réservés à `Development` ; Release crée un seul admin sans PIN connu. | `f50528c`, `b68d7aa` ; `BootstrapAdminTests` (`IsSeedCliAllowed`) | 2027-04 |
| 2026-11-23 | Paiement | Toute mutation qui écrit un reçu prend `Idempotency-Key` (double tap, rejeu réseau → un seul reçu signé). | `8f7fc87`, `0f01f93` ; `tests/payment-idempotency.spec.ts` | 2027-05 |
| 2026-12-08 | Fiscal | L'ajout seul des tables fiscales est garanti aussi par des triggers SQL, pas seulement par l'intercepteur EF (une écriture SQL directe le contourne). | `317ed62` | 2027-06 |
| 2026-10-13 | Parité | Les fixtures de dates (tickets, clôtures) se génèrent avec `TZ=Europe/Paris` et le calendrier grégorien imposé, sinon .NET et Swift divergent selon la machine. | `3e75124` ; `TicketDocumentReferenceFixtureTests` | 2027-04 |
| 2026-12-11 | Tests iPad | `LANPrinterTransport` « connectTimeout rapide » dépasse 30 s sous la charge de la suite complète : relancer seul (`swift test --filter LANPrinterTransport`) avant de conclure à une régression. | `LANPrinterTransportTests` : 37 à 41 s dans la suite (3 fois le 2026-12-11), 0,3 s seul ; déjà noté dans `remise-montant-ligne-recu-v4-progress.md` | jusqu'à correction du test |
