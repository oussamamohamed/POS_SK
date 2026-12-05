# Paiement par article : conception

Date : 2026-12-05. Statut : à valider.

> **À reprendre (05/12/2026)** : écrit avant les [lignes figées dans chaque reçu](2026-12-05-recus-lignes-signees-design.md). `ReceiptLineAllocations` est remplacée par `FiscalReceiptLines` (quantité payée et `SharedBy` à ajouter) ; montant par ligne et solde sont ceux de cette spécification. Ne pas exécuter en l'état.

## Intention

À une même table, chaque client paie ce qu'il a consommé et reçoit son ticket, avec ses articles et sa TVA. Un article partagé (une bouteille à trois) se divise au centime près. La spécification `specs/006-phase4-checkout-nf525-splitbill` prévoyait ce mode « Par article » ; il n'a pas été livré.

## Objectifs

- Choisir les articles au moment de payer, personne après personne.
- Partager un article entre plusieurs convives.
- Interdire de faire payer deux fois le même montant.
- TVA du reçu calculée sur les seuls articles payés.
- Même comportement : serveur, mode autonome iPad, app iPad, web.

## Non-objectifs

- Attribuer les articles à un convive dès la prise de commande.
- Paiement par article au comptoir (`/api/orders/counter/checkout`) et sur chambre (`/api/hotel/room-charge`).
- Modifier le format signé des reçus (`SignatureHash`, JSON de TVA).

## Contre-objectifs

La fonctionnalité a échoué si la somme des reçus diffère du total de la commande, si la somme TTC par taux diffère de la ventilation de la commande, ou si une chaîne fiscale ne se vérifie plus.

## Existant

- `ProcessPaymentTendersAsync` accepte des paiements partiels ; la table reste ouverte jusqu'au solde.
- `ReceiptTaxCalculator.Compute` répartit un reçu partiel au prorata de toute la commande ; aucun reçu ne mémorise d'article.
- `/api/checkout/pay` n'imprime qu'une fois la commande soldée.
- L'annulation d'une ligne est déjà refusée dès qu'un reçu actif existe (`OrderHasReceipts`).
- Un pourboire n'est accepté que sur le paiement qui solde.

## Approches étudiées

1. **La commande reste entière, chaque reçu note ce qu'il a payé. Retenue.** Commande, bons de cuisine et stock inchangés. Coût : une table, de nouvelles règles de TVA, d'impression et d'annulation.
2. **Une commande par personne.** Réutilise l'encaissement existant, mais le partage fabrique des fractions de ligne et oblige à adapter stock, cuisine, historique et retour en arrière. Écartée.
3. **Attribution par convive à la commande** : addition prête d'avance, mais saisie plus lourde à chaque table. Écartée.

## Règles

### Montant d'une ligne

La ventilation par taux de la commande (`Order.CalculateTaxBreakdown`, remises et destination comprises) est répartie sur les lignes de chaque taux, au plus fort reste (`TaxAllocation.Allocate`). Chaque ligne a ainsi un net en centimes, et la somme des nets d'un taux égale exactement le TTC de ce taux. Une ligne offerte vaut 0 et n'est pas sélectionnable.

### Sélection

Pour chaque ligne choisie : `quantity` (unités, de 1 à la quantité de la ligne) et `sharedBy` (de 1 à 12, nombre de convives qui se partagent encore ces unités).

- Valeur des unités : parts égales du net de la ligne (`splitEqually`), plafonnée au reste impayé de la ligne. Choisir toutes les unités restantes prend tout le reste.
- Montant dû : première part de cette valeur divisée en `sharedBy`.
- Exemple, bouteille à 24,00 € : « à 3 » = 8,00 €, puis « à 2 » = 8,00 €, puis « à 1 » = 8,00 €.
- L'écran propose à la personne suivante le `sharedBy` précédent moins 1 ; le serveur en salle peut le changer.

### Reçu

- TTC = somme des montants choisis ; TVA calculée par taux sur la somme de ce taux (`TaxBreakdownItem.Calculate`).
- Comme déjà pour les paiements partiels, la somme des TVA des reçus peut différer d'un centime de la TVA calculée sur la commande entière. Le TTC par taux tombe juste.
- La commande est soldée quand le reste dû atteint 0 ; stock, table et réservation suivent la règle actuelle.

