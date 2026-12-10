using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using Microsoft.EntityFrameworkCore;
using RestaurantPos.Application.Common.Interfaces;
using RestaurantPos.Application.DTOs;
using RestaurantPos.Domain.Entities;
using RestaurantPos.Domain.ValueObjects;
using RestaurantPos.Infrastructure.Persistence;

namespace RestaurantPos.Infrastructure.Services;

public sealed class FecExportService : IFecExportService
{
    // Compte 4686 (créditeurs divers) : pas de plan comptable de pourboires existant dans le dépôt, choix le plus simple.
    private const string TipsAccount = "468600";

    private readonly AppDbContext _dbContext;

    public FecExportService(AppDbContext dbContext)
    {
        _dbContext = dbContext;
    }

    public async Task<FecExportResult> GenerateFecAsync(
        FecExportRequest request,
        CancellationToken cancellationToken = default)
    {
        var startUtc = request.StartDateUtc;
        var endUtc = request.EndDateUtc;

        // Ensure chronological interval
        if (startUtc > endUtc)
        {
            (startUtc, endUtc) = (endUtc, startUtc);
        }

        var allReceipts = await _dbContext.FiscalReceipts
            .Include(r => r.Tenders)
            .OrderBy(r => r.SequenceNumber)
            .ToListAsync(cancellationToken)
            .ConfigureAwait(false);

        // Ventes simulées (paiement fictif) : aucune écriture comptable.
        var receipts = allReceipts
            .Where(r => r.CreatedAtUtc >= startUtc && r.CreatedAtUtc <= endUtc && !ReceiptContext.IsSimulation(r.ContextJson))
            .ToList();

        var siren = string.IsNullOrWhiteSpace(request.SirenNumber) ? "000000000" : request.SirenNumber.Trim();
        var dateClosingStr = endUtc.ToString("yyyyMMdd", CultureInfo.InvariantCulture);
        var fileName = $"{siren}FEC{dateClosingStr}.txt";

        var sb = new StringBuilder();

        // Standard official French FEC Header (18 fields, tab-delimited)
        sb.AppendLine(string.Join("\t",
            "JournalCode",
            "JournalLib",
            "EcritureNum",
            "EcritureDate",
            "CompteNum",
            "CompteLib",
            "CompAuxNum",
            "CompAuxLib",
            "PieceRef",
            "PieceDate",
            "EcritureLib",
            "Debit",
            "Credit",
            "EcritureLet",
            "DateLet",
            "ValidDate",
            "Montantdevise",
            "Idevise"
        ));

        long entryNumber = 1;
        long cumulativeDebitCents = 0;
        long cumulativeCreditCents = 0;
        int totalRecords = 0;

        foreach (var receipt in receipts)
        {
            var ecritureNumStr = entryNumber.ToString("D7", CultureInfo.InvariantCulture);
            var dateStr = receipt.CreatedAtUtc.ToString("yyyyMMdd", CultureInfo.InvariantCulture);

            foreach (var line in EntryLines(receipt))
            {
                sb.AppendLine(FormatFecLine(
                    "VT",
                    "Journal des Ventes",
                    ecritureNumStr,
                    dateStr,
                    line.AccountNum,
                    line.AccountLib,
                    receipt.ReceiptNumber,
                    dateStr,
                    line.Label,
                    line.DebitCents,
                    line.CreditCents,
                    dateStr
                ));
                cumulativeDebitCents += line.DebitCents;
                cumulativeCreditCents += line.CreditCents;
                totalRecords++;
            }

            entryNumber++;
        }

        var fileBytes = Encoding.UTF8.GetBytes(sb.ToString());

        return new FecExportResult(
            fileName,
            fileBytes,
            totalRecords,
            cumulativeDebitCents / 100.0m,
            cumulativeCreditCents / 100.0m
        );
    }

