# Remise en montant par article et reçu v4 : avancement

Tests : .NET / PosKit / web.

| Tâche | État | Tests |
|-------|------|-------|
| 1 — Domaine .NET : montant de remise de ligne | terminée | .NET 1281 (109 + 578 + 594) / PosKit - / web - |
| 2 — Route et service .NET : type + valeur | terminée | .NET 1282 (109 + 578 + 595) / PosKit - / web - |
| 3 — Reçu signé v4 (.NET) et fixtures fiscales | terminée | .NET 1286 (109 + 582 + 595) / PosKit rouge attendu (fixtures régénérées, Task 7) / web - |
| 7 — PosKit autonome : V20, reçu v4, archive | terminée | .NET - / PosKit 923 (921 verts ; rouge attendu : `everyScenarioMatchesTheDotNetDocument`, tâche 8) / web - |

## Constats ouverts

- Référence ticket PosKit (`TicketBuilderReferenceTests.everyScenarioMatchesTheDotNetDocument`) rouge jusqu'à la tâche 8.
- `LANPrinterTransport` « connectTimeout rapide » : dépassement de délai sous la charge de `swift test` complet, vert seul (instable, sans rapport).