### Mélange avec les autres paiements

- Après des paiements par article, le solde peut être encaissé d'un coup ou à parts égales. Sa TVA est alors répartie sur le **reste impayé** par taux, et non sur toute la commande.
- Dès qu'un reçu actif sans article existe sur la commande (avant ou après des paiements par article), le paiement par article est refusé : on ne sait pas quels articles il couvre.

### Après un paiement par article

- Ajout d'articles : permis, ils sont impayés.
- Remise (globale ou ligne) et article offert : refusés, ils changeraient des montants déjà encaissés.
- Fusion de tables : refusée. Le déplacement vers une table libre reste permis.
- Annulation d'un reçu : ses montants redeviennent payables. Les règles actuelles (même appareil, avant clôture) sont inchangées.

### Autres

- Pourboire : seulement sur le paiement qui solde (règle actuelle).
- Titre-restaurant : plafond calculé sur les montants éligibles de la sélection.
- Carte, TPE et `Idempotency-Key` : inchangés.
- Impression : un reçu par article s'imprime à la demande même s'il reste un solde. Il porte la mention de paiement partiel et liste les articles (`1/3 Bordeaux  8,00`). Le duplicata est identique.

## Données et API

- Nouvelle table `ReceiptLineAllocations` : `Id`, `ReceiptId`, `OrderId`, `OrderItemId`, `ProductName`, `Quantity`, `SharedBy`, `TaxRatePercent`, `AmountCents`. Insertion seule, dans la transaction du reçu ; protégée comme les reçus (intercepteur d'immuabilité côté .NET, triggers côté iPad). Seules les allocations des reçus actifs comptent.
- `POST /api/checkout/lines-quote` : reçoit la commande et la sélection ; rend le montant, la TVA et la part éligible au titre-restaurant. N'écrit rien.
- `POST /api/checkout/pay` : champ facultatif `lines: [{orderItemId, quantity, sharedBy}]`. Le serveur recalcule ; si la somme des règlements diffère, ou si une ligne n'a plus assez de reste, il refuse sans rien écrire (message FR/EN/AR).
- Commande active d'une table : chaque ligne gagne `netAmount` et `paidAmount`.
- Mode autonome : migration V18, mêmes règles dans `Local/`, nouvelles fixtures de référence.

## Écran (iPad et web)

Dans l'encaissement d'une table, troisième choix « Par article » à côté de « Addition complète » et « Parts égales ».

```
Table T7 · Paiement par article           Cette personne
[x] Entrecôte 300g              26,00 €   Entrecôte        26,00 €
[ ] Salade César                11,00 €   Bordeaux (1/3)    8,00 €
[x] Bouteille Bordeaux  [à 3]   24,00 €   ------------------------
[ ] Bière IPA        1 sur 2    12,00 €   À payer          34,00 €
    Tiramisu            payé     7,50 €   [ Encaisser ]
```

Une ligne payée est grisée ; une ligne entamée affiche son reste. Après encaissement, la sélection se vide pour la personne suivante. L'écran d'encaissement iPad, aujourd'hui trop étroit (titre et choix tronqués), est élargi à cette occasion. Libellés FR/EN/AR, accessibles à VoiceOver.

## Livraison par étapes

1. Serveur : calcul, table, API, impression ; tests dont chaînes fiscales et clôtures.
2. Mode autonome : migration, mêmes règles, parité par fixtures.
3. App iPad.
4. Web.

## Choix que j'ai faits (à vérifier)

- Les règles « Mélange avec les autres paiements » et « Après un paiement par article ».
- Partage limité à 12, comme le partage à parts égales.
- Montant calculé par le serveur (`lines-quote`) plutôt que recopié dans le web.
- Comptoir et chambre exclus.

## À confirmer

- **Conformité :** le détail des articles payés n'est pas couvert par la signature du reçu et n'entre ni dans les archives fiscales ni dans le FEC. À faire valider (expert-comptable ou auditeur NF525) avant usage réel.

## Laissé au développeur

Noms des types et services, découpage des vues, texte exact des messages.
