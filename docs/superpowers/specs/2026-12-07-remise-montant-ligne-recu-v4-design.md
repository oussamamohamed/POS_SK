# Remise en montant sur un article et reçu signé version 4

Date : 2026-12-07. Suite de la remise en % par article (commit `c139a92`).

## Intention

En salle, le responsable veut retirer un montant fixe d'un article précis (« −2 € sur ce plat »), comme il peut déjà retirer un pourcentage. Le client doit voir le geste sur le ticket imprimé, pour le % comme pour le €. La remise reste traçable (motif, auteur, audit) et signée dans le reçu NF525.

## Objectifs

- Remise en euros sur une ligne de commande : serveur, web, iPad connecté, iPad autonome.
- Reçu signé version 4 : la remise en montant de chaque ligne fait partie de la signature.
- Ticket imprimé : sous chaque ligne remisée, une ligne « Remise −10 % … −0,75 € » ou « Remise … −2,00 € ».

## Non-objectifs

- Cumuler % et € sur une même ligne.
- Remise en montant par unité.
- Changer la remise globale de la commande.

## Anti-objectifs

- Toucher un reçu déjà émis ou sa vérification : les reçus v1, v2 et v3 se vérifient avec leur formule d'origine.
- Un centime d'écart entre .NET et Swift sur un total, une TVA, une part de paiement par article ou une signature.
- Modifier un script de migration iPad déjà publié.

## Règles

- **Où** : la remise en montant s'applique au total de la ligne (prix unitaire + options) × quantité, pas à chaque unité.
- **Exclusive** : une ligne porte soit un %, soit un montant, soit rien. Appliquer l'un remet l'autre à zéro. Une ligne offerte n'accepte ni l'un ni l'autre.
- **Validation** (mêmes messages que la remise globale et le % de ligne) : valeur ≥ 0, 2 décimales au plus, motif obligatoire si valeur > 0, manager ou admin, commande sans reçu actif, ligne existante et non offerte ; % ≤ 100. Valeur 0 : retire la remise de la ligne, sans audit.
- **Plafond** : TTC de la ligne = max(0, base − montant). Le montant enregistré n'est pas modifié quand une annulation réduit la quantité : le calcul plafonne. L'économie journalisée est l'écart réel avant/après, comme pour le %.
- **Paiement par article** : aucune règle nouvelle. Le net de la ligne (après remise de ligne, puis part de remise globale) se répartit déjà en parts égales par unité (`SplitEqually`, reste aux premières parts) ; la remise en € s'y fond au prorata, au centime.
- **TVA** : le TTC de ligne remisé entre dans la ventilation par taux existante (`TaxAllocation.Allocate`, plus fort reste).
- **Remise globale** : calculée sur la somme des lignes après remises de ligne, comme aujourd'hui avec le %.

## Approches considérées