    // Écritures agrégées par jour local et par compte, au solde, pour l'import dans un logiciel comptable.
    public async Task<FecExportResult> GenerateSalesCsvAsync(DateOnly firstDay, DateOnly lastDay, CancellationToken cancellationToken = default)
    {
        if (firstDay > lastDay)
        {
            (firstDay, lastDay) = (lastDay, firstDay);
        }

        // shortcut: tous les reçus en mémoire, comme le FEC ; filtrer en base quand l'export devient lent.
        var receipts = await _dbContext.FiscalReceipts
            .AsNoTracking()
            .Include(r => r.Tenders)
            .OrderBy(r => r.SequenceNumber)
            .ToListAsync(cancellationToken)
            .ConfigureAwait(false);

        var balances = new Dictionary<(DateOnly Day, string Account), (string Label, long Cents)>();
        foreach (var receipt in receipts.Where(r => !ReceiptContext.IsSimulation(r.ContextJson)))
        {
            var day = DateOnly.FromDateTime(TimeZoneInfo.ConvertTime(receipt.CreatedAtUtc, TimeZoneInfo.Local).DateTime);
            if (day < firstDay || day > lastDay)
            {
                continue;
            }

            foreach (var line in EntryLines(receipt))
            {
                var key = (day, line.AccountNum);
                var (label, cents) = balances.TryGetValue(key, out var found) ? found : (line.AccountLib, 0L);
                balances[key] = (label, cents + line.DebitCents - line.CreditCents);
            }
        }

        var sb = new StringBuilder("Date;Journal;Pièce;Compte;Libellé;Débit;Crédit\r\n");
        long debit = 0;
        long credit = 0;
        int records = 0;
        foreach (var ((day, account), (label, cents)) in balances.OrderBy(b => b.Key.Day).ThenBy(b => b.Key.Account, StringComparer.Ordinal))
        {
            if (cents == 0)
            {
                continue;
            }

            string amount = (Math.Abs(cents) / 100.0m).ToString("0.00", CultureInfo.InvariantCulture).Replace('.', ',');
            sb.Append(day.ToString("dd'/'MM'/'yyyy", CultureInfo.InvariantCulture))
                .Append(";VT;VT").Append(day.ToString("yyyyMMdd", CultureInfo.InvariantCulture))
                .Append(';').Append(account)
                .Append(';').Append(label)
                .Append(';').Append(cents > 0 ? amount : string.Empty)
                .Append(';').Append(cents < 0 ? amount : string.Empty)
                .Append("\r\n");
            debit += Math.Max(cents, 0);
            credit += Math.Max(-cents, 0);
            records++;
        }

        // BOM : sans lui, Excel lit les accents de travers.
        byte[] bytes = [.. Encoding.UTF8.GetPreamble(), .. Encoding.UTF8.GetBytes(sb.ToString())];
        string fileName = string.Create(CultureInfo.InvariantCulture, $"ventes-{firstDay:yyyyMMdd}-{lastDay:yyyyMMdd}.csv");
        return new FecExportResult(fileName, bytes, records, debit / 100.0m, credit / 100.0m);
    }

    private sealed record EntryLine(string AccountNum, string AccountLib, string Label, long DebitCents, long CreditCents);

