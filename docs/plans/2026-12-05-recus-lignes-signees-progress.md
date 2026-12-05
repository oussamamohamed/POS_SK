# Suivi : lignes figées et signées dans chaque reçu

Plan : [2026-12-05-recus-lignes-signees](../superpowers/plans/2026-12-05-recus-lignes-signees.md). Branche `feature/recus-signes`.

| Tâche | État | .NET | PosKit | Web | Points ouverts |
|---|---|---|---|---|---|
| 1. Calcul des lignes | faite | 1181 | 870 | non rejoué | |
| 2. Signature v2 | faite | 1193 | 872 | non rejoué | propriétés ignorées par EF jusqu'à la tâche 3 |

## Écarts au plan

- T1 : `DayLedgerOracle` réécrit pour répartir un reçu partiel par ligne ; la couverture antérieure y sera ajoutée en T3.
- T1 : couverture antérieure supérieure au reste : le manque est réparti sur les nets, Σ couverts = TTC du reçu.
- T1 : `fiscal_reference.json` régénérée : reçus partiels modifiés d'au plus 1 centime, aucun TTC.
- T1 : deux lignes au même horodatage rendaient le résultat instable : `TableManagementService` ajoute 1 tick par ligne.
- T2 : les nouvelles propriétés apparaissent dans les archives dès cette tâche : `archive_reference.json` régénérée, l'iPad écrit les mêmes clés avec les valeurs par défaut.
