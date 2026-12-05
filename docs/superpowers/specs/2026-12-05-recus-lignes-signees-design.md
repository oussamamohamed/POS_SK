# Lignes figées et signées dans chaque reçu : conception

Date : 2026-12-05. Statut : à valider.

## Intention

Un reçu doit garder, tel qu'au moment de l'encaissement, tout ce qui a été vendu et payé, et toute altération doit se voir. Aujourd'hui le détail est relu dans la commande, qui reste modifiable (voir [la vérification de conformité](../../conformite/verification-2026-12-05.md), § 50, 80, 130, 170, 230).

## Objectifs

- Chaque reçu porte ses lignes, en insertion seule.
- La signature couvre les lignes, les règlements, les montants et les références du reçu ; celle du Z couvre ses cumuls et règlements.
- Tickets et duplicatas sortent des données figées.
- Les archives contiennent les lignes et une notice en français.
- Même comportement sur le serveur et sur l'iPad autonome.

## Non-objectifs (spécification suivante)

Triggers SQL côté serveur ; clé de signature hors base ; un événement de journal par reçu et le recoupement reçus / Z / journal (donc la détection des reçus supprimés) ; cumul de l'exercice ; clôture journalière imposée ; FEC ; mention « simulation » du TPE ; note provisoire imprimée avant paiement ; détail inventé par `/api/sync/receipt` pour une commande inconnue (ligne « Vente … » à 10 %, désormais figée telle quelle).

## Contre-objectifs

Échec si : un parcours normal modifie le détail d'un reçu émis ; la somme des montants couverts diffère du TTC du reçu ; .NET et Swift produisent des signatures différentes pour les mêmes données ; une chaîne saine avant la mise à jour devient « rompue ».

## Approches étudiées

1. **Toutes les lignes de la commande, chacune avec le montant couvert par le reçu. Retenue.** Vente d'origine conservée, montants additionnables entre reçus, même table pour le paiement par article. Coût : une répartition au centime en C# et en Swift.
2. Toutes les lignes sans montant couvert : plus simple, mais les lignes ne correspondent pas au total d'un reçu partiel et les cumuls comptent double. Écartée.
3. Lignes sur le seul reçu qui solde : un reçu partiel reste sans détail. Écartée.

## Données

Nouvelle table `FiscalReceiptLines`, une rangée par ligne de commande (offertes comprises) :

| Champ | Contenu |
|---|---|
| `Id`, `ReceiptId`, `LineNumber` | `LineNumber` à partir de 1, ordre de saisie puis `Id` |
| `OrderItemId` | origine |
| `Label` | nom du produit |
| `Details` | options choisies, en texte ; vide sinon |
| `Quantity` | quantité de la ligne |
| `UnitPriceCents` | prix unitaire TTC, suppléments compris, avant remise |
| `DiscountPercent`, `IsComp` | remise de ligne, offert |
| `TaxRatePercent` | taux effectif (destination comprise) |
| `LineTtcCents`, `LineHtCents` | net de la ligne entière, remise de commande répartie ; HT calculé sur ce net |
| `CoveredTtcCents`, `CoveredHtCents` | part payée par ce reçu |

`FiscalReceipts` gagne `ContextJson`, figé et signé : table, destination, nom de l'opérateur, raison sociale, adresse, SIRET, numéro de TVA, version du logiciel, numéro de certificat. Ce sont les valeurs imprimées.

`FiscalReceipts` et `DailyFiscalClosures` gagnent `HashVersion` (1 par défaut, 2 pour les nouveaux).

## Calcul d'un reçu

1. Net de chaque ligne : la ventilation de la commande (`Order.CalculateTaxBreakdown`) répartie sur les lignes de chaque taux, au plus fort reste (`TaxAllocation.Allocate`).
2. Montant couvert : le TTC fiscal du reçu (hors pourboire) réparti sur les restes de lignes (net moins couvert par les reçus actifs), au plus fort reste.
3. TTC par taux = somme des montants couverts du taux ; TVA et HT par `TaxBreakdownItem.Calculate`. Le HT d'un taux est réparti sur ses lignes pour donner `CoveredHtCents`.
4. TTC du reçu = Σ `CoveredTtcCents` ; HT du reçu = Σ `CoveredHtCents`.

Conséquences : à la commande soldée, chaque ligne est couverte exactement (hors commandes ayant déjà un reçu version 1, dont la couverture est inconnue). La TVA d'un reçu partiel peut différer d'un centime de celle calculée aujourd'hui. La somme des `LineHtCents` ou des TVA de plusieurs reçus peut différer d'un centime du calcul sur la note entière.

Reçu d'annulation : copie des lignes du reçu annulé, quantités et montants de signe opposé, mêmes libellés, taux et `ContextJson`. Les montants annulés redeviennent payables.

## Signature, version 2

