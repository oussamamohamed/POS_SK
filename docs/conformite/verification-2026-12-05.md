# Vérification de conformité du logiciel de caisse

Date : 05/12/2026. Référence : [BOI-TVA-DECLA-30-10-30 du 25/03/2026](BOI-TVA-DECLA-30-10-30-20260325.md), § 50 à 420. Code vérifié : `main`, commit `2f44c7e`.

Ce document aide au développement. Il ne vaut ni avis juridique, ni audit de certification, ni attestation.

## Verdict

**En l'état, les conditions d'inaltérabilité, de conservation et d'archivage ne sont pas remplies.** Le détail des ventes n'est ni figé, ni signé, ni conservé avec le reçu, et plusieurs altérations passent la vérification des chaînes.

## Le référentiel NF525

Il n'est pas copié dans ce dossier :

- c'est le référentiel d'une certification privée (INFOCERT), pas un texte officiel ;
- la page [infocert.org/nf525](https://infocert.org/nf525/) ne proposait que des brochures, avec la mention « tous droits réservés » ; l'accès passe par une [demande de certification](https://infocert.org/demande-de-certification/). Les pages lues n'indiquent pas de prix.

Le texte qui fixe les obligations est la loi (CGI, art. 286, I-3° bis), commentée par le BOFiP, copié ici. Le BOFiP (§ 60) précise que le législateur n'a défini aucun cahier des charges ni solution technique.

## Preuve de conformité (§ 270 à 390)

Deux preuves existent : certificat d'un organisme accrédité, ou attestation individuelle de l'éditeur. **§ 375 :** l'éditeur qui atteste ne peut pas être l'assujetti à la TVA au nom duquel l'attestation est établie, sauf activité réelle et corroborée d'édition de logiciels. Un restaurant qui développe sa propre caisse doit obtenir un **certificat**. Une société d'édition qui fournit la caisse à des restaurants peut leur délivrer une attestation (modèle BOI-LETTRE-000242), nominative, avec nom, version, numéro de licence et date d'acquisition (§ 370, 375), à refaire à chaque version majeure (§ 380).

Établir un faux document est un délit (§ 400) ; le défaut de justification expose à l'amende de l'article 1770 duodecies du CGI (§ 420). **Aucune attestation ne devrait être signée tant que les écarts ci-dessous subsistent.**

## Écarts prouvés par exécution

API du serveur (copie compilée à part), base SQLite jetable, données de démonstration. « Valides » = réponse de `POST /api/fiscal/verify`.

| # | Altération | Résultat |
|---|---|---|
| A | **Parcours normal de l'application** : paiement partiel de T4 puis fusion de T4 dans T5 | la commande du reçu passe de 1 ligne à 0 ; valides |
| 1 | Moyen de paiement des règlements changé en base | valides |
| 2 | Montant des règlements changé | valides |
| 3 | Libellé et prix des articles vendus changés | valides |
| 4 | Toutes les lignes vendues supprimées | valides |
| 5 | Total HT et numéro des reçus changés | valides |
| 6 | Total perpétuel, total HT et règlements d'une clôture Z changés | valides |
| 7 | Dernier reçu supprimé | valides |
| 8 | Trois derniers reçus sur quatre supprimés, dont un déjà clôturé en Z | valides |
| 9 | Témoin : TTC d'un reçu changé sans recalcul | **rupture détectée** |
| 10 | TTC d'un reçu falsifié puis chaîne recalculée avec l'algorithme documenté, sans secret | valides |

Aucun trigger SQL ne protège `FiscalReceipts`, `PaymentTenders`, `DailyFiscalClosures` ni `JournalEntries` côté serveur : `FiscalImmutabilityInterceptor` ne bloque que les écritures passant par EF Core.

Les cas 1 à 10 supposent un accès au fichier de base. Le cas A n'en demande aucun.

## Examen par exigence

« Exécuté » renvoie au tableau ci-dessus ; « lu » = constaté dans le code seulement.

| § | Exigence | État | Constat | Preuve |
|---|---|---|---|---|
| 50 | Détail ligne par ligne (libellé, quantité, prix unitaire, HT, taux) | **Non** | `FiscalReceipt` sans ligne ; détail relu dans `OrderItems` | exécuté (A, 3, 4) |
| 80, 100 | Données inaltérables et sécurisées | **Non** | signature du reçu limitée à : précédent, terminal, numéro, date, TTC, TVA par taux | exécuté (1 à 5, 7, 8, 10) |
| 90 | Corrections par opérations de sens contraire | Oui pour les reçus | annulation = nouveau reçu négatif signé | lu |
| 90 | Idem pour les lignes de commande | **Partiel** | fusion de tables non gardée après paiement ; après annulation d'un reçu, les lignes redeviennent supprimables | A exécuté ; second point lu |
| 130 | Justificatifs conformes aux données d'origine | **Non** | ticket et duplicata reconstruits depuis la commande et les réglages actuels (`TicketDocumentBuilder`, `PrintDispatcher`) | lu |
| 150 | Mode école ou test identifié « factice » | **À traiter** | pas de mode école ; le TPE simulateur (`CardTerminal:Provider=Simulator`) produit des reçus ordinaires sans mention | lu |
| 155, 180 | Conservation de toutes les données, 6 ans | **Non** | pas de copie figée des lignes | exécuté (A) |
| 170 | Clôtures journalière, mensuelle, annuelle | Partiel | les trois existent ; la mensuelle exige des Z couvrant les reçus, l'annuelle les douze mois (ou les Z quotidiens si l'exercice ne débute pas le 1er) ; la journalière reste manuelle | lu |
| 170 | Cumuls intègres et inaltérables | **Non** | signature du Z sans total perpétuel, total HT ni règlements ; aucun recoupement Z / reçus à la vérification | exécuté (6, 8) |
| 170 | Grand total de la période comptable en cours | À confirmer | le Z porte le total de sa période, le total perpétuel et, depuis le 10/12/2026, le cumul de l'exercice (signé, Z version 3) | lu |
| 220 | Archive figée, intègre, périodicité annuelle au plus | Partiel | ZIP avec empreintes, chaîne d'archives ; contenu incomplet (§ 50) | lu |
| 230 | Format ouvert et **notice en français** jointe | **Non** | JSON ouvert ; aucune notice dans le ZIP | lu |
| 240 | Traçabilité des archives | Oui | événements `ARCHIVE_CREATED`, `ARCHIVE_EXPORTED` au journal | lu |
| 250, 260 | Archive complète avant purge | Sans objet aujourd'hui | aucune purge ; l'archive serait incomplète | lu |
| 270 à 390 | Certificat ou attestation | **Absent** | voir plus haut | |

