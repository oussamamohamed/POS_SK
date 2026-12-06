# Paiement par article : suivi

Plan : `docs/superpowers/plans/2026-12-05-paiement-par-article.md` · branche `feature/paiement-par-article`.

| Tâche | Statut |
|---|---|
| T1–T7 | livrées (domaine, reçus v3, API, impression, iPad autonome et réseau, journée simulée) |
| T8 iPad : écran Paiement par article | livrée (`6c1e382`) |
| T9 web : écran Paiement par article | livrée (`127db04`) |
| T10 docs et réception | livrée |

Tests à la réception : .NET 104 + 578 + 589 verts · PosKit 905 verts · contrat 8 verts · UI iPad 94 verts · web Chromium 165 verts au premier passage (3 échecs rejoués seuls et verts : `discounts-comps`, `due-after-void`, `xss`).

Constats ouverts : revue finale de la branche ; altération directe en base de `PaidQuantity`/`SharedBy` non rejouée (couverte par `FiscalHashingTests`) ; pas de pourboire sur le paiement qui solde côté web ; cas « paiement par article, ajout d'articles, solde » absent de la journée simulée.
