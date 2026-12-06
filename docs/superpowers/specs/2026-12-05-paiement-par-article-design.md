# Paiement par article : conception

Date : 2026-12-05, révisée le 2026-12-06 sur les [reçus à lignes figées](2026-12-05-recus-lignes-signees-design.md) (livrés). Statut : à valider.

## Intention

À une même table, chaque client paie ce qu'il a consommé et reçoit son ticket, avec ses articles et sa TVA. Un article partagé (une bouteille à trois) se divise au centime près. La spécification `specs/006-phase4-checkout-nf525-splitbill` prévoyait ce mode « Par article » ; il n'a pas été livré.

## Objectifs

- Choisir les articles au moment de payer, personne après personne.
- Partager un article entre plusieurs convives.
- Interdire de faire payer deux fois le même montant.
- TVA du reçu calculée sur les seuls articles payés.
- Ce qui a été choisi est figé et signé dans le reçu, comme le reste de ses lignes.
- Même comportement : serveur, mode autonome iPad, app iPad, web.

## Non-objectifs

- Attribuer les articles à un convive dès la prise de commande.
- Paiement par article au comptoir (`/api/orders/counter/checkout`) et sur chambre (`/api/hotel/room-charge`).
- Rendre le chemin « addition complète » ou « parts égales » dépendant d'une sélection.

## Contre-objectifs

La fonctionnalité a échoué si la somme des reçus diffère du total de la commande, si la somme TTC par taux diffère de la ventilation de la commande, si une chaîne fiscale ne se vérifie plus, ou si .NET et Swift signent différemment les mêmes données.

## Existant (livré avec les reçus à lignes figées)

- Chaque reçu version 2 porte **toutes** les lignes de la commande (`FiscalReceiptLines`) avec le net de la ligne entière (`LineTtcCents`, `LineHtCents`, remise de commande répartie) et la part payée par ce reçu (`CoveredTtcCents`, `CoveredHtCents`). La somme des parts payées est le TTC du reçu ; la signature couvre les lignes.
- Aujourd'hui le montant d'un paiement partiel est réparti sur les restes de lignes (net moins parts déjà payées par les reçus actifs), au plus fort reste (`ReceiptTaxCalculator`, `FiscalReceiptMath`).
- Dès qu'un reçu actif existe, remise, article offert, fusion de tables et changement de destination sont refusés (409 `order_locked_by_receipt`) ; l'ajout d'articles et le transfert vers une table libre restent permis ; l'annulation d'une ligne est refusée.
- `/api/checkout/pay` n'imprime qu'une fois la commande soldée ; un pourboire n'est accepté que sur le paiement qui solde.

## Approches étudiées

1. **La commande reste entière ; le reçu note, par ligne, ce que la personne a choisi. Retenue.** Les lignes figées existent déjà : il manque seulement de choisir la part payée de chaque ligne au lieu de la répartir automatiquement, et de signer ce choix. Commande, bons de cuisine et stock inchangés.
2. **Une commande par personne.** Le partage fabrique des fractions de ligne et oblige à adapter stock, cuisine, historique et retour en arrière. Écartée.
3. **Attribution par convive à la commande** : addition prête d'avance, mais saisie plus lourde à chaque table. Écartée.

## Règles

### Montant d'une ligne

Le net de chaque ligne est celui des reçus (`LineTtcCents`) : la ventilation de la commande répartie sur les lignes de chaque taux, au plus fort reste. Le **reste d'une ligne** = net moins `CoveredTtcCents` des reçus actifs. Une ligne offerte vaut 0 et n'est pas sélectionnable.

### Sélection

Pour chaque ligne choisie : `quantity` (unités, de 1 à la quantité de la ligne) et `sharedBy` (de 1 à 12, nombre de convives qui se partagent encore ces unités).

- Valeur des unités : parts égales du net de la ligne (`splitEqually`), plafonnée au reste de la ligne. Choisir toutes les unités restantes prend tout le reste.
- Montant dû : première part de cette valeur divisée en `sharedBy`.
- Exemple, bouteille à 24,00 € : « à 3 » = 8,00 €, puis « à 2 » = 8,00 €, puis « à 1 » = 8,00 €.
- L'écran propose à la personne suivante le `sharedBy` précédent moins 1 ; le serveur en salle peut le changer.