## iPad autonome

Non exécuté. Des triggers SQL d'immuabilité existent dans `Local/` (reçus, règlements, journal, clôtures, archives), ce qui protège mieux contre une modification que le serveur. Les reçus et les signatures suivant le serveur (mêmes tables, parité), les écarts § 50, 80, 130, 180 et 230 sont présumés identiques.

## Écart dans la documentation du projet

`docs/fiscal.md` affirme que le logiciel garantit les quatre conditions. Cette affirmation est à retirer ou nuancer.

## Corrections à prévoir, par ordre

1. **Lignes figées dans chaque reçu** : table de lignes en insertion seule, avec les champs du § 50.
2. **Signature élargie** : lignes, règlements, HT, numéro, commande et reçu annulé ; total perpétuel, HT et règlements pour le Z. Nouveau format versionné.
3. **Détection des suppressions** : un événement de journal par reçu, recoupement reçus / Z / journal à la vérification.
4. **Protection en base** : triggers côté serveur, comme sur l'iPad. Une clé de signature hors de la base répondrait au cas 10.
5. **Gardes métier** : fusion refusée après paiement.
6. **Tickets et duplicatas** imprimés depuis les lignes figées.
7. **Archives** : lignes et notice en français ; FEC à revoir.
8. Clôture journalière imposée ou automatique, cumul de l'exercice, mention « simulation » avec le TPE simulateur.
9. Certificat d'un organisme accrédité (ou attestation, selon le § 375).

