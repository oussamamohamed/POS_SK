# Sièges, suite active et libellés d'action — avancement

Plan : `docs/superpowers/plans/2026-12-07-sieges-suite-active.md`. Branche : `feat/sieges-suite-active`.

Environnement de cette session : Linux (SDK .NET 10.0.115, paquets NuGet depuis le cache du Mac). Pas de Swift ni d'Xcode : les tâches PosKit et iPad (4 à 7) restent à faire sur le Mac.

| Tâche | Statut | Tests .NET (Domain / Infra / Api) | Remarques |
|---|---|---|---|
| 1. .NET siège sur la ligne | fait | 109 / 584 / 603 | Fixtures Swift `table_order*.json`, `active_order_by_item.json` complétées à la main (`seatNumber`), décodage à vérifier en tâche 4. |
| 2. .NET route `/seat` | fait | 109 / 584 / 612 | Verrou par reçu testé dans `ReceiptLockTests` (même assistant que les autres verrous). Codes : 400 `seat_invalid`, 404, 409 `line_already_sent`. |
| 3. .NET ticket et écran cuisine | fait | 109 / 585 / 614 | `/api/kds/tickets` renvoie des entités : `KitchenTicketItem.SeatNumber` non stocké (ignoré par EF), rempli à la lecture depuis `OrderItems` par `OrderItemId`. Fixture ticket : scénarios `kitchen_seats_fr` / `kitchen_seats_ar` (entrées `InOrderSeats` / `InKitchenLinked` avec `id`, `seatNumber`, `orderItemId`) à reproduire côté Swift en tâche 5. `kds_tickets.json` complété à la main. |
| 8. Web | fait | — | Playwright : 175 tests (dont 3 nouveaux `seat-split.spec.ts`), 172 réussis. Les 3 échecs (`allergens-availability:94` rupture en temps réel, `needs:16` attente dépassée, `printing:152` imprimante hors ligne) échouent à l'identique avec le `app.js` de `main` : environnement de cette session (Chrome système au lieu de WebKit, réseau isolé), pas cette branche. À relancer sur le Mac (`npm test`, WebKit). |
| 9. Documentation | en partie | — | `docs/parite-dotnet-swift.md` (section Sièges), `CLAUDE.md` (route `/seat`). Reste : mention V21 dans `CLAUDE.md` après la tâche 5. |
| 4. PosKit modèles et API | à faire (Mac) | — | Voir « Reste à faire » ci-dessous. |
| 5. PosKit autonome V21 | à faire (Mac) | — | |
| 6. TicketStore | à faire (Mac) | — | |
| 7. iPad interface | à faire (Mac) | — | |

## Reste à faire sur le Mac (Swift, Xcode)

Contrat serveur figé par les tâches 1 à 3 ; les tâches 4 à 7 du plan s'appliquent telles quelles, avec ces précisions :

- Fixtures déjà à jour : `table_order.json` (une ligne `seatNumber: 2`), `active_order_by_item.json` et `table_order_discounted.json` (`seatNumber: null`), `kds_tickets.json` (premier élément `seatNumber: 2`, les autres `null`), `ticket_document_reference.json` (scénarios `kitchen_seats_fr` et `kitchen_seats_ar`).
- `ticket_document_reference.json` : ces deux scénarios ajoutent des champs d'entrée que le Swift doit lire (`decodeIfPresent`) : `input.order.items[].id`, `input.order.items[].seatNumber`, `input.kitchen.items[].orderItemId`. Rendu attendu : après « 1x Produit », une ligne `TicketText` en gras (`bold: true`, `large: false`) avec `kitchen_ticket.seat` (`S{seat}` en FR/EN, `مقعد {seat}` en AR), seulement si l'article de bon a un `orderItemId` dont la ligne a un siège ; la clé est dans `texts` de la fixture.
- Erreurs de la route `/seat` : 400 `{"code":"seat_invalid"}`, 404, 409 `{"code":"line_already_sent"}`, 409 `{"code":"order_locked_by_receipt"}` (même ordre de contrôle dans `LocalPosAPI.setLineSeat`).
- `GET /api/kds/tickets` : `items[].seatNumber` (nul sans siège) ; la colonne n'existe pas dans `KitchenTicketItems` (lue sur `OrderItems` par `OrderItemId`) : `LocalPosAPI` doit faire la même jointure, sans nouvelle colonne de bon.
- Web, pour l'alignement de l'iPad : siège proposé suivant = max(couverts, plus grand siège utilisé, sièges ajoutés) + 1, plafonné à 99 ; toucher le badge de siège d'une ligne la place sur le siège actif, ou sur le suivant si elle y est déjà ; « Envoyer – N articles » compte toutes les lignes non envoyées (brouillons et enregistrées) et désactive le bouton à 0.
