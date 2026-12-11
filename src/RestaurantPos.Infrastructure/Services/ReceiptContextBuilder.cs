using Microsoft.EntityFrameworkCore;
using RestaurantPos.Domain.Entities;
using RestaurantPos.Domain.ValueObjects;
using RestaurantPos.Infrastructure.Persistence;
using RestaurantPos.Infrastructure.Printing;

namespace RestaurantPos.Infrastructure.Services;

/// <summary>En-tête à figer dans un reçu : réglages tels que stockés (vides sans ligne de réglages), opérateur de la commande et couverts de sa table.</summary>
public static class ReceiptContextBuilder
{
    public static async Task<ReceiptContext> BuildAsync(AppDbContext db, Order order, CancellationToken ct)
    {
        ArgumentNullException.ThrowIfNull(db);
        ArgumentNullException.ThrowIfNull(order);
        var settings = await db.RestaurantSettings.AsNoTracking().FirstOrDefaultAsync(ct).ConfigureAwait(false);
        var operatorName = await db.Users.AsNoTracking().Where(u => u.Id == order.OperatorId).Select(u => u.Name)
            .FirstOrDefaultAsync(ct).ConfigureAwait(false);
        var covers = await db.DiningTables.AsNoTracking().Where(t => t.ActiveOrderId == order.Id).Select(t => t.CoversCount)
            .FirstOrDefaultAsync(ct).ConfigureAwait(false);
        return new ReceiptContext(
            order.TableNumber, (int)order.Destination, operatorName ?? string.Empty, settings?.CompanyName ?? string.Empty,
            settings?.AddressLines ?? string.Empty, settings?.Siret ?? string.Empty, settings?.VatNumber ?? string.Empty,
            TicketDocumentBuilder.GetSoftwareVersion(), settings?.CertificateNumber ?? string.Empty, Math.Max(0, covers));
    }
}
