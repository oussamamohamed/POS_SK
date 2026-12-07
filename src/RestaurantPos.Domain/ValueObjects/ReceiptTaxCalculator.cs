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
    long DiscountAmountCents, bool IsComp, decimal TaxRatePercent, long LineTtcCents, long LineHtCents, long CoveredTtcCents, long CoveredHtCents,
    int PaidQuantity = 0, int SharedBy = 1);

/// <summary>
/// Montants fiscaux d'un reçu : une seule source, <see cref="Order.CalculateTaxBreakdown"/>. La part de chaque taux est répartie sur ses
/// lignes, puis le montant du reçu sur ce qui reste à couvrir de chaque ligne (plus fort reste) ; les taux se déduisent des lignes.
/// Pour chaque reçu : TTC − HT = Σ TVA, exactement, et Σ HT par taux = HT du reçu (le HT par taux est persisté dans la colonne non signée
/// <c>HtBreakdownJson</c>, mêmes clés et même ordre que le JSON de TVA signé). Avec une sélection d'articles (<see cref="ReceiptLineSelection"/>),
/// la part de chaque ligne vient du devis (<see cref="QuoteSelection"/>) au lieu de la répartition automatique.
/// </summary>
public static class ReceiptTaxCalculator
{
    private sealed record Layout(List<OrderItem> Items, IReadOnlyList<TaxBreakdownItem> Breakdown, List<int[]> ByRate, long[] Nets);

    /// <summary>Lignes dans l'ordre de saisie et net de chacune : la ventilation de la commande répartie sur les lignes de son taux.</summary>
    private static Layout LayoutOf(Order order)
    {
        var breakdown = order.CalculateTaxBreakdown();
        var items = order.Items.OrderBy(i => i.OrderedAtUtc).ThenBy(i => i.Id).ToList();
        var byRate = breakdown.Select(b => Enumerable.Range(0, items.Count)
            .Where(i => order.GetEffectiveTaxRate(items[i]) == b.TaxRatePercent).ToArray()).ToList();

        var nets = new long[items.Count];
        for (int r = 0; r < breakdown.Count; r++)
        {
            Spread(nets, byRate[r], breakdown[r].TaxableBaseCents + breakdown[r].TaxAmountCents,
                byRate[r].Select(i => items[i].CalculateTotalTtc().AmountInCents).ToList());
        }

        return new Layout(items, breakdown, byRate, nets);
    }

    /// <summary>Net TTC de chaque ligne de la commande (remises réparties), identique à <c>LineTtcCents</c> des reçus.</summary>
    public static IReadOnlyDictionary<Guid, long> NetByItem(Order order)
    {
        ArgumentNullException.ThrowIfNull(order);
        var layout = LayoutOf(order);
        return layout.Items.Select((item, i) => (item.Id, layout.Nets[i])).ToDictionary(t => t.Id, t => t.Item2);
    }

    /// <summary>
    /// Montant de chaque ligne choisie : valeur des unités (parts égales du net de la ligne, plafonnée à son reste), puis première part de cette
    /// valeur divisée entre les convives. Refuse (<see cref="LineSelectionException"/>) avant tout calcul une sélection invalide ou une ligne épuisée.
    /// </summary>
    public static SelectionQuote QuoteSelection(Order order, IReadOnlyList<ReceiptLineSelection> selection, IReadOnlyDictionary<Guid, long>? coveredByItem)
    {
        ArgumentNullException.ThrowIfNull(order);
        return Quote(LayoutOf(order), selection, coveredByItem);
    }

