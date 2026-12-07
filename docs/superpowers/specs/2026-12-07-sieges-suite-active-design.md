# Sièges, suite active et libellés d'action — conception

Date : 2026-12-07. Origine : analyse de la caisse Lightspeed Restaurant (capture d'écran + site).

## Intention

Le serveur doit pouvoir **partager l'addition par siège** à une table : chaque convive paie ce qu'il a pris, les articles partagés (vin, pain) sont répartis à la main. Pour que ce soit rapide en service, on choisit le siège et la suite **avant** de toucher les produits (modèle « siège actif / suite active »), au lieu de corriger ligne par ligne après coup. Les boutons d'action affichent ce qu'ils vont faire (« Envoyer – 3 articles », « Payer – 45,50 € »).

## Objectifs

1. Siège par ligne de commande, conservé côté serveur (visible sur tous les appareils, après envoi cuisine).
2. Prise de commande : ticket groupé par siège, siège actif touchable, « + Siège ».
3. Paiement par article : boutons « Siège N » qui cochent tout le reste à payer de ce siège.
4. Suite active : sélecteur au-dessus de la grille produits ; les articles ajoutés prennent cette suite.
5. Libellés « Envoyer – N articles » et « Payer – montant ».
6. Ticket cuisine : mention du siège sur la ligne (« S2 »).
7. Parité web (`app.js`), iPad mode serveur, iPad mode autonome (`Local/`).

## Non-objectifs

- Répartition automatique des articles partagés entre sièges (décision : à la main, via le « à n » existant).
- Une commande par siège (écarté : casse transfert, ticket cuisine unique, modèle de table).
- Changer le siège d'une ligne **déjà envoyée en cuisine**. Correction : cocher à la main au paiement.
- Siège sur le reçu fiscal : le reçu v4 ne change pas, aucune régénération de `fiscal_reference.json` / `line_selection_reference.json`.
- Plan de table avec position des sièges.

## Anti-objectifs

- Toucher à la chaîne fiscale, au hash ou au format de reçu.
- Ralentir la saisie sans sièges : une table où l'on n'utilise pas les sièges doit se commander exactement comme aujourd'hui.

## Approches considérées

- **A. Siège = attribut de ligne (retenue).** Colonne `SeatNumber` nullable sur `OrderItems`. Le paiement par article existant fait le partage ; le siège sert seulement à pré-cocher. Fiscal intact.
- B. Une commande par siège. Écartée (voir non-objectifs).
- C. Siège seulement dans le brouillon client. Écartée : perdu à l'envoi cuisine (le serveur n'ajoute que des lignes) et invisible des autres appareils, donc pas de partage à l'encaissement.

## Conception

### Données

