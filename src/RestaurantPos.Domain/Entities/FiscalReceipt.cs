using System;
using System.Collections.Generic;
using RestaurantPos.Domain.Common;
using RestaurantPos.Domain.ValueObjects;

namespace RestaurantPos.Domain.Entities;

public enum PaymentMethod
{
    Cash = 0,
    CreditCard = 1,
    MealVoucher = 2,
    GiftCard = 3,
    RoomCharge = 4
}

public class PaymentTender
{
    public Guid Id { get; init; } = UuidV7.NewGuid();
    public Guid FiscalReceiptId { get; set; }
    public PaymentMethod Method { get; set; }
    public Money Amount { get; set; } = Money.Zero();
    public Money Tendered { get; set; } = Money.Zero();
    public Money ChangeGiven { get; set; } = Money.Zero();
}

public class FiscalReceipt
{
    public Guid Id { get; init; } = UuidV7.NewGuid();
    public required string TerminalId { get; set; }
    public required string ReceiptNumber { get; set; }
    public Guid OrderId { get; set; }
    public long SequenceNumber { get; set; }
    public Money TotalTtcAmount { get; set; } = Money.Zero();
    public Money TotalHtAmount { get; set; } = Money.Zero();
    public string TaxBreakdownJson { get; set; } = "{}";

    /// <summary>
    /// HT par taux en centimes (<c>{"10":909,"5.5":948}</c>, mêmes clés et ordre que <see cref="TaxBreakdownJson"/>), posé à la création du reçu.
    /// Colonne NON signée : hors de <c>SignatureHash</c>, elle ne change ni le hash ni le JSON signé. <c>null</c> pour les reçus antérieurs
    /// à son introduction (le FEC en déduit alors le HT de la TVA).
    /// </summary>
    public string? HtBreakdownJson { get; set; }
    public string PreviousSignatureHash { get; set; } = string.Empty;
    public string SignatureHash { get; set; } = string.Empty;
    public DateTimeOffset CreatedAtUtc { get; init; } = DateTimeOffset.UtcNow;

    // NF525 Void Support
    /// <summary>
    /// Colonne historique. Ne plus écrire ni lire dans le code applicatif.
    /// L'annulation fiscale NF525 est représentée par l'existence d'un reçu d'avoir référençant VoidedReceiptId (R4, INV-3).
    /// </summary>
    [Obsolete("Colonne historique NF525. Utiliser l'existence d'un avoir référençant VoidedReceiptId.")]
    public bool IsVoid { get; set; }
    public Guid? VoidedReceiptId { get; set; }

    public List<PaymentTender> Tenders { get; init; } = [];

    /// <summary>1 : ancienne signature (sans lignes) ; 2 : signature couvrant lignes, règlements, références et en-tête.</summary>
    public int HashVersion { get; set; } = 1;

    /// <summary>En-tête du ticket figé à l'encaissement (<see cref="ValueObjects.ReceiptContext"/>), signé en version 2.</summary>
    public string? ContextJson { get; set; }
    public List<FiscalReceiptLine> Lines { get; init; } = [];
}

/// <summary>Ligne figée d'un reçu, en insertion seule (<see cref="ValueObjects.ReceiptLineDraft"/>).</summary>
public class FiscalReceiptLine
{
    public Guid Id { get; init; } = UuidV7.NewGuid();
    public Guid ReceiptId { get; set; }
    public int LineNumber { get; set; }
    public Guid OrderItemId { get; set; }
    public required string Label { get; set; }
    public string Details { get; set; } = string.Empty;
    public int Quantity { get; set; }
    public long UnitPriceCents { get; set; }
    public decimal DiscountPercent { get; set; }
    public bool IsComp { get; set; }
    public decimal TaxRatePercent { get; set; }
    public long LineTtcCents { get; set; }
    public long LineHtCents { get; set; }
    public long CoveredTtcCents { get; set; }
    public long CoveredHtCents { get; set; }

