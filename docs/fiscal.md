# Conformité Fiscale NF525 (Loi Anti-Fraude TVA)

Documentation d'architecture, formules cryptographiques et procédures opérationnelles relatives à la conformité NF525 de **POS_SK**.

---

## 1. Cadre Réglementaire & Piliers NF525

L'article 286, I-3° bis du Code Général des Impôts (CGI) impose quatre conditions : inaltérabilité, sécurisation, conservation et archivage des données d'encaissement. **Ce logiciel n'est ni certifié ni attesté, et ne les remplit pas toutes** : voir la [vérification de conformité](conformite/verification-2026-12-05.md) et les écarts restants (§ 6). Les mécanismes en place :

- **Inaltérabilité (R1)** : le logiciel n'offre ni modification ni suppression d'une écriture fiscale ; les corrections passent par des tickets d'annulation.
- **Sécurisation (R2)** : empreintes SHA-256 enchaînées au document précédent.
- **Conservation (R3)** : chaque reçu porte ses lignes et son en-tête figés ; données consultables et vérifiables.
- **Archivage (R4)** : archives ZIP périodiques avec empreintes, chaînées entre elles, accompagnées d'une notice en français.

---

## 2. Chaînes Cryptographiques & Formules de Signature

Toutes les chaînes utilisent l'algorithme **SHA-256** calculé sur une chaîne UTF-8. Les champs sont séparés par un tube (`|`), sauf pour les reçus et les Z en version 2 (ci-dessous).
Chaque reçu et chaque Z porte `HashVersion` : 1 (formule historique), 2 (reçus à lignes figées ; Z antérieurs au cumul de l'exercice), 3 (paiement par article ; tout nouveau Z : cumul de l'exercice) ou 4 (tout nouveau reçu : remise en montant par ligne). Dans une chaîne, la version ne redescend jamais.
En version 2, chaque champ s'écrit `longueur:valeur` (longueur en octets UTF-8), sans séparateur : voir `FiscalHashing.ReceiptCanonicalV2` / `ClosureCanonicalV2`.
Le hachage initial de genèse (`GenesisHash`) pour le premier élément d'une chaîne est composé du préfixe `GENESIS_` suivi de 64 zéros :
`GENESIS_0000000000000000000000000000000000000000000000000000000000000000`

