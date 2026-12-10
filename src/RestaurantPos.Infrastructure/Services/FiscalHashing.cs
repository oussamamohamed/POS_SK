using System.Globalization;
using System.Security.Cryptography;
using System.Text;
using RestaurantPos.Domain.Entities;

namespace RestaurantPos.Infrastructure.Services;

public static class FiscalHashing
{
    public static string ComputeSha256(string rawData, bool lowerCase = false)
    {
        byte[] bytes = Encoding.UTF8.GetBytes(rawData);
        byte[] hashBytes = SHA256.HashData(bytes);
        return lowerCase ? Convert.ToHexStringLower(hashBytes) : Convert.ToHexString(hashBytes);
    }

    public static string ComputeReceiptHash(
        string previousHash,
        string terminalId,
        long sequenceNumber,
        long amountCents,
        DateTimeOffset timestampUtc,
        string taxBreakdownJson)
    {
        string rawData = $"{previousHash}|{terminalId}|{sequenceNumber}|{amountCents}|{timestampUtc:O}|{taxBreakdownJson}";
        return ComputeSha256(rawData, lowerCase: false);
    }

    /// <summary>Signature d'un reçu selon sa version (1 : formule historique).</summary>
    public static string ReceiptHash(FiscalReceipt r)
    {
        ArgumentNullException.ThrowIfNull(r);
        return r.HashVersion >= 4 ? ComputeSha256(ReceiptCanonicalV4(r))
            : r.HashVersion >= 3 ? ComputeSha256(ReceiptCanonicalV3(r))
            : r.HashVersion >= 2 ? ComputeSha256(ReceiptCanonicalV2(r))
            : ComputeReceiptHash(r.PreviousSignatureHash, r.TerminalId, r.SequenceNumber, r.TotalTtcAmount.AmountInCents, r.CreatedAtUtc, r.TaxBreakdownJson);
    }

    /// <summary>Signature d'une clôture Z selon sa version (1 : formule du reçu appliquée au total et à la fin de période).</summary>
    public static string ClosureHash(DailyFiscalClosure c)
    {
        ArgumentNullException.ThrowIfNull(c);
        return c.HashVersion >= 3 ? ComputeSha256(ClosureCanonicalV3(c))
            : c.HashVersion == 2
            ? ComputeSha256(ClosureCanonicalV2(c))
            : ComputeReceiptHash(c.PreviousSignatureHash, c.TerminalId, c.ClosureSequence, c.TotalSalesTtc.AmountInCents, c.PeriodEndUtc, c.TaxesSummaryJson);
    }

    public static string ReceiptCanonicalV2(FiscalReceipt r) => ReceiptCanonical(r, 2);

    /// <summary>Version 3 : version 2 avec, à la fin de chaque ligne, <c>PaidQuantity</c> et <c>SharedBy</c> (paiement par article).</summary>
    public static string ReceiptCanonicalV3(FiscalReceipt r) => ReceiptCanonical(r, 3);

    /// <summary>Version 4 : version 3 avec, à la fin de chaque ligne, <c>DiscountAmountCents</c> (remise en montant).</summary>
    public static string ReceiptCanonicalV4(FiscalReceipt r) => ReceiptCanonical(r, 4);

    private static string ReceiptCanonical(FiscalReceipt r, int version)
    {
        ArgumentNullException.ThrowIfNull(r);
        var text = new StringBuilder();
        Add(text, version, r.PreviousSignatureHash, r.TerminalId, r.SequenceNumber, r.ReceiptNumber, r.OrderId, r.VoidedReceiptId,
            r.TotalTtcAmount.AmountInCents, r.TotalHtAmount.AmountInCents, r.CreatedAtUtc, r.TaxBreakdownJson, r.HtBreakdownJson, r.ContextJson,
            r.Tenders.Count);
        foreach (var t in r.Tenders.OrderBy(t => (int)t.Method).ThenBy(t => t.Amount.AmountInCents)
                     .ThenBy(t => t.Tendered.AmountInCents).ThenBy(t => t.ChangeGiven.AmountInCents))
        {
            Add(text, (int)t.Method, t.Amount.AmountInCents, t.Tendered.AmountInCents, t.ChangeGiven.AmountInCents);
        }

        Add(text, r.Lines.Count);
        foreach (var l in r.Lines.OrderBy(l => l.LineNumber))
        {
            Add(text, l.LineNumber, l.OrderItemId, l.Label, l.Details, l.Quantity, l.UnitPriceCents, l.DiscountPercent, l.IsComp, l.TaxRatePercent,
                l.LineTtcCents, l.LineHtCents, l.CoveredTtcCents, l.CoveredHtCents);
            if (version >= 3)
            {
                Add(text, l.PaidQuantity, l.SharedBy);
            }

            if (version >= 4)
            {
                Add(text, l.DiscountAmountCents);
            }
        }

        return text.ToString();
    }

