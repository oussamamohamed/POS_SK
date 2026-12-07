# Remise en montant par article et reçu v4 : avancement

Tests : .NET / PosKit / web.

| Tâche | État | Tests |
|-------|------|-------|
| 1 — Domaine .NET : montant de remise de ligne | terminée | .NET 1281 (109 + 578 + 594) / PosKit - / web - |
| 2 — Route et service .NET : type + valeur | terminée | .NET 1282 (109 + 578 + 595) / PosKit - / web - |
| 3 — Reçu signé v4 (.NET) et fixtures fiscales | terminée | .NET 1286 (109 + 582 + 595) / PosKit rouge attendu (fixtures régénérées, Task 7) / web - |
| 4 — Ticket imprimé .NET : ligne Remise | terminée | .NET 1287 (109 + 583 + 595) / PosKit rouge attendu (référence ticket, tâche 8) / web - |
| 5 — Web : remise en € sur une ligne | terminée | .NET - / PosKit - / web 172 |
| 6 — PosKit : modèles, calcul et API | terminée | .NET - / PosKit 917 (rouges attendus : 4 tests de référence, tâches 7 et 8) / web - |
| 7 — PosKit autonome : V20, reçu v4, archive | terminée | .NET - / PosKit 923 (921 verts ; rouge attendu : `everyScenarioMatchesTheDotNetDocument`, tâche 8) / web - |
| 8 — PosKit impression : ligne Remise | terminée | .NET - / PosKit 923 (hors `LANPrinterTransport` « connectTimeout rapide », instable) / web - |
| 9 — App iPad : écran Remise et badge | terminée | .NET - / PosKit unitaires app 41 / UI `testLineAmountDiscount`, `testGlobalDiscount` verts / web - |
| 10 — Vérification finale et docs | terminée | .NET 1287 (109 + 583 + 595) / PosKit 923 (922 verts au premier passage ; `LANPrinterTransport` « connectTimeout rapide » vert seul, 4/4) / PosPrinters 41 / web 172 / UI 95 |
| Revue finale : correctifs I1-I3, M-a à M-f | terminée | .NET 1288 (109 + 584 + 595) / PosKit 925 / web - (app.js inchangé) / build app iPad OK |

## Constats ouverts

- Référence ticket PosKit rouge de la tâche 7 : résolue (suite PosKit complète verte, hors instabilité ci-dessous).
- `LANPrinterTransport` « connectTimeout rapide » : dépassement de délai sous la charge de `swift test` complet, vert seul (instable, sans rapport).
