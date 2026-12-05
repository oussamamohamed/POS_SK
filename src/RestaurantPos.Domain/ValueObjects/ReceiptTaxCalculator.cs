using System.Text.Json;
using RestaurantPos.Domain.Entities;

namespace RestaurantPos.Domain.ValueObjects;

public sealed record ReceiptTax(
    long TtcCents,
    long HtCents,
    IReadOnlyList<KeyValuePair<decimal, long>> VatByRate,
    IReadOnlyList<KeyValuePair<decimal, long>> HtByRate)
{
    /// <summary>Toutes les lignes de la commande, avec la part payée par ce reçu : Σ couverts = TTC et HT du reçu.</summary>
    public IReadOnlyList<ReceiptLineDraft> Lines { get; init; } = [];
}

/// <summary>Ligne figée d'un reçu. <c>Line*</c> : net de la ligne entière (remises réparties) ; <c>Covered*</c> : part de ce reçu.</summary>
public sealed record ReceiptLineDraft(
    int LineNumber, Guid OrderItemId, string Label, string Details, int Quantity, long UnitPriceCents, decimal DiscountPercent,
    bool IsComp, decimal TaxRatePercent, long LineTtcCents, long LineHtCents, long CoveredTtcCents, long CoveredHtCents);

/// <summary>
/// Montants fiscaux d'un reçu : une seule source, <see cref="Order.CalculateTaxBreakdown"/>. La part de chaque taux est répartie sur ses
/// lignes, puis le montant du reçu sur ce qui reste à couvrir de chaque ligne (plus fort reste) ; les taux se déduisent des lignes.
/// Pour chaque reçu : TTC − HT = Σ TVA, exactement, et Σ HT par taux = HT du reçu (le HT par taux est persisté dans la colonne non signée
/// <c>HtBreakdownJson</c>, mêmes clés et même ordre que le JSON de TVA signé).
/// </summary>
public static class ReceiptTaxCalculator
{
    /// <param name="coveredByItem">TTC déjà couvert par ligne de commande, sur les reçus actifs.</param>
    public static ReceiptTax Compute(Order order, long fiscalPaidCents, IReadOnlyDictionary<Guid, long>? coveredByItem = null)
    {
        ArgumentNullException.ThrowIfNull(order);
        var breakdown = order.CalculateTaxBreakdown();
        long paid = Math.Clamp(fiscalPaidCents, 0, order.CalculateTotalTtc().AmountInCents);
        var items = order.Items.OrderBy(i => i.OrderedAtUtc).ThenBy(i => i.Id).ToList();
        var byRate = breakdown.Select(b => Enumerable.Range(0, items.Count)
            .Where(i => order.GetEffectiveTaxRate(items[i]) == b.TaxRatePercent).ToArray()).ToList();

        var nets = new long[items.Count];
        for (int r = 0; r < breakdown.Count; r++)
        {
            Spread(nets, byRate[r], breakdown[r].TaxableBaseCents + breakdown[r].TaxAmountCents,
                byRate[r].Select(i => items[i].CalculateTotalTtc().AmountInCents).ToList());
        }

        var remaining = items.Select((item, i) => Math.Max(0, nets[i] - (coveredByItem?.GetValueOrDefault(item.Id) ?? 0))).ToList();
        long[] covered = TaxAllocation.Allocate(paid, remaining);
        // Couverture antérieure supérieure au reste (commande modifiée après un paiement) : le reçu reste entièrement porté par des lignes.
        long shortfall = paid - covered.Sum();
        if (shortfall > 0)
        {
            long[] extra = TaxAllocation.Allocate(shortfall, nets);
            for (int i = 0; i < covered.Length; i++) covered[i] += extra[i];
        }

        long ht = 0;
        var coveredHt = new long[items.Count];
        var vat = new List<KeyValuePair<decimal, long>>(breakdown.Count);
        var htByRate = new List<KeyValuePair<decimal, long>>(breakdown.Count);
        for (int r = 0; r < breakdown.Count; r++)
        {
            var rate = breakdown[r].TaxRatePercent;
            var part = TaxBreakdownItem.Calculate(rate, byRate[r].Sum(i => covered[i]));
            Spread(coveredHt, byRate[r], part.TaxableBaseCents, byRate[r].Select(i => covered[i]).ToList());
            ht += part.TaxableBaseCents;
            vat.Add(new KeyValuePair<decimal, long>(rate, part.TaxAmountCents));
            htByRate.Add(new KeyValuePair<decimal, long>(rate, part.TaxableBaseCents));
        }

        var lines = items.Select((item, i) =>
        {
            var rate = order.GetEffectiveTaxRate(item) / 1.0000000000000000000000000000m;
            return new ReceiptLineDraft(
                i + 1, item.Id, item.ProductName, string.Join(", ", item.SelectedModifiers), item.Quantity,
                (item.UnitPrice + item.ModifiersPriceExtra).AmountInCents, item.DiscountPercent, item.IsComp, rate,
                nets[i], TaxBreakdownItem.Calculate(rate, nets[i]).TaxableBaseCents, covered[i], coveredHt[i]);
        }).ToList();

        return new ReceiptTax(paid, ht, vat, htByRate) { Lines = lines };
    }

    private static void Spread(long[] target, int[] indexes, long total, IReadOnlyList<long> weights)
    {
        long[] shares = TaxAllocation.Allocate(total, weights);
        for (int i = 0; i < indexes.Length; i++) target[indexes[i]] = shares[i];
    }

    /// <summary>JSON par taux (<c>{"10":91,"5.5":52}</c>) : même sérialisation pour la TVA signée et le HT non signé.</summary>
    public static string ToJson(IEnumerable<KeyValuePair<decimal, long>> byRate)
    {
        var dict = new Dictionary<decimal, long>();
        foreach (var kvp in byRate)
        {
            dict[kvp.Key] = kvp.Value;
        }

        return JsonSerializer.Serialize(dict);
    }

    /// <summary>Miroir d'un JSON par taux (annulation) : mêmes clés, même ordre, valeurs de signe opposé.</summary>
    public static string Negate(string json)
    {
        var dict = JsonSerializer.Deserialize<Dictionary<string, long>>(json) ?? [];
        return JsonSerializer.Serialize(dict.ToDictionary(kvp => kvp.Key, kvp => -kvp.Value));
    }
}
