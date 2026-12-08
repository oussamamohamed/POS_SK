# Détection des suppressions de reçus, de clôtures et d'entrées du journal

## But

La vérification contrôle chaque chaîne contre elle-même : en retirer la fin la laisse valide
(rejeu du 08/12/2026 : derniers reçus, toutes les Z, dernière entrée du journal).

## Approches

- A. Recouper l'existant (Z / reçus / journal) : rien à écrire, mais les reçus non clôturés restent supprimables.
- **B. A + une entrée `RECEIPT_ISSUED` par reçu (choisie le 08/12/2026).**
- C. B + preuve hors de la base : seule réponse à un effacement cohérent, mais demande une procédure au gérant.

## Règles

Écriture : tout reçu (vente et annulation) ajoute au JET, dans la même transaction,
`RECEIPT_ISSUED` = `{ReceiptId, ReceiptNumber, TerminalId, SequenceNumber, SignatureHash}`.

Vérification (serveur et iPad), en plus des chaînes :

| Contrôle | Chaîne signalée | `kind` |
|---|---|---|
| chaque `RECEIPT_ISSUED` a son reçu, même signature | `receipts` | `missing_receipt` |
| chaque `Z_CLOSURE` / `PERIOD_CLOSURE` a sa clôture | `z_closures` / `period_closures` | `missing_closure` |
| chaque reçu et clôture a son entrée, à partir du premier numéro journalisé (bases existantes) | `journal` | `missing_journal_entry` |
| total TTC de chaque Z = somme des reçus de sa période | `z_closures` | `total_mismatch` |

## Hors périmètre

Effacement cohérent des derniers reçus **et** de leurs entrées : indétectable depuis la base seule.
Triggers SQL côté serveur et clé de signature : points 4 du rapport du 05/12/2026, non traités ici.