    /// <summary>Lignes comptables d'un reçu, communes au FEC et au CSV des ventes : ventes HT et TVA par taux, règlements, excédent.</summary>
    private static IEnumerable<EntryLine> EntryLines(FiscalReceipt receipt)
    {
        var pieceRef = receipt.ReceiptNumber;
        var isVoid = receipt.VoidedReceiptId != null || receipt.TotalTtcAmount.AmountInCents < 0;

        // Montant au crédit pour une vente, au débit pour son annulation.
        EntryLine Revenue(string account, string accountLib, string label, long cents) =>
            new(account, accountLib, label, isVoid ? cents : 0, isVoid ? 0 : cents);

        // L'inverse pour les encaissements.
        EntryLine Settlement(string account, string accountLib, string label, long cents) =>
            new(account, accountLib, label, isVoid ? 0 : cents, isVoid ? cents : 0);

        foreach (var item in ParseVatBreakdown(receipt))
        {
            long absHt = Math.Abs(item.HtCents);
            long absVat = Math.Abs(item.VatCents);

            if (absHt <= 0 && absVat <= 0)
            {
                continue;
            }

            var (salesAccount, salesLibelle) = GetSalesAccountForRate(item.TaxRatePercent);
            var (vatAccount, vatLibelle) = GetVatAccountForRate(item.TaxRatePercent);

            yield return Revenue(salesAccount, salesLibelle, $"Vente {pieceRef} (HT {FormatRateForLabel(item.TaxRatePercent)}%)", absHt);

            if (absVat > 0)
            {
                yield return Revenue(vatAccount, vatLibelle, $"TVA Collectee {FormatRateForLabel(item.TaxRatePercent)}% {pieceRef}", absVat);
            }
        }

        if (receipt.Tenders.Count == 0)
        {
            // Fallback settlement to cash (530000) if no specific tenders recorded
            yield return Settlement("530000", "Caisse Especes", $"Reglement Caisse {pieceRef}", Math.Abs(receipt.TotalTtcAmount.AmountInCents));
            yield break;
        }

        foreach (var tender in receipt.Tenders)
        {
            var (accountNum, accountLib) = GetPaymentAccount(tender.Method);
            yield return Settlement(accountNum, accountLib, $"Reglement {tender.Method} {pieceRef}", Math.Abs(tender.Amount.AmountInCents));
        }

        // Excédent de règlement (pourboire déclaré ; le surpaiement est refusé par CheckoutPaymentService, libellé neutre conservé) : encaissé hors reçu fiscal (TTC) ; dette, pas un produit.
        // Sans cette contrepartie l'écriture serait déséquilibrée du montant du pourboire.
        long tipCents = receipt.Tenders.Sum(t => Math.Abs(t.Amount.AmountInCents)) - Math.Abs(receipt.TotalTtcAmount.AmountInCents);
        if (tipCents > 0)
        {
            yield return Revenue(TipsAccount, "Pourboires et excedents de reglement a reverser", $"Excedent de reglement / pourboire {pieceRef}", tipCents);
        }
    }

    private static string FormatFecLine(
        string journalCode,
        string journalLib,
        string ecritureNum,
        string ecritureDate,
        string compteNum,
        string compteLib,
        string pieceRef,
        string pieceDate,
        string ecritureLib,
        long debitCents,
        long creditCents,
        string validDate)
    {
        return string.Join("\t",
            journalCode,
            journalLib,
            ecritureNum,
            ecritureDate,
            compteNum,
            compteLib,
            string.Empty, // CompAuxNum
            string.Empty, // CompAuxLib
            pieceRef,
            pieceDate,
            ecritureLib,
            (debitCents / 100.0m).ToString("0.00", CultureInfo.InvariantCulture),
            (creditCents / 100.0m).ToString("0.00", CultureInfo.InvariantCulture),
            string.Empty, // EcritureLet
            string.Empty, // DateLet
            validDate,
            string.Empty, // Montantdevise
            "EUR"         // Idevise
        );
    }

    private static (string AccountNum, string AccountLib) GetSalesAccountForRate(decimal taxRate)
    {
        return taxRate switch
        {
            >= 19.5m and <= 20.5m => ("706200", "Ventes Boissons Alcoolisees 20%"),
            >= 9.5m and <= 10.5m => ("706100", "Ventes Restauration Sur Place 10%"),
            >= 5.0m and <= 6.0m => ("706550", "Ventes Restauration A Emporter 5.5%"),
            _ => ("706000", "Ventes Prestations Restauration")
        };
    }

    private static (string AccountNum, string AccountLib) GetVatAccountForRate(decimal taxRate)
    {
        return taxRate switch
        {
            >= 19.5m and <= 20.5m => ("445720", "TVA Collectee 20%"),
            >= 9.5m and <= 10.5m => ("445710", "TVA Collectee 10%"),
            >= 5.0m and <= 6.0m => ("445755", "TVA Collectee 5.5%"),
            _ => ("445700", "TVA Collectee")
        };
    }

    // Libellés en français quelle que soit la culture du serveur : « 5,5 », « 10 ».
    private static string FormatRateForLabel(decimal rate) =>
        rate.ToString("0.#", CultureInfo.InvariantCulture).Replace('.', ',');

