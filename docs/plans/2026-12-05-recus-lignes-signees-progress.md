# Suivi : lignes figées et signées dans chaque reçu

Plan : [2026-12-05-recus-lignes-signees](../superpowers/plans/2026-12-05-recus-lignes-signees.md). Branche `feature/recus-signes`.

| Tâche | État | .NET | PosKit | Web | Points ouverts |
|---|---|---|---|---|---|
| 1. Calcul des lignes | faite | 1181 | 870 | non rejoué | |
| 2. Signature v2 | faite | 1193 | 872 | non rejoué | |
| 3. Serveur reçus v2 | faite | 1208 | rouge attendu (parité, jusqu'à T4) | non rejoué | |
| 4. iPad reçus v2 (V18) | faite | 1208 | 882 | non rejoué | |
| 5. Verrou après encaissement (serveur, web) | faite | 1219 | 882 | 164, dont `insights` instable en suite complète (passe seul) | |
| 6. Verrou après encaissement (iPad) | faite | 1219 | 889 | non rejoué | |
| 7. Tickets figés (serveur) | faite | 1227 | rouge attendu (parité, jusqu'à T8) | non rejoué | |
| 8. Tickets figés (iPad) | faite | 1227 | 890 | non rejoué | |
| 9. Archives et notice (serveur) | faite | 1230 | rouge attendu (parité, jusqu'à T10) | non rejoué | notice à relire par l'organisme certificateur |
| 10. Archives et notice (iPad) | faite | 1230 | 890 | non rejoué | |
| 11. Réception et documentation | faite | 1230 | 890, contrat 8, UI 91 (2 échecs vers minuit, 11/11 `Bookings` au rejeu) | 164 : 162, `insights` et `needs` passent seuls | relecture finale faite |

## Écarts au plan

- T1 : `DayLedgerOracle` réécrit pour répartir un reçu partiel par ligne ; la couverture antérieure y sera ajoutée en T3.
- T1 : couverture antérieure supérieure au reste : le manque est réparti sur les nets, Σ couverts = TTC du reçu.
- T1 : `fiscal_reference.json` régénérée : reçus partiels modifiés d'au plus 1 centime, aucun TTC.
- T1 : deux lignes au même horodatage rendaient le résultat instable : `TableManagementService` ajoute 1 tick par ligne.
- T2 : les nouvelles propriétés apparaissent dans les archives dès cette tâche : `archive_reference.json` régénérée, l'iPad écrit les mêmes clés avec les valeurs par défaut.
- T3 : `day_scenario.json` régénérée (grand livre avec couverture antérieure).
- T3 : mise à niveau vérifiée sur une base SQLite créée par l'ancien code : chaînes valides, anciens reçus en version 1, nouveaux en 2 ; les seuls échecs `ApplySchema` journalisés sont des colonnes déjà présentes (comportement existant).
- T4 : les archives iPad lisent `HashVersion` et `ContextJson` en base ; `Lines` reste vide jusqu'à la tâche 10, comme côté .NET jusqu'à la tâche 9.
- T4 : `InMemoryPosAPI` (double des tests d'interface) ne suit pas la couverture par ligne : écart possible d'un centime entre taux sur les paiements partiels, sans effet sur une base réelle.
- T5 : la fusion vers une table libre reste permise (c'est un transfert). Un changement de destination refusé sur le web revient à l'ancienne valeur.
- T6 : refus vérifié au simulateur (mode autonome, remise après paiement d'une part). Un changement de destination refusé sur l'iPad revient à l'ancienne valeur et affiche le message (le plan ne le détaillait pas).
- T6 : la clé `bookings.empty` s'affiche brute dans la salle (déjà présent avant ce plan, non corrigé).
- T7 : `ticket_document_reference.json` régénérée avec quatre scénarios de reçus figés ; ligne de détail « 12.50 x 2, 5.5 % ».
- T9 : `archive_reference.json` : R3 et R4 passent en version 2 avec lignes, nouveau champ `notice`. La notice ajoute une limite (suppression en fin de chaîne, chaîne recalculée).
- T11 : altérations rejouées (A refusée ; 1 à 6 détectées ; 7, 8, 10 non détectées), tableau dans la vérification de conformité.
- T11 : `needs.spec` et les deux tests UI de liste d'attente dépendent de l'heure (échec autour de minuit) ; non corrigés.
- T11 : web joué sur le projet Chromium seul.

## Relecture finale (Opus)

Aucun défaut critique ni important relevé ; la phrase contradictoire de `docs/fiscal.md` est corrigée. Différés :

- Comptoir : contrôle et écriture de la destination hors transaction (deux postes sur la même commande).
- `ComputeReceiptHashSignature` n'a plus d'appelant en production.
- Doubles `Include` sans `AsSplitQuery` (vérification, archive, encaissement).
- Ticket figé sans mention de remise ni d'offert.
- Reçu à 0 € (pourboire) imprimé avec la mention de paiement partiel.
- Aucun test automatisé .NET ne relit une signature version 2 après un aller-retour SQLite.

## Journée simulée

Enrichie après la fusion : `v29` et `v30` (verrou après reçu, trois parts avec remise et deux taux), contrôle de tous les reçus du jour (version 2, lignes, Σ part payée, signature recalculée au .NET). `day_scenario.json` et `report_print_data_reference.json` régénérées ; .NET 1232 (90 + 568 + 574), PosKit 891 (un test de délai réseau instable sous charge, passe seul).