Chaque champ est écrit `longueur:valeur` (longueur en octets UTF-8), sans séparateur ambigu ni dépendance à un sérialiseur JSON. SHA-256, hexadécimal majuscule comme la version 1.

- **Reçu :** `2`, précédent, terminal, séquence, numéro, commande, reçu annulé (vide sinon), TTC, HT, date (`O`), JSON de TVA, JSON de HT, `ContextJson`, nombre de règlements puis chacun (mode, montant, remis, rendu ; triés par ces quatre valeurs), nombre de lignes puis chacune (tous les champs du tableau sauf `Id` et `ReceiptId`, dans l'ordre du tableau, triées par `LineNumber`).
- **Z :** `2`, précédent, terminal, séquence, début, fin, TTC, HT, total perpétuel, JSON de TVA, JSON de règlements, identifiant et nom de l'opérateur.

Identifiants au format `D` en minuscules ; taux et remises en texte décimal invariant sans zéros inutiles ; booléens `0`/`1`.

Vérification : version 1 avec l'ancienne formule, version 2 avec la nouvelle. Dans une chaîne, la version ne redescend jamais (rupture `version_downgrade`). Les anciens reçus restent tels quels, sans lignes.

## Règles métier

Dès qu'un reçu actif existe sur une commande, sont refusés : fusion de tables (depuis ou vers cette commande), remise de commande, article offert, changement de destination. Restent permis : ajout d'articles, transfert vers une table libre, paiement du solde. L'annulation d'une ligne est déjà refusée. Message FR/EN/AR, code HTTP 409 ; les deux clients l'affichent.

## Impression et archives

- Ticket et duplicata d'un reçu version 2 : en-tête depuis `ContextJson`, articles depuis les lignes (libellé, options, quantité, prix unitaire, total, taux). Un reçu partiel affiche en plus le montant couvert et la mention de paiement partiel. Les libellés restent traduits dans la langue courante.
- Reçu version 1 : impression inchangée.
- Archive : `receipts.json` inclut lignes, contexte et version ; ajout de `LISEZMOI.txt` en français (fichiers, champs, unités en centimes, formules de signature 1 et 2, méthode de vérification), listé avec son empreinte dans le manifeste.

## Protection

`FiscalReceiptLines` entre dans `FiscalImmutabilityInterceptor` (.NET) et reçoit des triggers dans `Local/`. Lignes écrites dans la transaction du reçu.

## Parité et migrations

Serveur : `ApplySchema` dans `Program.cs`. iPad : migration V18, mêmes règles dans `Local/`. Fixtures à régénérer : fiscale, clôtures de période, archive, FEC, tickets, données d'impression des rapports. Fixture nouvelle ou étendue : répartition et signature version 2, comparées entre .NET et Swift avec des libellés contenant `|`, `:`, des accents et de l'arabe.

## Réception

- Montants : note de 30,00 € (24,00 + 6,00), reçu de 15,00 € : couverts 12,00 et 3,00. Cas avec deux taux, remise de commande, ligne offerte, trois parts de 10,00 €.
- Chaînes : une altération en base d'une ligne, d'un règlement, du HT, du numéro, du contexte, du total perpétuel ou des règlements d'un Z est détectée.
- Une base portant des reçus version 1 reste valide après mise à jour, puis accepte des reçus version 2.
- Fusion après paiement partiel refusée.
- Duplicata identique (hors mention de duplicata) après changement des réglages et de la commande.
- Toutes les suites de tests (.NET, PosKit, web) restent vertes.

## Écarts qui subsisteront

Reçus ou clôtures supprimés en fin de chaîne ; chaîne entière recalculée par qui accède au fichier. Cette spécification seule ne rend pas le logiciel conforme.

## Livraison par étapes

1. Serveur : calcul, tables, signature, vérification, gardes.
2. Serveur : impression, archives, `docs/fiscal.md` (retirer l'affirmation de conformité).
3. Mode autonome : migration, mêmes règles, parité.
4. Clients : affichage des nouveaux refus.

Le [paiement par article](2026-12-05-paiement-par-article-design.md) vient ensuite : sa table `ReceiptLineAllocations` est remplacée par `FiscalReceiptLines` (quantité payée et `SharedBy` à y ajouter), et son montant par ligne comme son calcul du solde sont ceux ci-dessus. Sa spécification et son plan seront à reprendre.

## Choix que j'ai faits (à vérifier)

- Figer aussi l'en-tête du ticket (`ContextJson`).
- Garder les anciens reçus en version 1 plutôt que d'imposer une base neuve.
- Refuser remise, offert et changement de destination après paiement, en plus de la fusion.
- Prix unitaire TTC enregistré ; le § 50 ne précise pas TTC ou HT.

## À confirmer

Format des lignes et notice à faire relire par l'organisme certificateur ; le référentiel NF525 n'a pas été consulté.

## Laissé au développeur

Noms des types et services, texte exact des messages et de la notice, mise en page du ticket.
