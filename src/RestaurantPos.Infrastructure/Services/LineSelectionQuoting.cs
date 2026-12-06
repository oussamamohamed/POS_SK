using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using Microsoft.EntityFrameworkCore;
using RestaurantPos.Domain.ValueObjects;
using RestaurantPos.Infrastructure.Persistence;

namespace RestaurantPos.Infrastructure.Services;

/// <summary>Devis d'un paiement par article : montant, TVA par taux (centimes) et part éligible au titre-restaurant. N'écrit rien.</summary>
public sealed record LineQuote(
    long TotalCents, IReadOnlyDictionary<Guid, long> AmountByItem, IReadOnlyList<KeyValuePair<decimal, long>> VatByRate, long MealVoucherEligibleCents);

public static class LineSelectionQuoting
{
    /// <summary>TTC déjà couvert par ligne de commande, sur les reçus actifs (ni annulés ni avoirs).</summary>
    public static async Task<Dictionary<Guid, long>> CoveredByItemAsync(AppDbContext db, Guid orderId, CancellationToken ct = default)
    {
        var receipts = await db.FiscalReceipts.AsNoTracking().Include(r => r.Lines).Where(r => r.OrderId == orderId).ToListAsync(ct).ConfigureAwait(false);
        var voided = receipts.Where(r => r.VoidedReceiptId != null).Select(r => r.VoidedReceiptId!.Value).ToHashSet();
        return receipts.Where(r => r.VoidedReceiptId == null && !voided.Contains(r.Id)).SelectMany(r => r.Lines)
            .GroupBy(l => l.OrderItemId).ToDictionary(g => g.Key, g => g.Sum(l => l.CoveredTtcCents));
    }

    /// <exception cref="LineSelectionException">Commande inconnue, sélection invalide ou ligne épuisée.</exception>
    public static async Task<LineQuote> QuoteAsync(AppDbContext db, Guid orderId, IReadOnlyList<ReceiptLineSelection> selection, CancellationToken ct = default)
    {
        var order = await db.Orders.AsNoTracking().Include(o => o.Items).FirstOrDefaultAsync(o => o.Id == orderId, ct).ConfigureAwait(false)
            ?? throw new LineSelectionException("invalid_selection");
        var covered = await CoveredByItemAsync(db, orderId, ct).ConfigureAwait(false);
        var quote = ReceiptTaxCalculator.QuoteSelection(order, selection, covered);
        var tax = ReceiptTaxCalculator.Compute(order, quote.TotalCents, covered, selection);
        long eligible = order.Items.Where(i => i.IsFoodVoucherEligible).Sum(i => quote.AmountByItem.GetValueOrDefault(i.Id));
        return new LineQuote(quote.TotalCents, quote.AmountByItem, tax.VatByRate, eligible);
    }
}