    private static (string AccountNum, string AccountLib) GetPaymentAccount(PaymentMethod method)
    {
        return method switch
        {
            PaymentMethod.CreditCard => ("512000", "Banque Cartes Bancaires"),
            PaymentMethod.Cash => ("530000", "Caisse Especes"),
            PaymentMethod.MealVoucher => ("580000", "Titres Restaurant a Encaisser"),
            PaymentMethod.RoomCharge => ("411000", "Clients - Facturation Chambre"),
            PaymentMethod.GiftCard => ("419100", "Clients - Cartes Cadeaux"),
            _ => ("580000", "Virements Internes POS")
        };
    }

    /// <summary>Montants en valeur absolue : le sens (vente ou annulation) est porté par <c>isVoid</c> à l'écriture.</summary>
    private sealed record VatBreakdownItem(decimal TaxRatePercent, long HtCents, long VatCents);

    /// <summary>
    /// Ventilation par taux du reçu. Reçu récent : <c>HtBreakdownJson</c> (colonne non signée, posée à la création) donne le HT exact
    /// par taux, repris tel quel. Reçu historique (<c>null</c>) : le JSON signé ne porte que la TVA par taux et le HT en est déduit.
    /// Pour un taux t &gt; 0, le HT retenu est la valeur cohérente avec la TVA (<see cref="TaxBreakdownItem.Calculate"/>) la plus proche
    /// de TVA / t ; un taux 0 % (TVA nulle, HT invisible dans le JSON) ou, à défaut, le plus petit taux (le plus sensible à l'arrondi)
    /// absorbe le reste : la somme des HT vaut toujours le HT du reçu. Limite de ce repli seul : à plusieurs taux bas, le HT exact par
    /// taux n'est pas récupérable (écart de quelques centimes entre deux lignes, total exact).
    /// </summary>
    private static List<VatBreakdownItem> ParseVatBreakdown(FiscalReceipt receipt)
    {
        long totalHtCents = Math.Abs(receipt.TotalHtAmount.AmountInCents);
        long totalVatCents = Math.Abs(receipt.TotalTtcAmount.AmountInCents) - totalHtCents;

        var exact = ParseExactBreakdown(receipt);
        if (exact is not null)
        {
            return exact;
        }

        if (!string.IsNullOrWhiteSpace(receipt.TaxBreakdownJson) && receipt.TaxBreakdownJson != "{}")
        {
            try
            {
                var dict = JsonSerializer.Deserialize<Dictionary<string, long>>(receipt.TaxBreakdownJson);
                var parsed = new List<(decimal Rate, long Vat)>();
                foreach (var kvp in dict ?? [])
                {
                    if (decimal.TryParse(kvp.Key, NumberStyles.Any, CultureInfo.InvariantCulture, out var rate))
                    {
                        parsed.Add((rate, Math.Abs(kvp.Value)));
                    }
                }

                if (parsed.Count > 0)
                {
                    int absorber = parsed.FindIndex(p => p.Rate == 0m);
                    if (absorber < 0)
                    {
                        absorber = parsed.IndexOf(parsed.OrderBy(p => p.Rate).First());
                    }

                    var ranges = parsed.Select(p => p.Rate > 0m ? FeasibleHt(p.Rate, p.Vat) : (Lo: 0L, Hi: 0L, Est: 0L)).ToArray();
                    var ht = ranges.Select(r => r.Est).ToArray();
                    ht[absorber] = 0;
                    long residual = totalHtCents - ht.Sum();

                    // Reste négatif (estimations trop hautes) : on le reprend sur les taux les plus ambigus, dans leur plage cohérente.
                    foreach (int i in Enumerable.Range(0, ht.Length).Where(i => i != absorber).OrderBy(i => parsed[i].Rate))
                    {
                        if (residual >= 0)
                        {
                            break;
                        }

                        long shift = Math.Min(-residual, ht[i] - ranges[i].Lo);
                        ht[i] -= shift;
                        residual += shift;
                    }

                    ht[absorber] = residual;

                    return parsed.Select((p, i) => new VatBreakdownItem(p.Rate, ht[i], p.Vat)).ToList();
                }
            }
            catch (JsonException)
            {
                // JSON illisible : repli ci-dessous.
            }
        }

        // Default single rate (10%) fallback
        return [new VatBreakdownItem(10.0m, totalHtCents, totalVatCents)];
    }