### 2.1 Chaîne des Reçus Fiscaux (`FiscalReceipt`)
- **Portée** : partitionnée par terminal (`terminalId`).
- **Version 2** : `2`, précédent, terminal, séquence, numéro, commande, reçu annulé, TTC, HT, date, TVA par taux, HT par taux, en-tête figé (`ContextJson`), puis les règlements et les lignes (`FiscalReceiptLines`), chacun précédés de leur nombre.
- **Version 3** : identique à la version 2 avec `3` en premier champ et, à la fin de chaque ligne, `PaidQuantity` (unités choisies lors d'un paiement par article, 0 sinon) puis `SharedBy` (convives, 1 par défaut). L'annulation reprend `SharedBy` et nie `PaidQuantity`.
- **Version 4** : identique à la version 3 avec `4` en premier champ et, à la fin de chaque ligne, `DiscountAmountCents` (remise en montant TTC sur la ligne entière, 0 sinon). L'annulation la reprend positive alors que `LineTtcCents` est nié.
- **Formule version 1** :
  ```
  SHA256(previousHash|terminalId|sequenceNumber|amountCents|timestampUtc:O|taxBreakdownJson)
  ```
- **Format de sortie** : hexadécimal majuscule (`Convert.ToHexString`).
- **Détails des champs** :
  - `previousHash` : signature du ticket précédent sur ce terminal (ou `GenesisHash`).
  - `terminalId` : identifiant du terminal émetteur (`T01`, `T02`, etc.).
  - `sequenceNumber` : séquence incrémentale continue 1, 2, 3... sans rupture.
  - `amountCents` : montant TTC en centimes entiers (`long`).
  - `timestampUtc:O` : horodatage ISO 8601 UTC au format standard (`yyyy-MM-ddTHH:mm:ss.fffffff+00:00`).
  - `taxBreakdownJson` : dictionnaire des montants de TVA sérialisé en JSON canonique. Il vient de `Order.CalculateTaxBreakdown` : taux effectif (y compris à emporter), groupes par taux croissant, remise de commande répartie au plus fort reste.

### 2.2 Chaîne des Clôtures Journalières Z (`DailyFiscalClosure`)
- **Portée** : partitionnée par terminal (`terminalId`).
- **Version 2** : `2`, précédent, terminal, séquence, début, fin, TTC, HT, total perpétuel, TVA, règlements, identifiant et nom de l'opérateur.
- **Version 3** : identique à la version 2 avec `3` en premier champ et, à la fin, `FiscalYearTotalCents` : cumul TTC de l'exercice, somme des Z du poste dont la période commence dans le même exercice (début réglé par `FiscalYearStartMonth` / `FiscalYearStartDay`, heure locale), celui-ci compris. Imprimé « Cumul de l'exercice » sur le Z, affiché sur le web et l'iPad.
- **Formule version 1** :
  ```
  SHA256(previousHash|terminalId|closureSequence|totalSalesTtcCents|periodEndUtc:O|taxesSummaryJson)
  ```
- **Format de sortie** : hexadécimal majuscule.
- **Détails des champs** :
  - `previousHash` : signature de la clôture Z précédente sur ce terminal.
  - `closureSequence` : séquence de clôture journalière Z1, Z2, Z3...
  - `totalSalesTtcCents` : chiffre d'affaires TTC de la journée sur ce terminal.
  - `periodEndUtc:O` : date et heure de clôture effective.
  - `taxesSummaryJson` : ventilation de la TVA du Z.

### 2.3 Chaîne du Journal des Événements Techniques (JET - `TechnicalJournalEntry`)
- **Portée** : globale au restaurant (chaîne unique tous terminaux confondus).
- **Formule** :
  ```
  SHA256(previousHash|chainSequence|eventType|occurredAtUtc:O|terminalId|operatorId|payloadJson)
  ```
- **Format de sortie** : hexadécimal minuscule (`Convert.ToHexStringLower`).
- **Événements tracés** :
  - `Z_CLOSURE` : exécution d'un rapport Z journalier.
  - `PERIOD_CLOSURE` : clôture mensuelle ou annuelle.
  - `RECEIPT_ISSUED` : un par reçu signé (vente et annulation), dans la même transaction. Charge utile `ReceiptId`, `ReceiptNumber`, `TerminalId`, `SequenceNumber`, `SignatureHash`. Masqué du journal du jour.
  - `RECEIPT_VOIDED` : annulation de reçu par contre-passation.
  - `DUPLICATE_PRINTED` : réimpression d'un duplicata (ticket de caisse, clôture Z scellée ou job d'impression ; le champ `documentType` du payload distingue le type).
  - `DEVICE_PAIRED`, `DEVICE_REVOKED` : appairage et révocation de terminaux iPad.
  - `FISCAL_SETTINGS_CHANGED` : modification de l'identité légale (SIREN, raison sociale, exercice fiscal).
  - `FEC_EXPORTED` : génération d'un export comptable FEC.
  - `SALES_CSV_EXPORTED` : export CSV des ventes pour l'expert-comptable.
  - `ARCHIVE_CREATED`, `ARCHIVE_EXPORTED` : création et extraction d'archives fiscales scellées.

### 2.4 Chaîne des Clôtures de Période (`FiscalPeriodClosure`)
- **Portée** : partitionnée par terminal (`terminalId`) et type (`Monthly` = 1, `Annual` = 2).
- **Formule** :
  ```
  SHA256(previousHash|terminalId|periodType|periodKey|totalTtcCents|totalHtCents|taxesJson|tendersJson|perpetualGrandTotalCents|periodEndUtc:O)
  ```