### Reçu

- Montant couvert de chaque ligne choisie = le montant dû ci-dessus ; les autres lignes ont 0 couvert. TTC du reçu = somme des montants choisis ; TVA par taux sur la somme de ce taux (`TaxBreakdownItem.Calculate`), HT réparti sur les lignes du taux comme aujourd'hui.
- Comme pour les paiements partiels, la somme des TVA des reçus peut différer d'un centime de la TVA calculée sur la commande entière. Le TTC par taux tombe juste.
- La commande est soldée quand le reste dû atteint 0 ; stock, table et réservation suivent la règle actuelle.

### Mélange avec les autres paiements

Les lignes figées donnent le reste de chaque ligne quel que soit le mode des paiements précédents : **le paiement par article se mélange librement** avec l'addition complète et les parts égales (qui répartissent sur les restes). L'ancienne interdiction « un reçu sans article existe déjà » disparaît.

### Après un paiement

Les gardes du verrou existant s'appliquent sans changement (remise, offert, fusion, destination refusés ; ajout d'articles permis, ils sont impayés). L'annulation d'un reçu remet ses montants en reste, règles actuelles inchangées (même appareil, avant clôture).

### Autres

- Pourboire : seulement sur le paiement qui solde (règle actuelle).
- Titre-restaurant : plafond calculé sur les montants éligibles de la sélection.
- Carte, TPE et `Idempotency-Key` : inchangés.
- Impression : un reçu par article s'imprime à la demande même s'il reste un solde. Il liste les articles choisis (`1/3 Bordeaux  8,00`) et porte la mention de paiement partiel. Le duplicata est identique.

## Données et API

- `FiscalReceiptLines` gagne `PaidQuantity` (unités choisies, 0 si la ligne n'a pas été choisie ou si le paiement n'est pas « par article ») et `SharedBy` (1 par défaut). Insertion seule, comme le reste de la table.
- **Signature version 3** : version 2 plus ces deux champs, écrits à la fin de chaque ligne. Les reçus version 1 et 2 restent vérifiés avec leur formule ; dans une chaîne la version ne redescend jamais. La notice des archives, la vérification, les fixtures et le Swift suivent.
- `POST /api/checkout/lines-quote` : reçoit la commande et la sélection ; rend le montant, la TVA et la part éligible au titre-restaurant. N'écrit rien.
- `POST /api/checkout/pay` : champ facultatif `lines: [{orderItemId, quantity, sharedBy}]`. Le serveur recalcule ; si la somme des règlements diffère, ou si une ligne n'a plus assez de reste, il refuse sans rien écrire (409 / 400, message FR/EN/AR).
- Commande active d'une table : chaque ligne gagne `netAmount` et `paidAmount`.
- Mode autonome : migration V19 (colonnes), mêmes règles dans `Local/`, nouvelles fixtures de référence.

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

## Journée simulée

Cas imposés ajoutés : bouteille à trois puis à deux puis seule ; ligne entamée ; mélange par article, parts égales et solde ; annulation d'un reçu par article ; remise refusée après un paiement par article. Rejoués par le .NET et l'iPad ; contrôle commun : Σ reçus = total, Σ TTC par taux = ventilation de la commande, signatures recalculées.

## Livraison par étapes

1. Serveur : calcul, colonnes, signature version 3, API, impression ; tests dont chaînes fiscales et clôtures.
2. Mode autonome : migration, mêmes règles, parité par fixtures.
3. App iPad.
4. Web.
5. Journée simulée (par étape, avec le .NET puis l'iPad).

## Choix que j'ai faits (à vérifier)

- Signature version 3 plutôt que modifier la version 2 (les bases de développement existantes restent vérifiables).
- Mélange libre avec les autres modes, rendu possible par les lignes figées.
- Partage limité à 12, comme le partage à parts égales.
- Montant calculé par le serveur (`lines-quote`) plutôt que recopié dans le web.
- Comptoir et chambre exclus.

## À confirmer

- **Conformité :** le détail des articles payés est désormais dans les lignes signées et dans les archives ; le FEC reste calculé sur les totaux du reçu. La notice et le format sont à faire relire par l'organisme certificateur avant usage réel.

## Laissé au développeur

Noms des types et services, découpage des vues, texte exact des messages.