Aucun client n'étant en service, les points 1 et 2 peuvent changer le format sans reprise de données réelles.

## Non vérifié

- Référentiel NF525 : non consulté, ses exigences peuvent être plus strictes.
- Contenu et format du FEC au regard de l'article A.47 A-1 du LPF.
- Articles du CGI et du LPF sur Légifrance ; BOI-LETTRE-000242.
- Écritures par `/api/sync/receipt` et facturation sur chambre : non rejouées.
- Sauvegardes : ce ne sont pas des archives (§ 220) ; leur durée de conservation n'a pas été examinée.
- Altération du journal technique en base : non rejouée.

## Après correction (lignes figées et signées)

Branche `feature/recus-signes`, 05/12/2026. Mêmes altérations rejouées sur le serveur (copie compilée à part, base SQLite jetable, quatre reçus en version 2 et un Z). Le tableau « Écarts prouvés par exécution » ci-dessus décrit l'état antérieur (`2f44c7e`).

| # | Altération | Résultat |
|---|---|---|
| A | Paiement partiel puis fusion de tables | **refusée** (409 `order_locked_by_receipt`) |
| 1 | Moyen de paiement d'un règlement | **détectée** |
| 2 | Montant d'un règlement | **détectée** |
| 3 | Libellé et prix des lignes figées du reçu | **détectée** |
| 3b | Libellé et prix des articles de la commande (`OrderItems`, hors reçu) | non détectée : le reçu, son ticket et l'archive ne les lisent plus |
| 4 | Lignes figées supprimées | **détectée** |
| 5 | Total HT ; numéro du reçu | **détectées** |
| 6 | Total perpétuel ; total HT ; règlements d'un Z | **détectées** |
| 7 | Dernier reçu supprimé | non détectée |
| 8 | Trois derniers reçus sur quatre supprimés, dont des reçus clôturés en Z | non détectée |
| 9 | Témoin : TTC sans recalcul | détectée |
| 10 | TTC falsifié puis chaîne recalculée sans secret | non détectée |

La formule de signature version 2, réécrite d'après la notice jointe aux archives, redonne les signatures de la base.

