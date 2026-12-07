using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using Microsoft.EntityFrameworkCore;
using RestaurantPos.Application.Common.Interfaces;
using RestaurantPos.Domain.Entities;
using RestaurantPos.Domain.ValueObjects;
using RestaurantPos.Infrastructure.Persistence;

namespace RestaurantPos.Infrastructure.Services;

public class OrderDiscountService : IOrderDiscountService
{
    private readonly AppDbContext _dbContext;

    public OrderDiscountService(AppDbContext dbContext)
    {
        _dbContext = dbContext;
    }

    public async Task<Order> ApplyGlobalDiscountAsync(
        Guid orderId,
        DiscountType type,
        decimal value,
        string reason,
        Guid operatorId,
        CancellationToken ct = default)
    {
        if (value < 0)
        {
            throw new ArgumentException("La valeur de la remise ne peut pas être négative.");
        }

        if (value != Math.Round(value, 2))
        {
            throw new ArgumentException("La valeur de la remise est limitée à 2 décimales (arrondi identique sur tous les clients).");
        }

        if (string.IsNullOrWhiteSpace(reason))
        {
            throw new ArgumentException("Le motif de la remise est obligatoire.");
        }

        if (type == DiscountType.Percentage && value > 100)
        {
            throw new ArgumentException("Le pourcentage de remise ne peut pas dépasser 100%.");
        }

        return await _dbContext.ExecuteInTransactionAsync(
            async ct2 =>
            {
                var order = await _dbContext.Orders
                    .Include(o => o.Items)
                    .FirstOrDefaultAsync(o => o.Id == orderId, ct2)
                    .ConfigureAwait(false)
                    ?? throw new InvalidOperationException($"Commande introuvable: {orderId}");
                await PaymentSettlementRules.EnsureNoActiveReceiptAsync(_dbContext, orderId, ct2).ConfigureAwait(false);

                long initialTotal = order.Items.Sum(i => i.CalculateTotalTtc().AmountInCents);

                order.GlobalDiscountType = type;
                order.GlobalDiscountValue = value;
                order.GlobalDiscountReason = reason.Trim();

                long newTotal = order.CalculateTotalTtc().AmountInCents;
                long savedCents = Math.Max(0, initialTotal - newTotal);

                var audit = new OrderDiscountAudit
                {
                    OrderId = orderId,
                    DiscountType = type,
                    Value = value,
                    AmountSaved = Money.FromCents(savedCents),
                    Reason = reason.Trim(),
                    AuthorizedByOperatorId = operatorId,
                    AppliedAtUtc = DateTimeOffset.UtcNow
                };

                _dbContext.OrderDiscountAudits.Add(audit);
                await _dbContext.SaveChangesAsync(ct2).ConfigureAwait(false);

                return order;
            }, cancellationToken: ct).ConfigureAwait(false);
    }

    public async Task<Order> CompOrderItemAsync(
        Guid orderId,
        Guid orderItemId,
        string reason,
        Guid operatorId,
        CancellationToken ct = default)
    {
        if (string.IsNullOrWhiteSpace(reason))
        {
            throw new ArgumentException("Le motif de l'article offert est obligatoire.");
        }

        return await _dbContext.ExecuteInTransactionAsync(
            async ct2 =>
            {
                var order = await _dbContext.Orders
                    .Include(o => o.Items)
                    .FirstOrDefaultAsync(o => o.Id == orderId, ct2)
                    .ConfigureAwait(false)
                    ?? throw new InvalidOperationException($"Commande introuvable: {orderId}");
                await PaymentSettlementRules.EnsureNoActiveReceiptAsync(_dbContext, orderId, ct2).ConfigureAwait(false);

                var item = order.Items.FirstOrDefault(i => i.Id == orderItemId)
                    ?? throw new InvalidOperationException($"Article introuvable dans la commande: {orderItemId}");

                long originalCents = (item.UnitPrice * item.Quantity).AmountInCents;

                item.IsComp = true;
                item.CompReason = reason.Trim();

                var audit = new OrderDiscountAudit
                {
                    OrderId = orderId,
                    OrderItemId = orderItemId,
                    DiscountType = DiscountType.Comp,
                    Value = 100m,
                    AmountSaved = Money.FromCents(originalCents),
                    Reason = reason.Trim(),
                    AuthorizedByOperatorId = operatorId,
                    AppliedAtUtc = DateTimeOffset.UtcNow
                };

                _dbContext.OrderDiscountAudits.Add(audit);
                await _dbContext.SaveChangesAsync(ct2).ConfigureAwait(false);

                return order;
            }, cancellationToken: ct).ConfigureAwait(false);
    }

