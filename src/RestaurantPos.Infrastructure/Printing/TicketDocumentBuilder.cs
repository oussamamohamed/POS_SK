using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Reflection;
using System.Text.Json;
using RestaurantPos.Application.Common.Interfaces;
using RestaurantPos.Domain.Entities;
using RestaurantPos.Domain.Enums;
using RestaurantPos.Domain.ValueObjects;
using RestaurantPos.Infrastructure.Localization;

namespace RestaurantPos.Infrastructure.Printing;

/// <summary>Construit les tickets dans la langue des tickets du restaurant. Le rendu est fait par EscPosRasterRenderer.</summary>
public static class TicketDocumentBuilder
{
    public static TicketDocument PickupCoupon(Order order, string pickupNumber, string? buzzer, string language, DateTimeOffset nowUtc)
    {
        ArgumentNullException.ThrowIfNull(order);
        var (lang, culture) = Resolve(language);
        var lines = new List<TicketLine>();
        AppendPickup(lines, culture, order, pickupNumber, buzzer, nowUtc);
        return new TicketDocument(lang, lang == "ar", lines);
    }

    public static TicketDocument Receipt(FiscalReceipt receipt, Order order, string language, RestaurantSettingsDto? settings = null, int? duplicateNumber = null)
    {
        ArgumentNullException.ThrowIfNull(receipt);
        ArgumentNullException.ThrowIfNull(order);
        var (lang, c) = Resolve(language);
        return new TicketDocument(lang, lang == "ar", ReceiptLines(receipt, order, c, settings, duplicateNumber));
    }

    public static TicketDocument ReceiptFallback(FiscalReceipt receipt, string language, RestaurantSettingsDto? settings = null, int? duplicateNumber = null)
    {
        ArgumentNullException.ThrowIfNull(receipt);
        var (lang, c) = Resolve(language);
        if (IsFrozen(receipt)) return new TicketDocument(lang, lang == "ar", ReceiptLines(receipt, null, c, settings, duplicateNumber));
        var lines = new List<TicketLine>();
        if (duplicateNumber.HasValue)
        {
            lines.Add(new TicketText($"DUPLICATA n°{duplicateNumber.Value}", TicketAlign.Center, Bold: true, Large: true));
            lines.Add(new TicketSeparator());
        }
        lines.Add(new TicketSeparator());
        AppendHeader(lines, settings);
        lines.Add(new TicketSeparator());
        lines.Add(new TicketColumns(Texts.Get(c, "receipt.ticket"), receipt.ReceiptNumber));
        lines.Add(new TicketColumns(Texts.Get(c, "receipt.date"), receipt.CreatedAtUtc.ToString("dd/MM/yyyy HH:mm:ss", CultureInfo.InvariantCulture)));
        lines.Add(new TicketColumns(Texts.Get(c, "receipt.terminal"), receipt.TerminalId));
        lines.Add(new TicketSeparator());
        AppendReceiptFooter(lines, c, receipt, VatCodes(receipt));
        return new TicketDocument(lang, lang == "ar", lines);
    }

    public static TicketDocument FiscalReceipt(FiscalReceipt receipt, Order order, string pickupNumber, string? buzzer, string language, RestaurantSettingsDto? settings = null, int? duplicateNumber = null)
    {
        ArgumentNullException.ThrowIfNull(receipt);
        ArgumentNullException.ThrowIfNull(order);
        var (lang, c) = Resolve(language);
        var lines = ReceiptLines(receipt, order, c, settings, duplicateNumber);
        lines.Add(new TicketSeparator(Cut: true));
        AppendPickup(lines, c, order, pickupNumber, buzzer, receipt.CreatedAtUtc);
        return new TicketDocument(lang, lang == "ar", lines);
    }

    public static TicketDocument XReport(FiscalSummaryDto summary, ReportPrintData data, string language, DateTimeOffset nowUtc, RestaurantSettingsDto? settings = null)
    {
        ArgumentNullException.ThrowIfNull(summary);
        ArgumentNullException.ThrowIfNull(data);
        var (lang, c) = Resolve(language);
        var lines = new List<TicketLine>
        {
            new TicketText(Texts.Get(c, "report.x_title"), TicketAlign.Center, Large: true),
            new TicketSeparator(),
            new TicketColumns(Texts.Get(c, "receipt.terminal"), summary.TerminalId),
            new TicketColumns(Texts.Get(c, "report.period_start"), LocalDate(summary.PeriodStartUtc)),
            new TicketColumns(Texts.Get(c, "report.period_end"), LocalDate(summary.PeriodEndUtc)),
            new TicketColumns(Texts.Get(c, "report.printed_at"), LocalDate(nowUtc))
        };
        AppendReportTotals(lines, c, summary.ReceiptCount, summary.TotalSalesTtcCents, summary.TotalSalesHtCents, summary.VatBreakdownCents, summary.PaymentTotalsCents, summary.PerpetualGrandTotalCents);
        AppendReportDetails(lines, c, data);
        lines.Add(new TicketSeparator());
        lines.Add(new TicketText($"Logiciel: RestaurantPOS v{GetSoftwareVersion()}", TicketAlign.Center));
        if (!string.IsNullOrWhiteSpace(settings?.CertificateNumber))
            lines.Add(new TicketText($"Certificat: {settings.CertificateNumber}", TicketAlign.Center));
        return new TicketDocument(lang, lang == "ar", lines);
    }

