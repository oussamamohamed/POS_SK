namespace RestaurantPos.Infrastructure.Services;

/// <summary>Notice <c>LISEZMOI.txt</c> des archives. L'iPad autonome (<c>LocalArchiveNotice.swift</c>) écrit le même texte, octet pour octet.</summary>
public static class ArchiveNotice
{
    private const string Body = """
        ARCHIVE FISCALE : NOTICE DE LECTURE ET DE VÉRIFICATION

        1. Contenu

        receipts.json         reçus de la période, avec règlements et lignes
        closures.json         clôtures journalières (Z)
        period-closures.json  clôtures mensuelles et annuelle
        journal.json          journal des événements techniques (JET) de la période
        LISEZMOI.txt          cette notice
        manifest.json         identité de l'archive, nombre d'enregistrements et empreinte SHA-256 des cinq fichiers ci-dessus

        Les fichiers sont en JSON, encodés en UTF-8. Les montants sont des entiers en centimes : soit un champ dont le nom
        finit par « Cents », soit un objet { "AmountInCents": 1950, "Currency": "EUR" }. Les dates sont en UTC (ISO 8601).

        2. receipts.json

        Id, TerminalId, ReceiptNumber, OrderId : identifiant du reçu, poste émetteur, numéro imprimé, commande.
        SequenceNumber : numéro d'ordre continu (1, 2, 3...) sur le poste.
        CreatedAtUtc : date d'émission.
        TotalTtcAmount, TotalHtAmount : totaux du reçu, hors pourboire. Négatifs sur un reçu d'annulation.
        TaxBreakdownJson : TVA par taux, en centimes. HtBreakdownJson : HT par taux, en centimes.
        VoidedReceiptId : reçu annulé par celui-ci, sinon null. IsVoid : champ obsolète, toujours false.
        PreviousSignatureHash, SignatureHash : signature du reçu précédent du poste, signature de ce reçu.
        HashVersion : version de la signature, 1, 2, 3 ou 4.
        ContextJson : en-tête figé à l'encaissement (table, destination 0 = à emporter ou 1 = sur place, opérateur, raison
        sociale, adresse, SIRET, numéro de TVA, version du logiciel, numéro de certificat). null en version 1.
        Tenders : règlements. Id, FiscalReceiptId, Method (0 espèces, 1 carte, 2 titre-restaurant, 3 carte cadeau,
        4 note de chambre), Amount (montant réglé), Tendered (montant remis), ChangeGiven (rendu).
        Lines : articles figés à l'encaissement, vides en version 1. Id, ReceiptId, LineNumber (à partir de 1),
        OrderItemId, Label (libellé), Details (options), Quantity, UnitPriceCents (prix unitaire TTC, suppléments compris,
        avant remise), DiscountPercent (remise de ligne), IsComp (offert), TaxRatePercent (taux de TVA), LineTtcCents et
        LineHtCents (net de la ligne entière, remise de note répartie), CoveredTtcCents et CoveredHtCents (part payée par
        ce reçu ; la somme des CoveredTtcCents est le total TTC du reçu), PaidQuantity (unités choisies par un paiement par
        article, 0 sinon), SharedBy (convives qui se partagent ces unités, 1 par défaut ; version 3) et DiscountAmountCents
        (remise en montant TTC sur la ligne entière, 0 sinon, positive aussi sur un reçu d'annulation ; version 4).

        3. closures.json (Z)

        Id, TerminalId, ClosureSequence : identifiant, poste, numéro d'ordre continu sur le poste.
        PeriodStartUtc, PeriodEndUtc : bornes de la journée clôturée.
        TotalSalesTtc, TotalSalesHt : ventes de la période. PerpetualGrandTotalCents : cumul depuis l'origine.
        TaxesSummaryJson : TVA par taux. TenderTotalsJson : totaux par mode de règlement.
        SealedByUserId, SealedByUserName : opérateur qui a clôturé.
        PreviousSignatureHash, SignatureHash, HashVersion : chaînage et version de signature.
        FiscalYearTotalCents : cumul TTC de l'exercice (Z dont la période commence dans l'exercice), 0 avant la version 3.

        4. period-closures.json

        Id, TerminalId, PeriodType (1 mensuelle, 2 annuelle), PeriodKey (AAAA-MM ou AAAA), ClosureSequence (continu par
        poste et par type), PeriodStartUtc, PeriodEndUtc, TotalTtcAmount, TotalHtAmount, TaxesSummaryJson,
        TenderTotalsJson, PerpetualGrandTotalCents, DailyClosureCount (nombre de Z couverts), PreviousSignatureHash,
        SignatureHash, SealedByUserId, SealedByUserName, CreatedAtUtc.
        L'archive annuelle contient aussi les clôtures mensuelles de l'exercice.

        5. journal.json

        Id, LocalSequence, TerminalId, OccurredAtUtc, IdempotencyKey, EventType (nature de l'événement), PayloadJson
        (détail), ChainSequence (numéro d'ordre dans la chaîne unique du journal), PreviousHash, EntryHash, OperatorId.

        6. Signatures

        Toutes les empreintes sont des SHA-256 du texte encodé en UTF-8, écrites en hexadécimal. Le premier élément d'une
        chaîne a pour signature précédente « GENESIS_ » suivi de 64 zéros.

        Dates dans les textes signés : format aaaa-MM-jjTHH:mm:ss.fffffff+00:00, toujours sept décimales. Le JSON omet les
        décimales nulles : il faut les compléter (2025-03-15T12:34:56.12+00:00 devient 2025-03-15T12:34:56.1200000+00:00).
        Les champs *Json sont repris caractère pour caractère, après décodage de la chaîne JSON. Une valeur null est vide.

        6.1 Version 1 (reçu et Z), hexadécimal majuscule, champs séparés par « | »
        Reçu : PreviousSignatureHash|TerminalId|SequenceNumber|TotalTtcAmount|CreatedAtUtc|TaxBreakdownJson
        Z    : PreviousSignatureHash|TerminalId|ClosureSequence|TotalSalesTtc|PeriodEndUtc|TaxesSummaryJson

        6.2 Version 2, hexadécimal majuscule
        Chaque champ s'écrit longueur:valeur, où la longueur est le nombre d'octets UTF-8 de la valeur ; les champs sont
        collés sans séparateur. Identifiants en minuscules avec tirets. Taux et remises en décimal avec un point, sans
        zéros inutiles (10.00 devient 10). Booléens : 0 ou 1.
        Reçu : 2, PreviousSignatureHash, TerminalId, SequenceNumber, ReceiptNumber, OrderId, VoidedReceiptId,
        TotalTtcAmount, TotalHtAmount, CreatedAtUtc, TaxBreakdownJson, HtBreakdownJson, ContextJson ; puis le nombre de
        règlements et, pour chacun, Method, Amount, Tendered, ChangeGiven (règlements triés par ces quatre valeurs) ; puis
        le nombre de lignes et, pour chacune dans l'ordre de LineNumber, LineNumber, OrderItemId, Label, Details, Quantity,
        UnitPriceCents, DiscountPercent, IsComp, TaxRatePercent, LineTtcCents, LineHtCents, CoveredTtcCents,
        CoveredHtCents.
        Version 3 : identique, avec 3 comme premier champ et, à la fin de chaque ligne, PaidQuantity puis SharedBy.
        Version 4 : identique à la version 3, avec 4 comme premier champ et, à la fin de chaque ligne, DiscountAmountCents.
        Z : 2, PreviousSignatureHash, TerminalId, ClosureSequence, PeriodStartUtc, PeriodEndUtc, TotalSalesTtc,
        TotalSalesHt, PerpetualGrandTotalCents, TaxesSummaryJson, TenderTotalsJson, SealedByUserId, SealedByUserName.
        Z version 3 : identique, avec 3 comme premier champ et FiscalYearTotalCents à la fin.

        6.3 Journal, hexadécimal minuscule
        PreviousHash|ChainSequence|EventType|OccurredAtUtc|TerminalId|OperatorId|PayloadJson
        Les entrées sans ChainSequence sont antérieures au chaînage et ne se vérifient pas.

        6.4 Clôtures de période, hexadécimal minuscule
        PreviousSignatureHash|TerminalId|PeriodType|PeriodKey|TotalTtcAmount|TotalHtAmount|TaxesSummaryJson|TenderTotalsJson|PerpetualGrandTotalCents|PeriodEndUtc

        6.5 Archives, hexadécimal minuscule
        signature précédente|PeriodType|PeriodKey|empreinte SHA-256 du fichier ZIP (minuscule)|date de création (createdAtUtc du manifeste)
        La signature de l'archive et l'empreinte du ZIP sont conservées par le logiciel, hors du ZIP ; elles figurent aussi
        dans le journal (événement de création d'archive), postérieur à la période archivée.

        7. Méthode de vérification

        1) Calculer l'empreinte SHA-256 (hexadécimal minuscule) de chaque fichier et la comparer à manifest.json.
        2) Comparer l'empreinte du ZIP entier à celle que le logiciel a conservée à la création de l'archive.
        3) Reçus : par poste, dans l'ordre de SequenceNumber, vérifier que les numéros se suivent, que
           PreviousSignatureHash est la signature du reçu précédent, que HashVersion ne redescend jamais, puis recalculer
           SignatureHash avec la formule de sa version.
        4) Z : même contrôle, dans l'ordre de ClosureSequence.
        5) Clôtures de période et journal : même contrôle avec leurs formules.
        6) Le premier élément d'une période se rattache au dernier de l'archive précédente.

        Limite : ces contrôles ne révèlent pas à eux seuls la suppression des derniers éléments d'une chaîne, ni une chaîne
        entièrement recalculée.
        """;

    public static readonly string Text = (Body + "\n").ReplaceLineEndings("\n");
}