    public static string ClosureCanonicalV2(DailyFiscalClosure c) => ClosureCanonical(c, 2);

    /// <summary>Version 3 : version 2 suivie de <c>FiscalYearTotalCents</c> (cumul de l'exercice, BOFiP § 170).</summary>
    public static string ClosureCanonicalV3(DailyFiscalClosure c) => ClosureCanonical(c, 3);

    private static string ClosureCanonical(DailyFiscalClosure c, int version)
    {
        ArgumentNullException.ThrowIfNull(c);
        var text = new StringBuilder();
        Add(text, version, c.PreviousSignatureHash, c.TerminalId, c.ClosureSequence, c.PeriodStartUtc, c.PeriodEndUtc, c.TotalSalesTtc.AmountInCents,
            c.TotalSalesHt.AmountInCents, c.PerpetualGrandTotalCents, c.TaxesSummaryJson, c.TenderTotalsJson, c.SealedByUserId, c.SealedByUserName);
        if (version >= 3) Add(text, c.FiscalYearTotalCents);
        return text.ToString();
    }

    /// <summary>Chaque champ s'écrit <c>longueur:valeur</c> (longueur en octets UTF-8) : aucune valeur ne peut déborder sur la suivante.</summary>
    private static void Add(StringBuilder text, params object?[] fields)
    {
        foreach (var field in fields)
        {
            string value = field switch
            {
                null => string.Empty,
                bool b => b ? "1" : "0",
                decimal d => (d / 1.0000000000000000000000000000m).ToString(CultureInfo.InvariantCulture),
                DateTimeOffset date => date.ToString("O", CultureInfo.InvariantCulture),
                IFormattable f => f.ToString(null, CultureInfo.InvariantCulture),
                _ => field.ToString() ?? string.Empty,
            };
            text.Append(CultureInfo.InvariantCulture, $"{Encoding.UTF8.GetByteCount(value)}:{value}");
        }
    }

    public static string ComputeJetHash(
        string previousHash,
        long chainSequence,
        string eventType,
        DateTimeOffset occurredAtUtc,
        string? terminalId,
        Guid? operatorId,
        string payloadJson)
    {
        string rawData = $"{previousHash}|{chainSequence}|{eventType}|{occurredAtUtc:O}|{terminalId ?? string.Empty}|{operatorId?.ToString() ?? string.Empty}|{payloadJson}";
        return ComputeSha256(rawData, lowerCase: true);
    }

    public static string ComputePeriodClosureHash(
        string previousHash,
        string terminalId,
        int periodType,
        string periodKey,
        long totalTtcCents,
        long totalHtCents,
        string taxesJson,
        string tendersJson,
        long perpetualGrandTotalCents,
        DateTimeOffset periodEndUtc)
    {
        string rawData = $"{previousHash}|{terminalId}|{periodType}|{periodKey}|{totalTtcCents}|{totalHtCents}|{taxesJson}|{tendersJson}|{perpetualGrandTotalCents}|{periodEndUtc:O}";
        return ComputeSha256(rawData, lowerCase: true);
    }

    public static string ComputeArchiveHash(
        string previousHash,
        int periodType,
        string periodKey,
        string fileSha256,
        DateTimeOffset createdAtUtc)
    {
        string rawData = $"{previousHash}|{periodType}|{periodKey}|{fileSha256}|{createdAtUtc:O}";
        return ComputeSha256(rawData, lowerCase: true);
    }
}