    public static TicketDocument ZClosure(DailyFiscalClosureDto closure, ReportPrintData data, string language, RestaurantSettingsDto? settings = null, int? duplicateNumber = null)
    {
        ArgumentNullException.ThrowIfNull(closure);
        ArgumentNullException.ThrowIfNull(data);
        var (lang, c) = Resolve(language);
        var lines = new List<TicketLine>();
        if (duplicateNumber.HasValue)
        {
            lines.Add(new TicketText($"DUPLICATA n°{duplicateNumber.Value}", TicketAlign.Center, Bold: true, Large: true));
            lines.Add(new TicketSeparator());
        }
        lines.Add(new TicketText(Texts.Get(c, "report.z_title", ("sequence", closure.ClosureSequence)), TicketAlign.Center, Large: true));
        lines.Add(new TicketSeparator());
        lines.Add(new TicketColumns(Texts.Get(c, "receipt.terminal"), closure.TerminalId));
        lines.Add(new TicketColumns(Texts.Get(c, "report.period_start"), LocalDate(closure.PeriodStartUtc)));
        lines.Add(new TicketColumns(Texts.Get(c, "report.closed_at"), LocalDate(closure.ClosedAtUtc)));
        lines.Add(new TicketColumns(Texts.Get(c, "report.manager"), closure.SealedByUserName));
        AppendReportTotals(lines, c, closure.ReceiptCount, closure.TotalSalesTtcCents, closure.TotalSalesHtCents, closure.VatBreakdownCents, closure.PaymentTotalsCents, closure.PerpetualGrandTotalCents);
        if (closure.FiscalYearTotalCents is { } yearTotal) lines.Add(new TicketColumns(Texts.Get(c, "report.fiscal_year_total"), Amount(yearTotal)));
        AppendReportDetails(lines, c, data);
        lines.Add(new TicketSeparator());
        lines.Add(new TicketText(Texts.Get(c, "report.signature"), Bold: true));
        lines.Add(new TicketText(closure.SignatureHash));
        lines.Add(new TicketSeparator());
        lines.Add(new TicketText($"Logiciel: RestaurantPOS v{GetSoftwareVersion()}", TicketAlign.Center));
        if (!string.IsNullOrWhiteSpace(settings?.CertificateNumber))
            lines.Add(new TicketText($"Certificat: {settings.CertificateNumber}", TicketAlign.Center));
        return new TicketDocument(lang, lang == "ar", lines);
    }

    public static TicketDocument PeriodClosure(PeriodClosureDto closure, ReportPrintData data, string language, RestaurantSettingsDto? settings = null)
    {
        ArgumentNullException.ThrowIfNull(closure);
        ArgumentNullException.ThrowIfNull(data);
        var (lang, c) = Resolve(language);
        var title = closure.PeriodType == FiscalPeriodType.Monthly
            ? $"CLOTURE MENSUELLE {closure.PeriodKey} - n°{closure.ClosureSequence}"
            : $"CLOTURE ANNUELLE {closure.PeriodKey} - n°{closure.ClosureSequence}";

        var lines = new List<TicketLine>
        {
            new TicketText(title, TicketAlign.Center, Large: true),
            new TicketSeparator(),
            new TicketColumns(Texts.Get(c, "receipt.terminal"), closure.TerminalId),
            new TicketColumns(Texts.Get(c, "report.period_start"), LocalDate(closure.PeriodStartUtc)),
            new TicketColumns(Texts.Get(c, "report.closed_at"), LocalDate(closure.PeriodEndUtc)),
            new TicketColumns(Texts.Get(c, "report.manager"), closure.SealedByUserName)
        };

        var vatDict = new Dictionary<decimal, long>();
        if (!string.IsNullOrWhiteSpace(closure.TaxesSummaryJson))
        {
            try
            {
                var dict = JsonSerializer.Deserialize<Dictionary<string, long>>(closure.TaxesSummaryJson);
                if (dict != null)
                {
                    foreach (var kvp in dict)
                    {
                        if (decimal.TryParse(kvp.Key, NumberStyles.Any, CultureInfo.InvariantCulture, out decimal r))
                            vatDict[r] = kvp.Value;
                    }
                }
            }
            catch { }
        }

        var tenderDict = new Dictionary<PaymentMethod, long>();
        if (!string.IsNullOrWhiteSpace(closure.TenderTotalsJson))
        {
            try
            {
                var dict = JsonSerializer.Deserialize<Dictionary<string, long>>(closure.TenderTotalsJson);
                if (dict != null)
                {
                    foreach (var kvp in dict)
                    {
                        if (Enum.TryParse<PaymentMethod>(kvp.Key, out var m))
                            tenderDict[m] = kvp.Value;
                    }
                }
            }
            catch { }
        }

        AppendReportTotals(lines, c, closure.DailyClosureCount, closure.TotalTtcCents, closure.TotalHtCents, vatDict, tenderDict, closure.PerpetualGrandTotalCents);
        AppendReportDetails(lines, c, data);
        lines.Add(new TicketSeparator());
        lines.Add(new TicketText(Texts.Get(c, "report.signature"), Bold: true));
        lines.Add(new TicketText(closure.SignatureHash));
        lines.Add(new TicketSeparator());
        lines.Add(new TicketText($"Logiciel: RestaurantPOS v{GetSoftwareVersion()}", TicketAlign.Center));
        if (!string.IsNullOrWhiteSpace(settings?.CertificateNumber))
            lines.Add(new TicketText($"Certificat: {settings.CertificateNumber}", TicketAlign.Center));
        return new TicketDocument(lang, lang == "ar", lines);
    }