    private static SelectionQuote Quote(Layout layout, IReadOnlyList<ReceiptLineSelection> selection, IReadOnlyDictionary<Guid, long>? coveredByItem)
    {
        if (selection is null || selection.Count == 0)
        {
            throw new LineSelectionException("invalid_selection");
        }

        var amounts = new Dictionary<Guid, long>();
        foreach (var choice in selection)
        {
            int index = layout.Items.FindIndex(i => i.Id == choice.OrderItemId);
            if (index < 0 || amounts.ContainsKey(choice.OrderItemId) || layout.Items[index].IsComp
                || choice.Quantity < 1 || choice.Quantity > layout.Items[index].Quantity
                || choice.SharedBy < 1 || choice.SharedBy > LineSelectionException.MaxSharedBy)
            {
                throw new LineSelectionException("invalid_selection");
            }

            long net = layout.Nets[index];
            long remaining = Math.Max(0, net - (coveredByItem?.GetValueOrDefault(choice.OrderItemId) ?? 0));
            if (remaining == 0)
            {
                throw new LineSelectionException("line_exhausted");
            }

            long value = Math.Min(SplitEqually(net, layout.Items[index].Quantity).Take(choice.Quantity).Sum(), remaining);
            amounts[choice.OrderItemId] = SplitEqually(value, choice.SharedBy)[0];
        }

        return new SelectionQuote(amounts.Values.Sum(), amounts);
    }

    /// <summary>Parts égales d'un montant en centimes : le reste de la division va aux premières parts (même règle que <c>OrderMath.splitEqually</c> côté iPad).</summary>
    private static long[] SplitEqually(long total, int parts)
    {
        var shares = new long[parts];
        for (int i = 0; i < parts; i++)
        {
            shares[i] = (total / parts) + (i < total % parts ? 1 : 0);
        }

        return shares;
    }

    /// <param name="coveredByItem">TTC déjà couvert par ligne de commande, sur les reçus actifs.</param>
    /// <param name="selection">Lignes choisies par le client ; <paramref name="fiscalPaidCents"/> doit alors égaler le devis.</param>
    public static ReceiptTax Compute(Order order, long fiscalPaidCents, IReadOnlyDictionary<Guid, long>? coveredByItem = null, IReadOnlyList<ReceiptLineSelection>? selection = null)
    {
        ArgumentNullException.ThrowIfNull(order);
        var layout = LayoutOf(order);
        var (items, breakdown, byRate, nets) = (layout.Items, layout.Breakdown, layout.ByRate, layout.Nets);

        long paid;
        long[] covered;
        if (selection is not null)
        {
            var quote = Quote(layout, selection, coveredByItem);
            if (fiscalPaidCents != quote.TotalCents)
            {
                throw new LineSelectionException("amount_mismatch");
            }

            paid = quote.TotalCents;
            covered = items.Select(i => quote.AmountByItem.GetValueOrDefault(i.Id)).ToArray();
        }
        else
        {
            paid = Math.Clamp(fiscalPaidCents, 0, order.CalculateTotalTtc().AmountInCents);
            var remaining = items.Select((item, i) => Math.Max(0, nets[i] - (coveredByItem?.GetValueOrDefault(item.Id) ?? 0))).ToList();
            covered = TaxAllocation.Allocate(paid, remaining);
            // Couverture antérieure supérieure au reste (commande modifiée après un paiement) : le reçu reste entièrement porté par des lignes.
            long shortfall = paid - covered.Sum();
            if (shortfall > 0)
            {
                long[] extra = TaxAllocation.Allocate(shortfall, nets);
                for (int i = 0; i < covered.Length; i++) covered[i] += extra[i];
            }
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

        var chosen = selection?.ToDictionary(s => s.OrderItemId);
        var lines = items.Select((item, i) =>
        {
            var rate = order.GetEffectiveTaxRate(item) / 1.0000000000000000000000000000m;
            return new ReceiptLineDraft(
                i + 1, item.Id, item.ProductName, string.Join(", ", item.SelectedModifiers), item.Quantity,
                (item.UnitPrice + item.ModifiersPriceExtra).AmountInCents, item.DiscountPercent, item.DiscountAmountCents, item.IsComp, rate,
                nets[i], TaxBreakdownItem.Calculate(rate, nets[i]).TaxableBaseCents, covered[i], coveredHt[i],
                chosen?.GetValueOrDefault(item.Id)?.Quantity ?? 0, chosen?.GetValueOrDefault(item.Id)?.SharedBy ?? 1);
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