    /// <summary>HT par taux persisté, avec la TVA du JSON signé au même taux. <c>null</c> si absent ou illisible (repli par déduction).</summary>
    private static List<VatBreakdownItem>? ParseExactBreakdown(FiscalReceipt receipt)
    {
        if (string.IsNullOrWhiteSpace(receipt.HtBreakdownJson))
        {
            return null;
        }

        try
        {
            var ht = ParseByRate(receipt.HtBreakdownJson);
            var vat = string.IsNullOrWhiteSpace(receipt.TaxBreakdownJson) ? [] : ParseByRate(receipt.TaxBreakdownJson);
            if (ht is null || vat is null || ht.Count == 0 || !IsCoherent(receipt, ht, vat))
            {
                return null;
            }

            var items = ht.Select(h => new VatBreakdownItem(h.Key, Math.Abs(h.Value), Math.Abs(vat.GetValueOrDefault(h.Key)))).ToList();
            items.AddRange(vat.Where(v => !ht.ContainsKey(v.Key)).Select(v => new VatBreakdownItem(v.Key, 0, Math.Abs(v.Value))));
            return items;
        }
        catch (JsonException)
        {
            return null;
        }
    }

    /// <summary>
    /// La colonne n'est pas signée : on ne la croit que si elle colle au reçu signé. Mêmes taux que la TVA signée, Σ|HT| = |TTC| - Σ|TVA|,
    /// et, pour chaque taux &gt; 0, HT dans la plage cohérente avec la TVA. Sinon repli par déduction.
    /// </summary>
    private static bool IsCoherent(FiscalReceipt receipt, Dictionary<decimal, long> ht, Dictionary<decimal, long> vat)
    {
        if (!ht.Keys.ToHashSet().SetEquals(vat.Keys)
            || ht.Values.Sum(Math.Abs) != Math.Abs(receipt.TotalTtcAmount.AmountInCents) - vat.Values.Sum(Math.Abs))
        {
            return false;
        }

        return ht.All(h =>
        {
            if (h.Key <= 0m)
            {
                return true;
            }

            var (lo, hi, _) = FeasibleHt(h.Key, Math.Abs(vat[h.Key]));
            long abs = Math.Abs(h.Value);
            return abs >= lo && abs <= hi;
        });
    }

    private static Dictionary<decimal, long>? ParseByRate(string json)
    {
        var dict = JsonSerializer.Deserialize<Dictionary<string, long>>(json);
        var result = new Dictionary<decimal, long>();
        foreach (var kvp in dict ?? [])
        {
            if (!decimal.TryParse(kvp.Key, NumberStyles.Any, CultureInfo.InvariantCulture, out var rate))
            {
                return null;
            }

            result[rate] = result.GetValueOrDefault(rate) + kvp.Value;
        }

        return result;
    }

    /// <summary>
    /// HT possibles pour une TVA donnée au taux donné (TVA = TTC - HT, HT = round(TTC / (1 + t))) : plage [Lo, Hi] et valeur la plus
    /// proche de TVA / t (Est). Plage vide (reçu hors règle actuelle) : estimation seule.
    /// </summary>
    private static (long Lo, long Hi, long Est) FeasibleHt(decimal ratePercent, long vatCents)
    {
        long estimate = (long)Math.Round(vatCents / (ratePercent / 100m), MidpointRounding.AwayFromZero);
        long window = (long)Math.Ceiling(100m / ratePercent) + 2;
        var feasible = new List<long>();
        for (long b = Math.Max(0, estimate - window); b <= estimate + window; b++)
        {
            var c = TaxBreakdownItem.Calculate(ratePercent, b + vatCents);
            if (c.TaxableBaseCents == b && c.TaxAmountCents == vatCents)
            {
                feasible.Add(b);
            }
        }

        return feasible.Count == 0
            ? (estimate, estimate, estimate)
            : (feasible[0], feasible[^1], feasible.OrderBy(b => Math.Abs(b - estimate)).First());
    }
}