- .NET : `OrderItem.SeatNumber` (`int?`, null = partagé / pas de siège). `Program.cs` : `ApplySchema(..., "ALTER TABLE OrderItems ADD COLUMN SeatNumber INTEGER NULL;")`.
- Requête d'ajout : `OrderItemInputDto` (`ITableManagementService.cs`) reçoit `int? SeatNumber = null`. Validation : null ou 1..99, sinon 400.
- Ligne renvoyée : `ActiveOrderLineDto` (même fichier) reçoit `SeatNumber` (null si pas de siège).
- Fusion serveur des lignes identiques non envoyées (`TableManagementService.cs`, vers la ligne 416) : la clé inclut le siège.
- Swift : `seatNumber: Int?` sur le modèle de ligne de commande (`OrderModels.swift`, à côté de `course`, décodage tolérant `decodeIfPresent`) et sur la requête d'ajout ; `CartLine.seatNumber` ; `canMerge` inclut le siège (deux mêmes produits à deux sièges = deux lignes).
- iPad autonome : migration **V21** `ALTER TABLE OrderItems ADD COLUMN SeatNumber INTEGER NULL;`, lecture/écriture dans `LocalPosAPI`.
- Mise en attente (`HeldOrder.OrderSnapshotJson`, `LocalHoldRepository`) : le siège survit à la mise en attente et à la reprise. *(choix de l'implémenteur)*
- Fusion de tables (`MergeTablesAsync`) et transfert : sièges conservés tels quels, sans renumérotation ; deux « Siège 1 » de tables fusionnées se cochent ensemble, à décocher à la main. *(choix de l'implémenteur)*

### Prise de commande (web + iPad)

```
Table 2 · 4 couverts
── Partagé ───────────────
 1 Bouteille Bordeaux     32,00
── Siège 1 ● ─────────────  (actif, surligné)
 1 Salade chèvre   Suite  14,50
── Siège 2 ───────────────
 1 Entrecôte       Suite  22,50
 + Siège
```

- iPad : le ticket est aujourd'hui découpé en sections par suite (`TicketPanel.swift`, `activeCourses`). Sans sièges, inchangé. Avec sièges, les sections deviennent les sièges et la suite passe en badge sur la ligne, comme sur le web. *(choix de l'implémenteur)*
- Les sièges s'affichent dès qu'une ligne a un siège ou que le serveur touche « + Siège » ; sinon ticket plat comme aujourd'hui.
- Sièges proposés : 1..max(couverts, plus grand siège utilisé) ; « + Siège » ajoute le suivant. Groupe « Partagé » = lignes sans siège ; toucher son en-tête rend « Partagé » actif.
- Toucher un en-tête rend ce siège actif ; les produits ajoutés le reçoivent. Le siège actif reste jusqu'à changement ou fermeture du ticket.
- Ligne brouillon ou enregistrée mais pas envoyée en cuisine : on peut changer son siège (même geste que le changement de suite). Ligne envoyée : siège figé.

### Changement de siège d'une ligne enregistrée (décision : oui)

- `POST /api/orders/{orderId}/items/{itemId}/seat`, corps `{ "seatNumber": 2 }` ou `{ "seatNumber": null }`, à côté de `comp` / `discount` / `void` dans `HospitalityEndpoints.cs`. Tout opérateur (la remise est réservée au manager, mais changer un siège est un geste de serveur).
- Idempotent par nature (fixe une valeur) : pas d'`Idempotency-Key`, comme la remise.
- Refus : ligne inconnue 404 ; siège hors 1..99 → 400 ; ligne déjà envoyée en cuisine → 409 `{"code":"line_already_sent"}`. Pas de fusion avec une ligne identique du siège cible.
- Pas de diffusion SignalR : la remise de ligne n'en fait pas non plus ; les autres appareils voient le siège au rechargement de la table.
- Parité : `PosAPI` + `HTTPPosAPI` + `InMemoryPosAPI` + `LocalPosAPI`, mêmes codes d'erreur ; tests .NET et PosKit.

### Suite active

- Sélecteur segmenté au-dessus de la grille produits : Direct · Suite · Dessert · À la demande (libellés `CourseType` existants). Les produits ajoutés prennent la suite active (`TicketStore.add(..., course:)` existe déjà ; `cycleCourse` reste pour corriger une ligne).
- Défaut Direct ; remise à Direct à chaque nouveau ticket. *(choix de l'implémenteur)*

### Libellés d'action

- « Envoyer – N articles » : N = somme des quantités des lignes brouillon non envoyées ; libellé simple « Envoyer » et bouton désactivé si N = 0.
- « Payer – 45,50 € » : reste à payer du ticket (même valeur que l'écran de paiement).
- Clés i18n FR/EN/AR.

### Paiement par article

- Au-dessus de la liste de sélection : boutons « Siège 1 », « Siège 2 »… (sièges ayant un reste à payer). Toucher = cocher, pour chaque ligne de ce siège, toute la quantité restante ; re-toucher = décocher. Les lignes partagées restent à cocher à la main, avec le « à n » existant.
- Aucun changement au devis (`LineSelectionQuoting` / `FiscalReceiptMath.quote`) ni à la requête de paiement.

### Ticket cuisine

- Mention « S2 » sur la ligne quand elle a un siège, retrouvé par `KitchenTicketItem.OrderItemId` (pas par `ProductId`). Modifie `TicketDocumentBuilder` (.NET) et son miroir Swift `Printing/` : régénérer `ticket_document_reference.json`. Écran cuisine (web/iPad) : même mention ; `KitchenTicketItemDto` (`IKitchenRoutingService.cs`) et son modèle Swift reçoivent `SeatNumber`, recapturer `kds_tickets.json`. Tickets antérieurs à V17 (`OrderItemId` null) : pas de mention.

### Fixtures et tests

- Recapturer `kds_tickets.json`, `table_order.json`, `active_order_by_item.json`, `table_order_discounted.json` (champ `seatNumber`) ; `ticket_document_reference.json`.
- .NET : ajout de ligne avec siège, siège invalide (400), siège renvoyé, ticket cuisine « S2 ».
- PosKit : fusion de lignes par siège, sélection d'un siège au paiement, migration V21, round-trip `LocalPosAPI`.
- Web E2E : table à 2 sièges, payer le siège 1 ; le reste = siège 2 + partagé.

## Laissé à l'implémenteur

Placement exact des contrôles, style du surlignage, noms des clés i18n, forme du DTO si une classe dédiée existe.
