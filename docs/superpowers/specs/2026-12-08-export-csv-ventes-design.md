# Export CSV des ventes pour l'expert-comptable

## Intention

Donner à l'expert-comptable un fichier importable (Pennylane et autres) avec les ventes par jour, par taux de TVA et par mode de paiement, sans API externe.

## Approches

- **A. Écritures comptables agrégées, une par jour** (retenue) : importables, équilibrées, mêmes comptes que le FEC.
- **B. Tableau récapitulatif, une ligne par jour** : plus lisible dans Excel, mais ne s'importe pas comme écritures.

## Fichier

```
Date;Journal;Pièce;Compte;Libellé;Débit;Crédit
07/12/2026;VT;VT20261207;512000;Banque Cartes Bancaires;880,00;
07/12/2026;VT;VT20261207;706100;Ventes Restauration Sur Place 10%;;800,00
07/12/2026;VT;VT20261207;445710;TVA Collectee 10%;;80,00
```

- UTF-8 avec BOM, séparateur `;`, fins de ligne CRLF, virgule décimale, pas de séparateur de milliers.
- Une ligne par jour et par compte, au solde : débit si positif, crédit si négatif, aucune ligne si nul.
- Comptes, libellés, ventilation de TVA, pourboires (468600) et repli en espèces : ceux du FEC, par le même code.
- `Pièce` = `VT` + date du jour (pas le numéro d'un Z : les deux découpages peuvent différer).
- Jour : date locale du restaurant (fuseau du serveur, ou de l'iPad). Une annulation compte le jour où elle est faite.
- Nom : `ventes-AAAAMMJJ-AAAAMMJJ.csv`.
- Période sans vente : en-tête seul.

## Où

- API : `GET /api/fiscal/sales-csv?from=AAAA-MM-JJ&to=AAAA-MM-JJ` (jours inclus, mêmes droits que le FEC).
- Web et iPad : second bouton dans la carte FEC, avec les mêmes dates.
- Mode autonome : même fichier, octet pour octet, vérifié par une fixture commune `sales_csv_reference.json`.
- Journal technique : événement `SALES_CSV_EXPORTED`, avec son libellé (fr, en, ar).

## Non-objectifs

- Comptes configurables, import par API, format propre à un logiciel.
- Correction du FEC, qui date les écritures en UTC (une vente après minuit y est datée de la veille). Le CSV et le FEC peuvent donc différer sur ces ventes.
- Exclusion des ventes du TPE simulateur (incluses, comme dans le FEC).

## Critères de réussite

- Pour chaque jour, débit = crédit.
- Sur une période sans vente autour de minuit, les totaux par compte sont ceux du FEC.
- La sortie du FEC ne change pas (fixture `fec_reference.json` inchangée).

## À faire valider hors code

Numéros de compte par l'expert-comptable ; un import d'essai dans son logiciel (non testé ici).