Exigences : § 50 (détail ligne par ligne), § 130 (justificatifs issus des données d'origine) et § 230 (notice en français) sont traités par le code ; à faire confirmer par un certificateur. § 80, 100, 155, 170 et 180 restent partiels : points 3, 4 et 8 de la liste ci-dessus non faits. § 270 à 390 : toujours aucun certificat ni attestation. **Le logiciel n'est pas déclaré conforme.**

iPad autonome : mêmes règles, parité vérifiée par fixtures et tests ; altérations non rejouées sur une base iPad.

## Paiement par article (reçus version 3)

Branche `feature/paiement-par-article`, 06/12/2026. Les lignes figées portent `PaidQuantity` et `SharedBy`, signés en version 3 (`FiscalHashingTests`: toute modification de l'un ou de l'autre change la signature ; la version 2 les ignore). Les chaînes, X, Z, FEC et archives sont comparées entre .NET et iPad par la journée simulée (cas bouteille à 3/2/1, ligne entamée, annulation d'un reçu par article, remise refusée après paiement par article). Non rejoué : altération directe en base de `PaidQuantity` / `SharedBy` sur une copie (couverte seulement au niveau du calcul de signature). La notice jointe aux archives est à faire relire par l'organisme certificateur.

## Détection des suppressions (08/12/2026)

Branche `feature/detection-suppressions`. Une entrée `RECEIPT_ISSUED` par reçu et un recoupement reçus / clôtures / journal ([conception](../superpowers/specs/2026-12-08-detection-suppressions-design.md)). Rejeu sur le serveur (base SQLite jetable) :

| Altération | Avant | Après |
|---|---|---|
| 7. Dernier reçu supprimé | non détectée | **détectée** |
| 8. Tous les reçus sauf le premier supprimés | non détectée | **détectée** |
| Toutes les clôtures Z supprimées | non détectée | **détectée** |
| Dernière entrée du journal supprimée (celle d'un reçu) | non détectée | **détectée** |

Les altérations 1 à 6 et 9 restent détectées. Non rejoué : 10 (chaîne recalculée sans secret), toujours indétectable faute de clé. Reste indétectable : l'effacement cohérent des derniers reçus et de leurs entrées, et la suppression des dernières entrées sans document associé (connexion, sauvegarde…). Le point 3 de la liste des corrections est traité ; les points 4 et 8 ne le sont pas. **Le logiciel n'est pas déclaré conforme.**

iPad autonome : mêmes règles, couvertes par `LocalDeletionDetectionTests`.

## Protection SQL côté serveur (08/12/2026)

Branche `feature/triggers-fiscaux`. Triggers `UPDATE` / `DELETE` sur `FiscalReceipts`, `FiscalReceiptLines`, `PaymentTenders`, `DailyFiscalClosures`, `PeriodClosures`, `FiscalArchives` et `JournalEntries` (entrées chaînées), installés à chaque démarrage, bases existantes comprises. Essai sur le serveur : `UPDATE` et `DELETE` directs refusés. Ils n'arrêtent pas quelqu'un qui supprime d'abord les triggers : la détection par la vérification reste nécessaire. Du point 4 de la liste des corrections, la clé de signature hors base reste à faire. **Le logiciel n'est pas déclaré conforme.**

## Mention « simulation » (08/12/2026)

Un reçu payé par carte avec le TPE simulateur porte « SIMULATION — TICKET FACTICE », figée et signée avec le reçu (§ 150). Les encaissements en espèces de la même installation ne sont pas marqués. Non traité : les totaux X, Z et FEC incluent ces ventes sans les distinguer ; il n'y a pas de mode école. **Le logiciel n'est pas déclaré conforme.**


## Mode test Stripe (09/12/2026)

Une clé Stripe de test (`sk_test_…`, `rk_test_…`) marque les reçus payés par carte « SIMULATION — TICKET FACTICE », comme le TPE simulateur, sur le serveur et sur l'iPad autonome (même texte signé, `SimulationReceiptTests`, `LocalCardPaymentTests`). Restent : les totaux X, Z et FEC incluent ces ventes sans les distinguer ; pas de cumul de l'exercice sur le Z ; pas de mode école. **Le logiciel n'est pas déclaré conforme.**

## Ventes simulées sur X, Z et FEC (10/12/2026)

Les rapports X et Z (ticket imprimé, aperçu web, écran fiscal de l'iPad) ajoutent « Dont ventes simulées : N » avec leur montant net des avoirs. Les totaux signés du Z ne changent pas : ces ventes y restent comprises. Le FEC et l'export des ventes ne contiennent aucune écriture pour ces reçus. Serveur et iPad autonome (`SimulationReceiptTests`, `LocalCardPaymentTests`). Restent : pas de cumul de l'exercice sur le Z ; pas de mode école ; clôture journalière non imposée. **Le logiciel n'est pas déclaré conforme.**

## Cumul de l'exercice sur le Z (10/12/2026)

Chaque nouveau Z porte le cumul TTC de l'exercice : somme des Z du poste dont la période commence dans l'exercice (début réglé dans les paramètres, heure locale), lui compris. Il est signé (Z version 3) ; les Z déjà scellés gardent leur version. Imprimé sur le Z, affiché sur le web et l'iPad, exporté dans `closures.json`. Serveur et iPad autonome (`FiscalYearTotalTests`, `LocalFiscalYearTotalTests`, migration iPad V22). Restent : pas de mode école ; clôture journalière non imposée. **Le logiciel n'est pas déclaré conforme.**