    private static void AppendReportTotals(List<TicketLine> lines, CultureInfo c, int receiptCount, long ttc, long ht,
        IReadOnlyDictionary<decimal, long> vat, IReadOnlyDictionary<PaymentMethod, long> payments, long grandTotal)
    {
        lines.Add(new TicketSeparator());
        lines.Add(new TicketColumns(Texts.Get(c, "report.receipt_count"), receiptCount.ToString(CultureInfo.InvariantCulture)));
        lines.Add(new TicketColumns(Texts.Get(c, "receipt.total_ttc"), Amount(ttc)));
        lines.Add(new TicketColumns(Texts.Get(c, "receipt.total_ht"), Amount(ht)));
        lines.Add(new TicketSeparator());
        lines.Add(new TicketText(Texts.Get(c, "receipt.vat_breakdown"), Bold: true));
        foreach (var (rate, cents) in vat.OrderBy(v => v.Key))
            lines.Add(new TicketColumns($"{rate.ToString("0.##", CultureInfo.InvariantCulture)} %", Amount(cents)));
        lines.Add(new TicketSeparator());
        lines.Add(new TicketText(Texts.Get(c, "report.payments"), Bold: true));
        foreach (var (method, cents) in payments.OrderBy(p => p.Key))
            lines.Add(new TicketColumns(PaymentLabel(c, method), Amount(cents)));
        lines.Add(new TicketSeparator());
        lines.Add(new TicketColumns(Texts.Get(c, "report.grand_total"), Amount(grandTotal)));
    }

    private static void AppendReportDetails(List<TicketLine> lines, CultureInfo c, ReportPrintData data)
    {
        if (data.Categories.Count > 0)
        {
            lines.Add(new TicketSeparator());
            lines.Add(new TicketText(Texts.Get(c, "report.items_sold"), TicketAlign.Center, Bold: true));
            if (data.HasGlobalDiscount) lines.Add(new TicketText(Texts.Get(c, "report.items_before_discount")));
            foreach (var group in data.Categories)
            {
                lines.Add(new TicketText(group.CategoryName ?? Texts.Get(c, "report.other_category"), Bold: true));
                foreach (var item in group.Items)
                    lines.Add(new TicketColumns($"{item.Quantity}x {item.ProductName}", Amount(item.TotalTtcCents)));
                lines.Add(new TicketColumns(Texts.Get(c, "report.subtotal"), Amount(group.SubtotalTtcCents)));
            }
        }
        if (data.TotalTipsCents > 0)
        {
            lines.Add(new TicketSeparator());
            lines.Add(new TicketText(Texts.Get(c, "report.tips_by_server"), TicketAlign.Center, Bold: true));
            foreach (var tip in data.Tips)
                lines.Add(new TicketColumns(tip.ServerName ?? Texts.Get(c, "report.unknown_server"), Amount(tip.TipCents)));
            lines.Add(new TicketColumns(Texts.Get(c, "report.tips_total"), Amount(data.TotalTipsCents)));
        }
        if (data.Activity is { } a && (a.DiscountsCents > 0 || a.CompsCents > 0 || a.VoidCount > 0 || a.SimulationCount > 0))
        {
            lines.Add(new TicketSeparator());
            lines.Add(new TicketText(Texts.Get(c, "report.activity"), TicketAlign.Center, Bold: true));
            if (a.DiscountsCents > 0) lines.Add(new TicketColumns(Texts.Get(c, "report.discounts"), Amount(a.DiscountsCents)));
            if (a.CompsCents > 0) lines.Add(new TicketColumns(Texts.Get(c, "report.comps"), Amount(a.CompsCents)));
            if (a.VoidCount > 0) lines.Add(new TicketColumns(Texts.Get(c, "report.voids", ("count", a.VoidCount)), Amount(a.VoidCents)));
            // BOFiP § 150 : les ventes au paiement fictif restent dans les totaux signés, mais le rapport les distingue.
            if (a.SimulationCount > 0) lines.Add(new TicketColumns(Texts.Get(c, "report.simulation", ("count", a.SimulationCount)), Amount(a.SimulationCents)));
        }
        if (data.Cash is { } cash)
        {
            lines.Add(new TicketSeparator());
            lines.Add(new TicketText(Texts.Get(c, "report.cash"), TicketAlign.Center, Bold: true));
            lines.Add(new TicketColumns(Texts.Get(c, "report.cash_float"), Amount(cash.FloatCents)));
            lines.Add(new TicketColumns(Texts.Get(c, "report.cash_expected"), Amount(cash.CountedCents - cash.VarianceCents)));
            lines.Add(new TicketColumns(Texts.Get(c, "report.cash_counted"), Amount(cash.CountedCents)));
            lines.Add(new TicketColumns(Texts.Get(c, "report.cash_variance"), Amount(cash.VarianceCents)));
        }
    }

    private static string PaymentLabel(CultureInfo c, PaymentMethod method) => Texts.Get(c, method switch
    {
        PaymentMethod.Cash => "admin.payment_method_cash",
        PaymentMethod.CreditCard => "admin.payment_method_credit_card",
        PaymentMethod.MealVoucher => "admin.payment_method_meal_voucher",
        PaymentMethod.GiftCard => "admin.payment_method_gift_card",
        PaymentMethod.RoomCharge => "admin.payment_method_room_charge",
        _ => "admin.payment_method_other"
    });

    // Heure locale du serveur (restaurant) ; DateTimeOffset.MinValue = premier rapport sans clôture précédente.
    private static string LocalDate(DateTimeOffset utc) =>
        utc == DateTimeOffset.MinValue ? "-" : utc.ToLocalTime().ToString("dd/MM/yyyy HH:mm", CultureInfo.InvariantCulture);

    /// <summary>Reçu version 2 : le ticket vient des données figées à l'encaissement, jamais de la commande ni des réglages.</summary>
    private static bool IsFrozen(FiscalReceipt receipt) => receipt.HashVersion >= 2 && receipt.Lines.Count > 0 && receipt.ContextJson is not null;

    private static List<TicketLine> ReceiptLines(FiscalReceipt receipt, Order? order, CultureInfo c, RestaurantSettingsDto? settings, int? duplicateNumber = null)
    {
        var context = IsFrozen(receipt) ? JsonSerializer.Deserialize<ReceiptContext>(receipt.ContextJson!, JsonSerializerOptions.Web) : null;
        var lines = new List<TicketLine>();
        // Mention en français, comme « DUPLICATA » : elle s'adresse à l'administration.
        if (context?.Simulation == true) lines.Add(new TicketText("SIMULATION — TICKET FACTICE", TicketAlign.Center, Bold: true, Large: true));

        if (duplicateNumber.HasValue)
        {
            lines.Add(new TicketText($"DUPLICATA n°{duplicateNumber.Value}", TicketAlign.Center, Bold: true, Large: true));
            lines.Add(new TicketSeparator());
        }
        lines.Add(new TicketSeparator());
        if (context is null) AppendHeader(lines, settings);
        else AppendHeader(lines, context.CompanyName, context.AddressLines, context.Siret, context.VatNumber, context.SoftwareVersion, context.CertificateNumber);
        lines.Add(new TicketSeparator());
        lines.Add(new TicketColumns(Texts.Get(c, "receipt.ticket"), receipt.ReceiptNumber));
        lines.Add(new TicketColumns(Texts.Get(c, "receipt.date"), receipt.CreatedAtUtc.ToString("dd/MM/yyyy HH:mm:ss", CultureInfo.InvariantCulture)));
        lines.Add(new TicketColumns(Texts.Get(c, "receipt.terminal"), receipt.TerminalId));
        lines.Add(new TicketColumns(Texts.Get(c, "receipt.mode"), context is null ? Mode(c, order!) : Mode(c, (OrderDestination)context.Destination)));
        if (context is not null) AppendService(lines, c, context);
        lines.Add(new TicketSeparator());
        var codes = VatCodes(receipt);
        if (context is null)
        {
            foreach (var item in order!.Items)
                lines.Add(new TicketColumns($"{item.Quantity}x {item.ProductName}", Amount(item.CalculateTotalTtc().AmountInCents)));
        }
        else
        {
            AppendFrozenLines(lines, c, receipt, codes);
        }
        lines.Add(new TicketSeparator());
        AppendReceiptFooter(lines, c, receipt, codes);
        return lines;
    }

    /// <summary>Table (sur place), couverts et serveur figés au paiement.</summary>
    private static void AppendService(List<TicketLine> lines, CultureInfo c, ReceiptContext context)
    {
        if (context.Destination == (int)OrderDestination.EatIn && !string.IsNullOrWhiteSpace(context.TableNumber))
            lines.Add(new TicketColumns(Texts.Get(c, "receipt.table"), context.TableNumber));
        if (context.Covers > 0) lines.Add(new TicketColumns(Texts.Get(c, "receipt.covers"), context.Covers.ToString(CultureInfo.InvariantCulture)));
        if (!string.IsNullOrWhiteSpace(context.OperatorName)) lines.Add(new TicketColumns(Texts.Get(c, "receipt.server"), context.OperatorName));
    }

    /// <summary>Totaux, règlements, ventilation TVA et extrait de signature : fin commune du ticket et de son repli.</summary>
    private static void AppendReceiptFooter(List<TicketLine> lines, CultureInfo c, FiscalReceipt receipt, Dictionary<decimal, string> codes)
    {
        lines.Add(new TicketColumns(Texts.Get(c, "receipt.total_ttc"), Amount(receipt.TotalTtcAmount.AmountInCents)));
        lines.Add(new TicketColumns(Texts.Get(c, "receipt.total_ht"), Amount(receipt.TotalHtAmount.AmountInCents)));
        if (receipt.Tenders.Count > 0)
        {
            lines.Add(new TicketSeparator());
            lines.Add(new TicketText(Texts.Get(c, "receipt.payments"), Bold: true));
            foreach (var tender in receipt.Tenders)
            {
                lines.Add(new TicketColumns(PaymentLabel(c, tender.Method), Amount(tender.Amount.AmountInCents)));
                if (tender.ChangeGiven.AmountInCents > 0) lines.Add(new TicketColumns(Texts.Get(c, "receipt.change"), Amount(tender.ChangeGiven.AmountInCents)));
            }
        }
        lines.Add(new TicketSeparator());
        lines.Add(new TicketText(Texts.Get(c, "receipt.vat_breakdown"), Bold: true));
        var ht = RateAmounts(receipt.HtBreakdownJson);
        foreach (var (rate, vat) in RateAmounts(receipt.TaxBreakdownJson))
        {
            var args = new (string Name, object? Value)[] { ("code", codes[rate]), ("rate", Rate(rate)), ("base", ht.TryGetValue(rate, out var b) ? Amount(b) : "") };
            lines.Add(new TicketColumns(Texts.Get(c, ht.ContainsKey(rate) ? "receipt.vat_line" : "receipt.vat_rate", args), Amount(vat)));
        }
        // Extrait de la signature : la signature complète reste dans la base et se vérifie par la chaîne fiscale.
        lines.Add(new TicketColumns(Texts.Get(c, "receipt.fiscal_signature"), receipt.SignatureHash.Length > 6 ? receipt.SignatureHash[..6] : receipt.SignatureHash));
    }

    /// <summary>Lettre de TVA par taux (A pour le plus bas), sur les taux de la ventilation et des lignes figées.</summary>
    private static Dictionary<decimal, string> VatCodes(FiscalReceipt receipt) =>
        RateAmounts(receipt.TaxBreakdownJson).Keys.Concat(receipt.Lines.Select(l => l.TaxRatePercent)).Distinct().Order()
            .Select((rate, i) => (rate, code: ((char)('A' + i)).ToString())).ToDictionary(x => x.rate, x => x.code);

    /// <summary><c>{"10":309,"5.5":52}</c> → montant par taux, trié ; JSON vide ou invalide = aucun taux.</summary>
    private static SortedDictionary<decimal, long> RateAmounts(string? json)
    {
        var result = new SortedDictionary<decimal, long>();
        if (string.IsNullOrWhiteSpace(json)) return result;
        try
        {
            foreach (var (key, cents) in JsonSerializer.Deserialize<Dictionary<string, long>>(json) ?? [])
                if (decimal.TryParse(key, NumberStyles.Any, CultureInfo.InvariantCulture, out var rate)) result[rate] = cents;
        }
        catch (JsonException) { }
        return result;
    }

    private static string Rate(decimal rate) => rate.ToString("0.##", CultureInfo.InvariantCulture);

    private static void AppendFrozenLines(List<TicketLine> lines, CultureInfo c, FiscalReceipt receipt, Dictionary<decimal, string> codes)
    {
        // Paiement par article : seules les lignes choisies figurent, avec la part payée (« 1/3 Bordeaux », « 2 x Entrecôte »).
        bool byItem = receipt.Lines.Any(l => l.PaidQuantity != 0);
        foreach (var line in receipt.Lines.OrderBy(l => l.LineNumber))
        {
            if (byItem)
            {
                if (line.CoveredTtcCents == 0) continue;
                string share = line.SharedBy > 1 ? $"{line.PaidQuantity}/{line.SharedBy} " : $"{line.PaidQuantity} x ";
                lines.Add(new TicketColumns(share + line.Label, $"{Amount(line.CoveredTtcCents)} {codes[line.TaxRatePercent]}"));
                if (!string.IsNullOrWhiteSpace(line.Details)) lines.Add(new TicketText(line.Details));
                continue;
            }

            lines.Add(new TicketColumns($"{line.Quantity}x {line.Label}", $"{Amount(line.LineTtcCents)} {codes[line.TaxRatePercent]}"));
            if (!string.IsNullOrWhiteSpace(line.Details)) lines.Add(new TicketText(line.Details));
            if (Math.Abs(line.Quantity) > 1) lines.Add(new TicketText($"  {Amount(line.UnitPriceCents)} x {Math.Abs(line.Quantity)}"));
            if (!line.IsComp && (line.DiscountPercent > 0 || line.DiscountAmountCents > 0))
            {
                var pct = line.DiscountPercent > 0 ? $" -{Rate(line.DiscountPercent)} %" : "";
                lines.Add(new TicketColumns("  " + Texts.Get(c, "receipt.line_discount") + pct, Amount(OwnLineDiscountCents(line))));
            }
        }

        var covered = receipt.Lines.Sum(l => l.CoveredTtcCents);
        // Valeur absolue : un avoir porte des montants négatifs.
        if (Math.Abs(covered) >= Math.Abs(receipt.Lines.Sum(l => l.LineTtcCents))) return;
        lines.Add(new TicketText(Texts.Get(c, "receipt.partial_payment"), TicketAlign.Center, Bold: true));
        lines.Add(new TicketColumns(Texts.Get(c, "receipt.covered"), Amount(covered)));
    }

    /// <summary>
    /// Remise propre à la ligne (même arrondi que <see cref="OrderItem.CalculateTotalTtc"/>), sans la part de remise de commande que
    /// LineTtcCents porte : négative pour une vente, positive pour un avoir.
    /// </summary>
    private static long OwnLineDiscountCents(FiscalReceiptLine line)
    {
        long baseCents = line.UnitPriceCents * Math.Abs(line.Quantity);
        long discount = line.DiscountPercent > 0
            ? baseCents - (long)Math.Round(baseCents * (1.0m - line.DiscountPercent / 100.0m), MidpointRounding.AwayFromZero)
            : Math.Min(line.DiscountAmountCents, baseCents);
        return line.Quantity < 0 ? discount : -discount;
    }

    private static void AppendHeader(List<TicketLine> lines, RestaurantSettingsDto? settings) =>
        AppendHeader(lines, settings?.CompanyName, settings?.AddressLines, settings?.Siret, settings?.VatNumber, GetSoftwareVersion(), settings?.CertificateNumber);

    private static void AppendHeader(List<TicketLine> lines, string? company, string? addressLines, string? siretNumber, string? vatNumber, string softwareVersion, string? certificate)
    {
        var companyName = string.IsNullOrWhiteSpace(company)
            ? "RESTAURANT L'ANTIGRAVITE"
            : company;
        lines.Add(new TicketText(companyName, TicketAlign.Center, Bold: true));

        var address = string.IsNullOrWhiteSpace(addressLines)
            ? "12 Rue de la Gastronomie\n75001 Paris"
            : addressLines;
        foreach (var line in address.Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries))
        {
            lines.Add(new TicketText(line, TicketAlign.Center));
        }

        var siret = string.IsNullOrWhiteSpace(siretNumber)
            ? "88877766600012"
            : siretNumber;
        lines.Add(new TicketText($"SIRET: {siret}", TicketAlign.Center));

        var vat = string.IsNullOrWhiteSpace(vatNumber)
            ? "FR12888777666"
            : vatNumber;
        lines.Add(new TicketText($"TVA: {vat}", TicketAlign.Center));

        lines.Add(new TicketText($"Logiciel: RestaurantPOS v{softwareVersion}", TicketAlign.Center));

        if (!string.IsNullOrWhiteSpace(certificate))
        {
            lines.Add(new TicketText($"Certificat: {certificate}", TicketAlign.Center));
        }
    }

    internal static string GetSoftwareVersion()
    {
        var assembly = typeof(TicketDocumentBuilder).Assembly;
        var infoVersion = assembly.GetCustomAttribute<AssemblyInformationalVersionAttribute>()?.InformationalVersion;
        if (!string.IsNullOrWhiteSpace(infoVersion))
        {
            var plusIndex = infoVersion.IndexOf('+');
            return plusIndex > 0 ? infoVersion[..plusIndex] : infoVersion;
        }
        return assembly.GetName().Version?.ToString(3) ?? "1.0.0";
    }

    /// <summary>Allergènes d'un plat tels que déclarés au catalogue ; <c>Declared</c> faux = « non renseignés ».</summary>
    public sealed record ProductAllergens(bool Declared, int Mask);

    /// <summary>Option « allergènes sur le ticket de cuisine » : allergènes par produit et mention légale facultative (imprimée en bas du ticket).</summary>
    public sealed record KitchenAllergens(IReadOnlyDictionary<Guid, ProductAllergens> ByProduct, string? Disclaimer);

    public static TicketDocument KitchenTicket(KitchenTicket ticket, Order order, string language, KitchenAllergens? allergens = null)
    {
        ArgumentNullException.ThrowIfNull(ticket);
        ArgumentNullException.ThrowIfNull(order);
        var (lang, c) = Resolve(language);
        var lines = new List<TicketLine>
        {
            new TicketText(order.Destination == OrderDestination.Takeaway
                ? Texts.Get(c, "kitchen_ticket.takeaway")
                : Texts.Get(c, "kitchen_ticket.table", ("table", order.TableNumber)), TicketAlign.Center, Large: true)
        };
        if (!string.IsNullOrWhiteSpace(order.PickupNumber))
            lines.Add(new TicketText(Texts.Get(c, "kitchen_ticket.pickup", ("number", order.PickupNumber)), TicketAlign.Center, Large: true));
        if (!string.IsNullOrWhiteSpace(order.PickupBuzzer))
            lines.Add(new TicketText(Texts.Get(c, "kitchen_ticket.buzzer", ("buzzer", order.PickupBuzzer)), TicketAlign.Center, Bold: true));
        lines.Add(new TicketColumns(Texts.Get(c, "kitchen_ticket.server"), ticket.ServerName));
        lines.Add(new TicketColumns(Texts.Get(c, "kitchen_ticket.covers"), ticket.CoversCount.ToString(CultureInfo.InvariantCulture)));
        lines.Add(new TicketColumns(Texts.Get(c, "kitchen_ticket.time"), ticket.DispatchedAtUtc.ToLocalTime().ToString("HH:mm", CultureInfo.InvariantCulture)));
        lines.Add(new TicketSeparator());
        foreach (var item in ticket.Items)
        {
            lines.Add(new TicketText($"{item.Quantity}x {item.ProductName}", Large: true));
            if (item.SeatNumber is { } seat) lines.Add(new TicketText(Texts.Get(c, "kitchen_ticket.seat", ("seat", seat)), Bold: true));
            if (!string.IsNullOrWhiteSpace(item.ModifiersSummary)) lines.Add(new TicketText("+ " + item.ModifiersSummary));
            if (!string.IsNullOrWhiteSpace(item.KitchenComment))
                lines.Add(new TicketText(Texts.Get(c, "kitchen_ticket.comment", ("comment", item.KitchenComment)), Bold: true));
            if (allergens is not null) AppendKitchenAllergens(lines, c, item.ProductId, allergens);
            // ponytail: service retrouvé par ProductId (KitchenTicketItem ne le stocke pas) ; deux lignes du même article à des services différents affichent le premier. Stocker Course sur KitchenTicketItem si besoin.
            var course = order.Items.FirstOrDefault(i => i.ProductId == item.ProductId)?.Course ?? CourseType.Direct;
            lines.Add(new TicketText(Texts.Get(c, CourseKey(course))));
            lines.Add(new TicketSeparator());
        }
        if (allergens is not null && !string.IsNullOrWhiteSpace(allergens.Disclaimer)) lines.Add(new TicketText(allergens.Disclaimer.Trim()));
        return new TicketDocument(lang, lang == "ar", lines);
    }

    /// <summary>
    /// Bon d'annulation d'une ligne déjà envoyée en cuisine : titre, en-tête du bon cuisine (table, ou « à emporter » + n° de retrait et buzzer),
    /// serveur, opérateur, heure, quantité retirée, motif. La destination et le retrait viennent de la commande (absents de <see cref="OrderLineVoid"/>).
    /// </summary>
    public static TicketDocument KitchenCancellation(OrderLineVoid line, string operatorName, string language,
        OrderDestination destination = OrderDestination.EatIn, string? pickupNumber = null, string? pickupBuzzer = null)
    {
        ArgumentNullException.ThrowIfNull(line);
        var (lang, c) = Resolve(language);
        var lines = new List<TicketLine>
        {
            new TicketText(Texts.Get(c, "kitchen_ticket.cancellation_title"), TicketAlign.Center, Bold: true, Large: true),
            new TicketText(destination == OrderDestination.Takeaway
                ? Texts.Get(c, "kitchen_ticket.takeaway")
                : Texts.Get(c, "kitchen_ticket.table", ("table", line.TableNumber)), TicketAlign.Center, Large: true)
        };
        if (!string.IsNullOrWhiteSpace(pickupNumber))
            lines.Add(new TicketText(Texts.Get(c, "kitchen_ticket.pickup", ("number", pickupNumber)), TicketAlign.Center, Large: true));
        if (!string.IsNullOrWhiteSpace(pickupBuzzer))
            lines.Add(new TicketText(Texts.Get(c, "kitchen_ticket.buzzer", ("buzzer", pickupBuzzer)), TicketAlign.Center, Bold: true));
        if (!string.IsNullOrWhiteSpace(line.ServerName))
            lines.Add(new TicketColumns(Texts.Get(c, "kitchen_ticket.server"), line.ServerName));
        lines.Add(new TicketColumns(Texts.Get(c, "kitchen_ticket.cancelled_by"), operatorName));
        lines.Add(new TicketColumns(Texts.Get(c, "kitchen_ticket.time"), line.VoidedAtUtc.ToLocalTime().ToString("HH:mm", CultureInfo.InvariantCulture)));
        lines.Add(new TicketSeparator());
        lines.Add(new TicketText($"-{line.Quantity}  {line.ProductName}", Large: true));
        if (!string.IsNullOrWhiteSpace(line.ModifiersSummary)) lines.Add(new TicketText("+ " + line.ModifiersSummary));
        if (!string.IsNullOrWhiteSpace(line.KitchenComment))
            lines.Add(new TicketText(Texts.Get(c, "kitchen_ticket.comment", ("comment", line.KitchenComment)), Bold: true));
        lines.Add(new TicketSeparator());
        lines.Add(new TicketText(Texts.Get(c, "kitchen_ticket.cancellation_reason", ("reason", line.Reason)), Bold: true));
        return new TicketDocument(lang, lang == "ar", lines);
    }

    /// <summary>« non renseignés » (≠ « aucun ») s'imprime ; un plat déclaré sans allergène n'ajoute rien.</summary>
    private static void AppendKitchenAllergens(List<TicketLine> lines, CultureInfo c, Guid productId, KitchenAllergens allergens)
    {
        if (!allergens.ByProduct.TryGetValue(productId, out var product) || !product.Declared)
        {
            lines.Add(new TicketText(Texts.Get(c, "kitchen_ticket.allergens_unknown"), Bold: true));
            return;
        }
        if (product.Mask == 0) return;
        var list = string.Join(", ", RestaurantPos.Domain.ValueObjects.Allergens.Names
            .Where(n => RestaurantPos.Domain.ValueObjects.Allergens.Contains(product.Mask, n))
            .Select(n => Texts.Get(c, "kitchen_ticket.allergen_" + n)));
        lines.Add(new TicketText(Texts.Get(c, "kitchen_ticket.allergens", ("list", list)), Bold: true));
    }

    private static string CourseKey(CourseType course) => course switch
    {
        CourseType.Suite => "kitchen_ticket.course_suite",
        CourseType.Dessert => "kitchen_ticket.course_dessert",
        CourseType.OnDemand => "kitchen_ticket.course_on_demand",
        _ => "kitchen_ticket.course_direct"
    };

    private static void AppendPickup(List<TicketLine> lines, CultureInfo c, Order order, string pickupNumber, string? buzzer, DateTimeOffset nowUtc)
    {
        lines.Add(new TicketText(Texts.Get(c, "receipt.pickup_title"), TicketAlign.Center, Bold: true));
        lines.Add(new TicketColumns(Texts.Get(c, "receipt.number"), pickupNumber));
        if (!string.IsNullOrWhiteSpace(buzzer)) lines.Add(new TicketColumns(Texts.Get(c, "receipt.buzzer"), buzzer));
        lines.Add(new TicketSeparator());
        lines.Add(new TicketColumns(Texts.Get(c, "receipt.date"), nowUtc.ToString("dd/MM/yyyy HH:mm:ss", CultureInfo.InvariantCulture)));
        lines.Add(new TicketColumns(Texts.Get(c, "receipt.mode"), Mode(c, order)));
        lines.Add(new TicketText(Texts.Get(c, "receipt.items_count", ("count", order.Items.Count))));
        lines.Add(new TicketSeparator());
        foreach (var item in order.Items)
        {
            lines.Add(new TicketText($"{item.Quantity}x {item.ProductName}"));
            if (item.SelectedModifiers.Count > 0) lines.Add(new TicketText("+ " + string.Join(", ", item.SelectedModifiers)));
        }
        lines.Add(new TicketSeparator());
        lines.Add(new TicketText(Texts.Get(c, "receipt.keep_until_pickup"), TicketAlign.Center));
    }

    public static TicketDocument TestPage(PrinterConfiguration printer, string language, DateTimeOffset nowUtc)
    {
        ArgumentNullException.ThrowIfNull(printer);
        var (lang, c) = Resolve(language);
        List<TicketLine> lines =
        [
            new TicketText(Texts.Get(c, "receipt.test_title"), TicketAlign.Center, Bold: true, Large: true),
            new TicketSeparator(),
            new TicketColumns(Texts.Get(c, "receipt.test_printer"), printer.Name),
            new TicketColumns(Texts.Get(c, "receipt.test_address"), $"{printer.IpAddress}:{printer.Port}"),
            new TicketColumns(Texts.Get(c, "receipt.test_paper"), $"{printer.PaperWidthMm} mm"),
            new TicketColumns(Texts.Get(c, "receipt.date"), nowUtc.ToString("dd/MM/yyyy HH:mm:ss", CultureInfo.InvariantCulture)),
            new TicketSeparator(),
            // Échantillon fixe : vérifie accents et liaison arabe quelle que soit la langue.
            new TicketText("àâçéèêëîïôùû ÀÉÈ — مرحبا بكم — 0123456789", TicketAlign.Center)
        ];
        return new TicketDocument(lang, lang == "ar", lines);
    }

    private static (string Lang, CultureInfo Culture) Resolve(string language)
    {
        var lang = Array.IndexOf(Texts.SupportedLanguages, language) >= 0 ? language : "en";
        return (lang, CultureInfo.GetCultureInfo(lang));
    }

    private static string Mode(CultureInfo c, Order order) => Mode(c, order.Destination);

    private static string Mode(CultureInfo c, OrderDestination destination) =>
        Texts.Get(c, destination == OrderDestination.Takeaway ? "receipt.mode_takeaway" : "receipt.mode_eat_in");

    // Devise en dur jusqu'au sous-projet B.
    private static string Amount(long cents) => (cents / 100m).ToString("0.00", CultureInfo.InvariantCulture);

    public static TicketDocument WithDuplicateNotice(TicketDocument doc, int duplicateNumber)
    {
        ArgumentNullException.ThrowIfNull(doc);
        var lines = doc.Lines.Where(l => l is not TicketText t || !t.Text.Contains("DUPLICATA", StringComparison.OrdinalIgnoreCase)).ToList();
        lines.Insert(0, new TicketText($"DUPLICATA n°{duplicateNumber}", TicketAlign.Center, Bold: true, Large: true));
        return new TicketDocument(doc.Language, doc.RightToLeft, lines);
    }
}