1. **Colonne de montant à côté du %** (retenue par l'utilisateur). `DiscountAmountCents` (entier, centimes, défaut 0) sur `OrderItems` et `FiscalReceiptLines`. Seul ce champ s'ajoute au texte signé en v4. Aucune donnée à convertir ; migration iPad V20 = deux `ADD COLUMN`. Défaut : deux champs à lire au lieu d'un « type + valeur ».
2. **Remplacer le % par « type + valeur »** : modèle plus net, mais conversion des lignes existantes, cohabitation avec `DiscountPercent` déjà signé en v2/v3, changement du sens d'une colonne publiée. Écartée.
3. **Fausse ligne « Remise » négative** : aucune colonne, mais la ligne passerait dans les bons cuisine, le stock, le paiement par article, les annulations, et sa TVA n'aurait pas de taux naturel. Écartée.

## Conception

### Domaine et serveur (.NET)

- `OrderItem.DiscountAmountCents` (long). `CalculateTotalTtc` : offert → 0 ; % > 0 → règle actuelle ; montant > 0 → `max(0, base − montant)` ; sinon base.
- `OrderDiscounts` (totaux remises/offerts) compte l'écart réel des lignes remisées en montant.
- Schéma : `ApplySchema` ajoute `OrderItems.DiscountAmountCents INTEGER NOT NULL DEFAULT 0` et `FiscalReceiptLines.DiscountAmountCents INTEGER NOT NULL DEFAULT 0`.
- Route `POST /api/orders/{orderId}/items/{itemId}/discount` : corps `{ type, value, reason, operatorId }`, `type` = `DiscountType` (0 pourcentage, 1 montant en euros). Sans `type`, l'ancien corps `{ percent, reason }` reste accepté. Service `DiscountOrderItemAsync(orderId, itemId, type, value, reason, operatorId)` ; audit `OrderDiscountAudit` avec `DiscountType.FixedAmount` et la valeur en euros.
- `ActiveOrderLineDto` expose `DiscountAmount` (euros, comme les autres montants du DTO).
- `ReceiptTaxCalculator` / `ReceiptLineDraft` portent `DiscountAmountCents` ; `CheckoutPaymentService` le recopie dans `FiscalReceiptLine`. Dans un avoir, il reste positif (comme `DiscountPercent`) : seuls quantité et montants TTC/HT s'inversent.
- Reçus émis en `HashVersion = 4`. `FiscalHashing.ReceiptCanonical`, version ≥ 4 : `DiscountAmountCents` ajouté à la fin de chaque ligne (après `PaidQuantity`, `SharedBy`). `ReceiptHash` choisit v4 pour `HashVersion >= 4`.
- Vérification de chaîne, archive (`ArchiveNotice` décrit le champ et la version 4), FEC : lisent le champ ; aucune règle comptable nouvelle (le FEC part des TTC/HT de ligne déjà remisés).
- Ticket : `AppendFrozenLines` ajoute sous une ligne remisée (% ou montant, non offerte, hors paiement par article) `Remise −10 %` ou `Remise`, montant `−(prix unitaire × quantité − TTC de ligne)`. Nouvelle clé `.resx` `receipt.line_discount` (FR/EN/AR). Le chemin non figé (reçu v1) affiche la même ligne depuis l'`OrderItem`.

### Web

- Modale Remise : la cible de ligne devient « Remise : 1x Plat (…) » avec boutons € et choix d'unité. Envoi `{ type, value, reason }`.
- Ticket écran : badge `-10%` ou `-2,00 €` ; `lineCents` applique la règle montant.

### iPad (PosKit + app)

- `OrderLine.discountAmount` / `CartLine.discountAmount` (Money) ; `OrderMath.lineTotal`, `OrderDiscounts`, `CashMath` appliquent la règle.
- `PosAPI.discountItem(orderId:lineId:type:value:reason:operatorId:)` remplace la signature en % (HTTP, InMemory, Local) ; `TicketStore.discountLine`, `DiscountSheet` (€ réactivé pour une ligne), badge `TicketPanel`.
- Autonome : migration `schemaV20` (deux `ADD COLUMN`), `LocalOrderRepository` lit/écrit la colonne, `LocalPosAPI.discountItem` mêmes messages ; `FiscalHashing.swift` v4, `FiscalReceiptMath` porte le champ, reçus émis en v4 ; archive, FEC, ticket (`Printing/`) comme côté .NET.

### Fichiers de référence à régénérer

`fiscal_reference.json` (reçu v4 avec ligne remisée en €), `line_selection_reference.json` (paiement par article d'une ligne remisée en €), `archive_reference.json`, `fec_reference.json`, `ticket_document_reference.json`, et les fixtures de commande capturées dont `ActiveOrderLineDto` change. Commandes `WRITE_*_FIXTURE=1` : `docs/parite-dotnet-swift.md`.

## Tests qui prouvent le tout

- .NET : calcul (plafond, exclusivité, offert refusé), route (validation, audit, retrait, ancien corps), reçu v4 signé et vérifié, reçu v3 toujours vérifié, paiement par article au prorata, ticket avec ligne Remise.
- Swift : mêmes cas en autonome, signatures identiques aux fixtures, migration V20 sur une base V19.
- Web : remise en € sur une ligne, badge, total, HT + TVA = TTC.

## Laissé au constructeur

- Découpage des tâches et ordre des commits.
- Libellés exacts du badge et de la ligne de ticket dans les trois langues, dans le style des clés existantes.
- Forme interne des helpers, pourvu que .NET et Swift arrondissent pareil.

## Choix de l'assistant (à vérifier)

- Corps de route rétrocompatible : un ancien client qui n'envoie que `percent` continue de fonctionner.
- iPad à jour sur un serveur pas encore mis à jour (le web, servi par le serveur, est toujours à sa version) : l'iPad envoie aussi `percent` pour une remise en %, et ne propose le € sur une ligne que si les lignes de commande du serveur contiennent `discountAmount` (champ facultatif au décodage). Sinon un ancien serveur lirait `percent` absent = 0 et effacerait la remise.
- `DiscountAmountCents` positif dans l'avoir.
- Ligne Remise du ticket absente en paiement par article (la part payée est déjà nette).
- Montant en € stocké tel quel, plafonné au calcul.