    public async Task<Order> DiscountOrderItemAsync(
        Guid orderId,
        Guid orderItemId,
        DiscountType type,
        decimal value,
        string? reason,
        Guid operatorId,
        CancellationToken ct = default)
    {
        if (type is not (DiscountType.Percentage or DiscountType.FixedAmount))
        {
            throw new ArgumentException("Le type de remise de ligne doit être un pourcentage ou un montant.");
        }

        if (value < 0 || (type == DiscountType.Percentage && value > 100))
        {
            throw new ArgumentException("La valeur de la remise est hors limites (pourcentage de 0 à 100%, montant positif).");
        }

        if (value != Math.Round(value, 2))
        {
            throw new ArgumentException("La valeur de la remise est limitée à 2 décimales (arrondi identique sur tous les clients).");
        }

        if (value > 0 && string.IsNullOrWhiteSpace(reason))
        {
            throw new ArgumentException("Le motif de la remise est obligatoire.");
        }

        return await _dbContext.ExecuteInTransactionAsync(
            async ct2 =>
            {
                var order = await _dbContext.Orders
                    .Include(o => o.Items)
                    .FirstOrDefaultAsync(o => o.Id == orderId, ct2)
                    .ConfigureAwait(false)
                    ?? throw new InvalidOperationException($"Commande introuvable: {orderId}");
                await PaymentSettlementRules.EnsureNoActiveReceiptAsync(_dbContext, orderId, ct2).ConfigureAwait(false);

                var item = order.Items.FirstOrDefault(i => i.Id == orderItemId)
                    ?? throw new InvalidOperationException($"Article introuvable dans la commande: {orderItemId}");
                if (item.IsComp)
                {
                    throw new InvalidOperationException("Une ligne offerte ne peut pas être remisée.");
                }

                long before = item.CalculateTotalTtc().AmountInCents;

                // Exclusivité : un seul des deux champs est non nul.
                bool isPercent = type == DiscountType.Percentage;
                item.DiscountPercent = isPercent ? value : 0;
                item.DiscountAmountCents = isPercent ? 0 : Money.FromDecimal(value).AmountInCents;

                if (value > 0)
                {
                    _dbContext.OrderDiscountAudits.Add(new OrderDiscountAudit
                    {
                        OrderId = orderId,
                        OrderItemId = orderItemId,
                        DiscountType = type,
                        Value = value,
                        AmountSaved = Money.FromCents(Math.Max(0, before - item.CalculateTotalTtc().AmountInCents)),
                        Reason = reason!.Trim(),
                        AuthorizedByOperatorId = operatorId,
                        AppliedAtUtc = DateTimeOffset.UtcNow
                    });
                }

                await _dbContext.SaveChangesAsync(ct2).ConfigureAwait(false);
                return order;
            }, cancellationToken: ct).ConfigureAwait(false);
    }

    public async Task<Order> RemoveDiscountAsync(Guid orderId, CancellationToken ct = default)
    {
        return await _dbContext.ExecuteInTransactionAsync(
            async ct2 =>
            {
                var order = await _dbContext.Orders
                    .Include(o => o.Items)
                    .FirstOrDefaultAsync(o => o.Id == orderId, ct2)
                    .ConfigureAwait(false)
                    ?? throw new InvalidOperationException($"Commande introuvable: {orderId}");
                await PaymentSettlementRules.EnsureNoActiveReceiptAsync(_dbContext, orderId, ct2).ConfigureAwait(false);

                order.GlobalDiscountType = null;
                order.GlobalDiscountValue = 0;
                order.GlobalDiscountReason = null;

                await _dbContext.SaveChangesAsync(ct2).ConfigureAwait(false);
                return order;
            }, cancellationToken: ct).ConfigureAwait(false);
    }

    public async Task<IReadOnlyList<OrderDiscountAudit>> GetDiscountAuditTrailAsync(Guid orderId, CancellationToken ct = default)
    {
        return await _dbContext.OrderDiscountAudits
            .Where(a => a.OrderId == orderId)
            .OrderByDescending(a => a.AppliedAtUtc)
            .ToListAsync(ct)
            .ConfigureAwait(false);
    }
}