- **Format de sortie** : hexadécimal minuscule.
- **Règles métier** :
  - `periodKey` : `YYYY-MM` pour mensuelle, `YYYY` pour annuelle (ou clé d'exercice décalé).
  - Total calculé à partir de la somme exacte au centime des clôtures Z de la période.
  - Grand total perpétuel repris de la dernière clôture journalière Z.
  - Répétition interdite (code erreur HTTP 409 `period_already_closed`).

### 2.5 Chaîne des Archives Fiscales Scellées (`FiscalArchive`)
- **Portée** : globale au restaurant.
- **Formule (R1 Archive Chaining)** :
  ```
  SHA256(previousHash|periodType|periodKey|fileSha256|createdAtUtc:O)
  ```
- **Format de sortie** : hexadécimal minuscule.
- **Détails des champs** :
  - `fileSha256` : empreinte SHA-256 du fichier ZIP d'archive complet stocké sur disque.
  - `createdAtUtc:O` : date et heure de génération de l'archive.

---

## 3. Inaltérabilité & Sécurité des Données

### 3.1 Intercepteur EF Core (`FiscalImmutabilityInterceptor`)
Pour interdire toute tentative logicielle de modification directe ou de suppression des enregistrements fiscaux, un intercepteur EF Core est enregistré au niveau du pipeline de persistance :
- `SavingChangesAsync` inspecte le `ChangeTracker` d'Entity Framework.
- Toute entité de type `FiscalReceipt`, `FiscalReceiptLine`, `DailyFiscalClosure`, `TechnicalJournalEntry`, `FiscalPeriodClosure` ou `FiscalArchive` dont le statut est `EntityState.Modified` ou `EntityState.Deleted` lève immédiatement une `InvalidOperationException` dont le message nomme l'entité (par ex. « NF525 INV-3: Fiscal receipts are append-only and immutable. »). `PaymentTender` et les entrées JET chaînées sont protégés de la même façon ; les entrées JET héritées (sans `ChainSequence`) restent modifiables.

Le serveur n'a pas de triggers SQL sur ces tables ; l'iPad autonome en a, `FiscalReceiptLines` comprise (V18).

Dès qu'un reçu actif existe sur une commande, la fusion de tables, la remise de commande, l'article offert et le changement de destination sont refusés (`409 order_locked_by_receipt`). Ajout d'articles, transfert vers une table libre et paiement du solde restent permis.

Tickets et duplicatas d'un reçu en version 2 sont imprimés depuis ses lignes et son `ContextJson`, avec le montant couvert et la mention de paiement partiel le cas échéant.

### 3.2 Gestion des Annulations (Contre-passation)
Aucun ticket n'est jamais supprimé physiquement :
1. Un reçu original reste intact dans la base et dans sa chaîne.
2. L'annulation crée un nouveau `FiscalReceipt` de type annulation (liée à l'original par `VoidedReceiptId` ; `IsVoid` est obsolète et n'est plus écrit), signé dans la chaîne courante du terminal émetteur avec un montant TTC et des bases TVA négatives.
3. Un événement JET `RECEIPT_VOIDED` est automatiquement journalisé dans la transaction.

---

## 4. Procédures Opérationnelles

### 4.1 Clôture Journalière (Z)
1. **Contrôle préalable** : aucune commande ne doit être en cours sur les tables ou au comptoir. Si des commandes restent ouvertes, le Z est refusé (`409 has_open_orders`).
2. **Rapport X (Aperçu)** : consultation à tout moment sans scellement ni incrémentation de séquence.
3. **Exécution du Z** :
   - Calcul des cumuls de la journée (TTC, HT, ventilation TVA, ventilation règlements).
   - Mise à jour du Grand Total perpétuel (cumul continu depuis la mise en service).
   - Scellement du Z avec la signature de chaîne.
   - Enregistrement dans le JET (`Z_CLOSURE`).
   - Impression automatique du ticket Z scellé sur imprimante thermique.

### 4.2 Clôtures Périodiques (Mois & Année)
1. Sélectionner le type (Mensuelle ou Annuelle) et la période (`YYYY-MM` ou `YYYY`).
2. Le système vérifie que la période est échue et que toutes les clôtures journalières sous-jacentes sont présentes sans rupture.
3. Validation du cumul exact et scellement dans la chaîne `period_closures`.

### 4.3 Duplicatas de Tickets et Rapports
1. Toute réimpression d'un ticket de caisse ou d'une clôture Z requiert l'action explicite d'un opérateur.
2. Le système incrémente le compteur de duplicata propre au document (`DuplicateNumber`).
3. Le document imprimé (image ESC/POS et texte) comporte obligatoirement la mention en tête :
   `DUPLICATA n°N` (gras, grande taille)
4. Un événement `DUPLICATE_PRINTED` est consigné dans le JET, même si aucune imprimante n'est disponible (`printQueued = false` dans le payload).
5. Un duplicata est reconstruit depuis les données figées du reçu (lignes, `ContextJson`) avec la mise en page de la version installée. Revenir à une version antérieure du logiciel après le premier reçu version 4 casse la vérification des chaînes (`signature_mismatch` ou `version_downgrade`).

### 4.4 Archivage et Conservation (6 ans)
1. Les archives sont générées à partir des clôtures de période (`POST /api/fiscal/archives`).
2. Chaque archive est un fichier ZIP contenant :
   - `manifest.json` : métadonnées de l'archive, versions, date d'extraction, empreinte des fichiers internes.
   - `receipts.json` : tickets fiscaux de la période avec signatures, règlements, lignes, en-tête figé et version.
   - `LISEZMOI.txt` : notice en français (fichiers, champs, unités, formules de signature, méthode de vérification), listée avec son empreinte dans le manifeste (`ArchiveNotice` / `LocalArchiveNotice`, texte identique).
   - `closures.json` : ensemble des clôtures journalières Z de la période.
   - `period-closures.json` : la clôture de période de référence.
   - `journal.json` : extrait du journal JET correspondant à la période.
3. Le fichier ZIP est scellé avec son empreinte SHA-256 et consigné dans la table `FiscalArchives` sous le répertoire configuré (`Archives:Path`, par défaut `archives/`).
4. Toute extraction/téléchargement trace un événement `ARCHIVE_EXPORTED` dans le JET.

---

## 5. Procédures de Contrôle & Audit

### 5.1 Vérification de l'Intégrité des Chaînes
Accessible depuis l'écran Fiscal Web et iPad :
1. Clic sur **« Vérifier les chaînes »** (`POST /api/fiscal/verify`).
2. Le service `FiscalChainVerificationService` recharge l'intégralité des enregistrements et recalcule pas à pas chaque signature :
   - Chaîne des reçus par terminal (`receipts`).
   - Chaîne des clôtures journalières par terminal (`z_closures`).
   - Chaîne du journal technique JET (`journal`).
   - Chaîne des clôtures de période (`period_closures`).
   - Chaîne des archives (`archives`).
3. En cas d'anomalie, l'audit identifie précisément le document altéré, la séquence et la nature du problème :
   - `sequence_gap` : numéro de séquence manquant.
   - `previous_hash_mismatch` : liaison rompue avec le document précédent.
   - `signature_mismatch` : données du document altérées.
   - `version_downgrade` : version de signature inférieure à celle du document précédent.
   Une rupture est journalisée (`CHAIN_BREAK_DETECTED`, première chaîne rompue). Le mode autonome de l'iPad fait la même vérification sur sa base (`LocalFiscalRepository.verifyAllChains`, mêmes chaînes, codes et références).

### 5.2 Vérification Externe d'une Archive ZIP
En cas de contrôle fiscal ou d'audit indépendant :
1. Téléverser le fichier d'archive ZIP sur l'endpoint `POST /api/fiscal/archives/verify`.
2. Le serveur calcule l'empreinte SHA-256 du fichier reçu, la compare à la base d'archives enregistrée et vérifie l'intégrité de la chaîne cryptographique des archives.
3. Statuts possibles :
   - `isValid: true` : archive intègre et authentique.
   - `hash_mismatch` : le fichier ZIP a été corrompu ou altéré depuis sa création.
   - `unknown_archive` : archive non reconnue par le système.
   - `chain_break` : rupture dans la chronologie des archives.

### 5.3 Export FEC (Fichier des Écritures Comptables)
- Prescriptions de l'article A.47 A-1 du Livre des Procédures Fiscales : conformité **à valider** (Test Compta Demat / expert-comptable).
- Délimité par tabulations (`\t`, certain), 18 champs, sans séparateur de milliers, point pour décimales (deux décimales, culture invariante) : voir `FecExportService.FormatFecLine`. Séparateur décimal point ou virgule : **non vérifié**, à valider avec Test Compta Demat / l'expert-comptable.
- Équilibré au centime entre Débit et Crédit, pour chaque écriture (sauf reçu historique hors règle, volontairement déséquilibré car repris tel quel) : l'excédent de règlement au-delà du TTC du reçu (pourboire ; l'API refuse tout surpaiement hors pourboire, mais le libellé reste neutre : « Excedent de reglement / pourboire » (sans accents)) est crédité au compte 468600 « Pourboires et excedents de reglement a reverser » (débité pour une annulation), et le HT négatif d'un reçu d'annulation est écrit en débit du compte 706.
- Le HT par taux est exact au centime pour les reçus récents : le reçu persiste sa colonne `HtBreakdownJson` (HT par taux en centimes, mêmes clés et même ordre que `TaxBreakdownJson`, annulation = valeurs miroirs), posée à la création par `ReceiptTaxCalculator`. Cette colonne est signée en version 2, **non signée** sur les reçus en version 1 ; elle reste immuable (posée à l'INSERT uniquement). Le FEC l'utilise telle quelle pour ventiler les comptes 706. Sur les reçus en version 1 (colonne non signée), elle n'est reprise que si elle est cohérente avec le reçu signé : mêmes taux que `TaxBreakdownJson`, Σ|HT| = |TTC| − Σ|TVA signée|, et pour chaque taux > 0 un HT dans la plage compatible avec la TVA au centime. Sinon (JSON illisible, somme fausse, taux différents, ventilation hors plage) le FEC applique le repli legacy sans exception. Les reçus sans `HtBreakdownJson` (reçus antérieurs à la colonne, ainsi que leurs annulations, valeur `NULL`) gardent aussi ce repli : HT déduit de la TVA par taux du JSON signé, total HT exact mais répartition entre taux bas pouvant s'écarter de quelques centimes.
- Nom normalisé : `<SIREN>FEC<YYYYMMDD>.txt`.

### 5.4 Export CSV des ventes (expert-comptable)
- `GET /api/fiscal/sales-csv?from=AAAA-MM-JJ&to=AAAA-MM-JJ` : écritures agrégées par jour et par compte, au solde, avec les comptes et la ventilation du FEC. UTF-8 avec BOM, séparateur `;`, virgule décimale, pièce `VT<AAAAMMJJ>`.
- Le jour est la date locale du restaurant, alors que le FEC date en UTC : les deux peuvent différer sur les ventes faites autour de minuit.
- Ce n'est pas un document fiscal. Numéros de compte et import à valider avec l'expert-comptable.
- Validable par l'outil officiel de la DGFiP **« Test Compta Demat »**.

---

### Recoupement reçus / clôtures / journal

La vérification contrôle aussi les chaînes entre elles (`FiscalCrossCheck.cs`, miroir `LocalFiscalRepository+CrossCheck.swift`) :

| `kind` | Chaîne | Sens |
|---|---|---|
| `missing_receipt` | `receipts` | une entrée `RECEIPT_ISSUED` n'a plus son reçu |
| `missing_closure` | `z_closures`, `period_closures` | une entrée de clôture n'a plus sa clôture |
| `missing_journal_entry` | `journal` | un reçu ou une clôture sans entrée (à partir du premier numéro journalisé) |
| `total_mismatch` | `z_closures` | le total d'une Z diffère de la somme des reçus de sa période |

## 6. Écarts restants

- Effacement cohérent des derniers reçus **et** de leurs entrées du journal : non détecté (aucune trace hors de la base).
- Chaîne entière recalculée par qui accède au fichier de base : non détectée (pas de clé de signature hors base).
- Triggers SQL (serveur et iPad) : ils refusent `UPDATE` et `DELETE` sur les tables fiscales (`fiscal_append_only` côté serveur, `FiscalSchema.cs`), mais qui accède au fichier de base peut les supprimer avant de modifier.
- Clôture journalière non imposée ; FEC à valider.
- Note provisoire avant paiement non traitée ; `/api/sync/receipt` fige une ligne « Vente … » à 10 % pour une commande inconnue.
- Notice et format des lignes non relus par un organisme certificateur ; référentiel NF525 non consulté.
- Ni certificat ni attestation.
