# Sièges, suite active et libellés d'action — avancement

Plan : `docs/superpowers/plans/2026-12-07-sieges-suite-active.md`. Branche : `feat/sieges-suite-active`.

Environnement de cette session : Linux (SDK .NET 10.0.115, paquets NuGet depuis le cache du Mac). Pas de Swift ni d'Xcode : les tâches PosKit et iPad (4 à 7) restent à faire sur le Mac.

| Tâche | Statut | Tests .NET (Domain / Infra / Api) | Remarques |
|---|---|---|---|
| 1. .NET siège sur la ligne | fait | 109 / 584 / 603 | Fixtures Swift `table_order*.json`, `active_order_by_item.json` complétées à la main (`seatNumber`), décodage à vérifier en tâche 4. |
| 2. .NET route `/seat` | fait | 109 / 584 / 612 | Verrou par reçu testé dans `ReceiptLockTests` (même assistant que les autres verrous). Codes : 400 `seat_invalid`, 404, 409 `line_already_sent`. |