    /// <summary>Unités choisies par un paiement par article (0 sinon ; de signe opposé sur un avoir). Signée à partir de la version 3.</summary>
    public int PaidQuantity { get; set; }

    /// <summary>Nombre de convives qui se partagent ces unités (1 par défaut). Signé à partir de la version 3.</summary>
    public int SharedBy { get; set; } = 1;

    /// <summary>Remise en montant TTC sur la ligne entière (0 sinon ; positive aussi sur un avoir). Signée à partir de la version 4.</summary>
    public long DiscountAmountCents { get; set; }
}

public class DailyFiscalClosure
{
    public Guid Id { get; init; } = UuidV7.NewGuid();
    public required string TerminalId { get; set; }
    public long ClosureSequence { get; set; }
    public DateTimeOffset PeriodStartUtc { get; set; }
    public DateTimeOffset PeriodEndUtc { get; set; }
    public Money TotalSalesTtc { get; set; } = Money.Zero();
    public Money TotalSalesHt { get; set; } = Money.Zero();
    public string TaxesSummaryJson { get; set; } = "{}";
    public string TenderTotalsJson { get; set; } = "{}";
    public long PerpetualGrandTotalCents { get; set; }
    public string PreviousSignatureHash { get; set; } = string.Empty;
    public string SignatureHash { get; set; } = string.Empty;
    public string SealedByUserName { get; set; } = string.Empty;
    public Guid SealedByUserId { get; set; }

    /// <summary>1 : ancienne signature ; 2 : signature couvrant aussi HT, total perpétuel, règlements et opérateur ; 3 : version 2 et cumul de l'exercice.</summary>
    public int HashVersion { get; set; } = 1;

    /// <summary>Cumul TTC de l'exercice : Z du poste dont la période commence dans le même exercice, celui-ci compris. Signé à partir de la version 3 (0 avant).</summary>
    public long FiscalYearTotalCents { get; set; }
}

public enum FiscalPeriodType
{
    Monthly = 1,
    Annual = 2
}

public class FiscalPeriodClosure
{
    public Guid Id { get; init; } = UuidV7.NewGuid();
    public required string TerminalId { get; set; }
    public FiscalPeriodType PeriodType { get; set; }
    public required string PeriodKey { get; set; }
    public long ClosureSequence { get; set; }
    public DateTimeOffset PeriodStartUtc { get; set; }
    public DateTimeOffset PeriodEndUtc { get; set; }
    public Money TotalTtcAmount { get; set; } = Money.Zero();
    public Money TotalHtAmount { get; set; } = Money.Zero();
    public string TaxesSummaryJson { get; set; } = "{}";
    public string TenderTotalsJson { get; set; } = "{}";
    public long PerpetualGrandTotalCents { get; set; }
    public int DailyClosureCount { get; set; }
    public string PreviousSignatureHash { get; set; } = string.Empty;
    public string SignatureHash { get; set; } = string.Empty;
    public Guid SealedByUserId { get; set; }
    public string SealedByUserName { get; set; } = string.Empty;
    public DateTimeOffset CreatedAtUtc { get; init; } = DateTimeOffset.UtcNow;
}

public class FiscalArchive
{
    public Guid Id { get; init; } = UuidV7.NewGuid();
    public Guid PeriodClosureId { get; set; }
    public FiscalPeriodType PeriodType { get; set; }
    public required string PeriodKey { get; set; }
    public required string FileName { get; set; }
    public required string FileSha256 { get; set; }
    public long FileSizeBytes { get; set; }
    public long ArchiveSequence { get; set; }
    public string PreviousSignatureHash { get; set; } = string.Empty;
    public string SignatureHash { get; set; } = string.Empty;
    public Guid CreatedByUserId { get; set; }
    public DateTimeOffset CreatedAtUtc { get; init; } = DateTimeOffset.UtcNow;
}

