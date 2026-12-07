# Remise en montant par article et reçu v4 : avancement

Tests : .NET / PosKit / web.

| Tâche | État | Tests |
|-------|------|-------|
| 1 — Domaine .NET : montant de remise de ligne | terminée | .NET 1281 (109 + 578 + 594) / PosKit - / web - |
| 2 — Route et service .NET : type + valeur | terminée | .NET 1282 (109 + 578 + 595) / PosKit - / web - |
| 3 — Reçu signé v4 (.NET) et fixtures fiscales | terminée | .NET 1286 (109 + 582 + 595) / PosKit rouge attendu (fixtures régénérées, Task 7) / web - |

## Constats ouverts

- Tests de référence PosKit (`fiscal_reference`, `line_selection_reference`, `archive_reference`, `fec_reference`) rouges jusqu'à la tâche 7 : fixtures régénérées en tâche 3.
