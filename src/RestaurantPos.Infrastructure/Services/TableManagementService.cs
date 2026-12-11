using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using Microsoft.EntityFrameworkCore;
using RestaurantPos.Application.Common;
using RestaurantPos.Application.Common.Interfaces;
using RestaurantPos.Domain.Common;
using RestaurantPos.Domain.Entities;
using RestaurantPos.Domain.Enums;
using RestaurantPos.Domain.ValueObjects;
using RestaurantPos.Infrastructure.Persistence;

namespace RestaurantPos.Infrastructure.Services;

public class TableManagementService : ITableManagementService
{
    private readonly AppDbContext _dbContext;

    public TableManagementService(AppDbContext dbContext)
    {
        _dbContext = dbContext;
    }

    public async Task<IReadOnlyList<DiningTableDto>> GetFloorPlanTablesAsync(CancellationToken cancellationToken = default)
    {
        var tables = await _dbContext.DiningTables
            .AsNoTracking()
            .ToListAsync(cancellationToken)
            .ConfigureAwait(false);

        var activeOrders = await _dbContext.Orders
            .AsNoTracking()
            .Include(o => o.Items)
            .Where(o => o.Status != OrderStatus.Paid && o.Status != OrderStatus.Cancelled)
            .ToListAsync(cancellationToken)
            .ConfigureAwait(false);

        var ordersById = activeOrders.ToDictionary(o => o.Id);
        var ordersByTable = activeOrders
            .GroupBy(o => o.TableNumber, StringComparer.OrdinalIgnoreCase)
            .ToDictionary(g => g.Key, g => g.OrderByDescending(o => o.CreatedAtUtc).First(), StringComparer.OrdinalIgnoreCase);

        return tables.Select(t =>
        {
            decimal orderTotal = 0m;
            if (t.ActiveOrderId.HasValue && ordersById.TryGetValue(t.ActiveOrderId.Value, out var orderById))
            {
                orderTotal = orderById.TotalTtc.ToDecimal();
            }
            else if (ordersByTable.TryGetValue(t.TableNumber, out var orderByTable) && t.Status != TableStatus.Free)
            {
                orderTotal = orderByTable.TotalTtc.ToDecimal();
            }

            return new DiningTableDto(
                t.TableNumber,
                t.Capacity,
                t.Status,
                t.PositionX,
                t.PositionY,
                t.AssignedWaiterName,
                t.CoversCount,
                t.ActiveOrderId,
                t.OpenedAtUtc,
                orderTotal
            );
        }).ToList();
    }

    public async Task<DiningTableDto> CreateTableAsync(
        string tableNumber,
        int capacity,
        double positionX = 0,
        double positionY = 0,
        CancellationToken cancellationToken = default)
    {
        var normalizedNumber = tableNumber.Trim().ToUpperInvariant();
        var existing = await _dbContext.DiningTables.FindAsync([normalizedNumber], cancellationToken).ConfigureAwait(false);
        if (existing is not null)
        {
            return new DiningTableDto(
                existing.TableNumber,
                existing.Capacity,
                existing.Status,
                existing.PositionX,
                existing.PositionY,
                existing.AssignedWaiterName,
                existing.CoversCount,
                existing.ActiveOrderId,
                existing.OpenedAtUtc
            );
        }

        return await _dbContext.ExecuteInTransactionAsync(
            async ct =>
            {
                var table = new DiningTable
                {
                    TableNumber = normalizedNumber,
                    Capacity = capacity <= 0 ? 2 : capacity,
                    Status = TableStatus.Free,
                    PositionX = positionX,
                    PositionY = positionY,
                    CoversCount = 0,
                    AssignedWaiterName = null,
                    ActiveOrderId = null,
                    OpenedAtUtc = null
                };

                _dbContext.DiningTables.Add(table);
                await _dbContext.SaveChangesAsync(ct).ConfigureAwait(false);

                return new DiningTableDto(
                    table.TableNumber,
                    table.Capacity,
                    table.Status,
                    table.PositionX,
                    table.PositionY,
                    table.AssignedWaiterName,
                    table.CoversCount,
                    table.ActiveOrderId,
                    table.OpenedAtUtc
                );
            }, cancellationToken: cancellationToken).ConfigureAwait(false);
    }

    public async Task<DiningTableDto> OpenTableAsync(
        string tableNumber,
        int coversCount,
        Guid operatorId,
        string operatorName,
        CancellationToken cancellationToken = default)
    {
        return await _dbContext.ExecuteInTransactionAsync(
            async ct =>
            {
                var table = await _dbContext.DiningTables.FindAsync([tableNumber], ct).ConfigureAwait(false);
                if (table is null)
                {
                    table = new DiningTable
                    {
                        TableNumber = tableNumber,
                        Capacity = coversCount
                    };
                    _dbContext.DiningTables.Add(table);
                }

                Order order;
                if (table.ActiveOrderId.HasValue)
                {
                    var existingOrder = await _dbContext.Orders
                        .Include(o => o.Items)
                        .FirstOrDefaultAsync(o => o.Id == table.ActiveOrderId.Value, ct)
                        .ConfigureAwait(false);
                    if (existingOrder != null && PaymentSettlementRules.IsSettleable(existingOrder.Status))
                    {
                        order = existingOrder;
                    }
                    else
                    {
                        order = new Order
                        {
                            Id = UuidV7.NewGuid(),
                            TableNumber = tableNumber,
                            OperatorId = operatorId,
                            Status = OrderStatus.Open,
                            Destination = DestinationForTable(tableNumber),
                            CreatedAtUtc = DateTimeOffset.UtcNow
                        };
                        _dbContext.Orders.Add(order);
                        table.ActiveOrderId = order.Id;
                    }
                }
                else
                {
                    order = new Order
                    {
                        Id = UuidV7.NewGuid(),
                        TableNumber = tableNumber,
                        OperatorId = operatorId,
                        Status = OrderStatus.Open,
                        Destination = DestinationForTable(tableNumber),
                        CreatedAtUtc = DateTimeOffset.UtcNow
                    };
                    _dbContext.Orders.Add(order);
                    table.ActiveOrderId = order.Id;
                }

                table.Status = TableStatus.Occupied;
                table.CoversCount = coversCount;
                table.AssignedWaiterId = operatorId;
                table.AssignedWaiterName = operatorName;
                table.OpenedAtUtc ??= DateTimeOffset.UtcNow;
                table.UpdatedAtUtc = DateTimeOffset.UtcNow;

                await _dbContext.SaveChangesAsync(ct).ConfigureAwait(false);

                return new DiningTableDto(
                    table.TableNumber,
                    table.Capacity,
                    table.Status,
                    table.PositionX,
                    table.PositionY,
                    table.AssignedWaiterName,
                    table.CoversCount,
                    table.ActiveOrderId,
                    table.OpenedAtUtc
                );
            }, cancellationToken: cancellationToken).ConfigureAwait(false);
    }

    // Une commande prise sur une table de salle est consommée sur place ; seul le
    // « Comptoir » (ventes directes) reste à emporter par défaut.
    private static OrderDestination DestinationForTable(string tableNumber) =>
        string.Equals(tableNumber, "Comptoir", StringComparison.OrdinalIgnoreCase)
            ? OrderDestination.Takeaway
            : OrderDestination.EatIn;

    private static string? NormalizeAltTableNumber(string tableNumber)
    {
        if (string.IsNullOrWhiteSpace(tableNumber)) return null;
        var trimmed = tableNumber.Trim();
        if (trimmed.StartsWith("T0", StringComparison.OrdinalIgnoreCase) && trimmed.Length > 2)
        {
            return "T" + trimmed[2..];
        }
        if (trimmed.StartsWith("T", StringComparison.OrdinalIgnoreCase) && trimmed.Length == 2 && char.IsDigit(trimmed[1]))
        {
            return "T0" + trimmed[1];
        }
        return null;
    }

    public async Task<ActiveTableOrderDto?> GetActiveOrderForTableAsync(
        string tableNumber,
        CancellationToken cancellationToken = default)
    {
        var table = await _dbContext.DiningTables
            .AsNoTracking()
            .FirstOrDefaultAsync(t => t.TableNumber == tableNumber, cancellationToken)
            .ConfigureAwait(false);

        if (table is null)
        {
            var alt = NormalizeAltTableNumber(tableNumber);
            if (alt is not null)
            {
                table = await _dbContext.DiningTables
                    .AsNoTracking()
                    .FirstOrDefaultAsync(t => t.TableNumber == alt, cancellationToken)
                    .ConfigureAwait(false);
            }
        }

        if (table is null || table.ActiveOrderId is null)
        {
            return null;
        }

        var order = await _dbContext.Orders
            .AsNoTracking()
            .Include(o => o.Items)
            .FirstOrDefaultAsync(o => o.Id == table.ActiveOrderId.Value, cancellationToken)
            .ConfigureAwait(false);

        if (order is null)
        {
            return null;
        }

        var netByItem = ReceiptTaxCalculator.NetByItem(order);
        var coveredByItem = await LineSelectionQuoting.CoveredByItemAsync(_dbContext, order.Id, cancellationToken).ConfigureAwait(false);
        var linesDto = order.Items.Select(item => new ActiveOrderLineDto(
            item.Id,
            item.ProductId,
            item.ProductName,
            item.Quantity,
            item.UnitPrice.ToDecimal(),
            item.CalculateTotalTtc().ToDecimal(),
            item.TaxRatePercent,
            item.PreparationStationId,
            item.IsDispatched,
            item.SelectedModifiers,
            item.Course,
            item.IsComp,
            item.DiscountPercent,
            Money.FromCents(item.DiscountAmountCents).ToDecimal(),
            item.ModifiersPriceExtra.ToDecimal(),
            item.TaxRateTakeawayPercent,
            item.IsFoodVoucherEligible,
            item.IsHappyHourApplied,
            item.OriginalUnitPrice?.ToDecimal(),
            item.AppliedHappyHourScheduleId,
            Money.FromCents(netByItem[item.Id]).ToDecimal(),
            Money.FromCents(coveredByItem.GetValueOrDefault(item.Id)).ToDecimal(),
            item.SeatNumber
        )).ToList();

        decimal totalTtc = order.TotalTtc.ToDecimal();
        decimal totalHt = order.TotalHt.ToDecimal();
        decimal totalVat = totalTtc - totalHt;
        long paidCents = await PaymentSettlementRules.PaidCentsAsync(_dbContext, order.Id, cancellationToken).ConfigureAwait(false);

        return new ActiveTableOrderDto(
            order.Id,
            table.TableNumber,
            table.AssignedWaiterName,
            table.CoversCount,
            table.OpenedAtUtc ?? order.CreatedAtUtc,
            linesDto,
            totalHt,
            totalVat,
            totalTtc,
            order.GlobalDiscountType,
            order.GlobalDiscountValue,
            order.GlobalDiscountReason,
            order.Destination,
            order.PickupNumber,
            order.PickupBuzzer,
            Money.FromCents(paidCents).ToDecimal(),
            Money.FromCents(PaymentSettlementRules.DueCents(order, paidCents)).ToDecimal()
        );
    }

    public async Task<ActiveTableOrderDto> AddOrUpdateTableOrderItemsAsync(
        string tableNumber,
        IReadOnlyList<OrderItemInputDto> items,
        CancellationToken cancellationToken = default)
    {
        return await _dbContext.ExecuteInTransactionAsync(
            async ct =>
            {
                var table = await _dbContext.DiningTables
                    .FirstOrDefaultAsync(t => t.TableNumber == tableNumber, ct)
                    .ConfigureAwait(false);

                if (table is null)
                {
                    var alt = NormalizeAltTableNumber(tableNumber);
                    if (alt is not null)
                    {
                        table = await _dbContext.DiningTables
                            .FirstOrDefaultAsync(t => t.TableNumber == alt, ct)
                            .ConfigureAwait(false);
                    }
                }

                if (table is null)
                {
                    table = new DiningTable
                    {
                        TableNumber = tableNumber,
                        Capacity = 2,
                        Status = TableStatus.Occupied,
                        OpenedAtUtc = DateTimeOffset.UtcNow
                    };
                    _dbContext.DiningTables.Add(table);
                }

                Order order;
                if (table.ActiveOrderId.HasValue)
                {
                    order = (await _dbContext.Orders
                        .Include(o => o.Items)
                        .FirstOrDefaultAsync(o => o.Id == table.ActiveOrderId.Value, ct)
                        .ConfigureAwait(false))!;
                }
                else
                {
                    order = new Order
                    {
                        Id = UuidV7.NewGuid(),
                        TableNumber = tableNumber,
                        Status = OrderStatus.Open,
                        Destination = DestinationForTable(tableNumber),
                        CreatedAtUtc = DateTimeOffset.UtcNow
                    };
                    _dbContext.Orders.Add(order);
                    table.ActiveOrderId = order.Id;
                    table.Status = TableStatus.Occupied;
                    table.OpenedAtUtc ??= DateTimeOffset.UtcNow;
                }

                var orderedAt = DateTimeOffset.UtcNow; // +1 tick par ligne : l'ordre de saisie reste celui des reçus
                foreach (var input in items)
                {
                    var product = await _dbContext.Products.FindAsync([input.ProductId], ct).ConfigureAwait(false);
                    // Le refus annule toute la transaction : une ligne en rupture ne passe pas, les lignes déjà envoyées ne changent pas.
                    if (product is { IsAvailable: false })
                        throw new ProductUnavailableException(product.Id);
                    var productName = product?.Name ?? input.ProductName;
                    var taxRatePercent = product?.TaxRatePercent ?? input.TaxRatePercent;
                    var taxRateTakeawayPercent = product != null ? product.TaxRateTakeawayPercent : input.TaxRateTakeawayPercent;
                    var isFoodVoucherEligible = product?.IsFoodVoucherEligible ?? input.IsFoodVoucherEligible;
                    var preparationStationId = product?.PreparationStationId ?? input.PreparationStationId;

                    Money unitPrice;
                    Money? originalUnitPrice;
                    if (product != null && !input.IsHappyHourApplied)
                    {
                        unitPrice = product.Price;
                        originalUnitPrice = null;
                    }
                    else if (product != null && input.IsHappyHourApplied)
                    {
                        unitPrice = Money.FromDecimal(input.UnitPrice, "EUR");
                        originalUnitPrice = product.Price;
                    }
                    else
                    {
                        unitPrice = Money.FromDecimal(input.UnitPrice, "EUR");
                        originalUnitPrice = input.OriginalUnitPrice.HasValue ? Money.FromDecimal(input.OriginalUnitPrice.Value, "EUR") : null;
                    }

                    // Jamais dans une ligne offerte ou remisée : l'unité ajoutée resterait offerte (même règle que LocalPosAPI.addItems).
                    var existing = order.Items.FirstOrDefault(i =>
                        !i.IsDispatched && !i.IsComp && i.DiscountPercent == 0 && i.DiscountAmountCents == 0 &&
                        i.ProductId == input.ProductId &&
                        i.Course == input.Course &&
                        i.SeatNumber == input.SeatNumber &&
                        i.UnitPrice == unitPrice &&
                        i.IsHappyHourApplied == input.IsHappyHourApplied &&
                        i.ModifiersPriceExtra.ToDecimal() == input.ModifiersPriceExtra &&
                        string.Join(",", i.SelectedModifiers) == string.Join(",", input.Modifiers ?? []));

                    if (existing is not null)
                    {
                        existing.Quantity += input.Quantity;
                    }
                    else
                    {
                        var newItem = new OrderItem
                        {
                            Id = UuidV7.NewGuid(),
                            OrderId = order.Id,
                            ProductId = input.ProductId,
                            ProductName = productName,
                            Quantity = input.Quantity,
                            UnitPrice = unitPrice,
                            TaxRatePercent = taxRatePercent,
                            TaxRateTakeawayPercent = taxRateTakeawayPercent,
                            IsFoodVoucherEligible = isFoodVoucherEligible,
                            PreparationStationId = preparationStationId,
                            SelectedModifiers = input.Modifiers?.ToList() ?? [],
                            ModifiersPriceExtra = Money.FromDecimal(input.ModifiersPriceExtra, "EUR"),
                            Course = input.Course,
                            SeatNumber = input.SeatNumber,
                            IsHappyHourApplied = input.IsHappyHourApplied,
                            OriginalUnitPrice = originalUnitPrice,
                            AppliedHappyHourScheduleId = input.AppliedHappyHourScheduleId,
                            OrderedAtUtc = orderedAt = orderedAt.AddTicks(1)
                        };
                        _dbContext.OrderItems.Add(newItem);
                        order.Items.Add(newItem);
                    }
                }

                table.UpdatedAtUtc = DateTimeOffset.UtcNow;
                await _dbContext.SaveChangesAsync(ct).ConfigureAwait(false);

                return (await GetActiveOrderForTableAsync(tableNumber, ct).ConfigureAwait(false))!;
            }, cancellationToken: cancellationToken).ConfigureAwait(false);
    }

    public async Task<SeatChangeResult> SetLineSeatAsync(Guid orderId, Guid itemId, int? seatNumber, CancellationToken ct = default)
    {
        return await _dbContext.ExecuteInTransactionAsync(
            async token =>
            {
                var item = await _dbContext.OrderItems.FirstOrDefaultAsync(i => i.Id == itemId && i.OrderId == orderId, token).ConfigureAwait(false);
                if (item is null)
                {
                    return SeatChangeResult.NotFound;
                }

                await PaymentSettlementRules.EnsureNoActiveReceiptAsync(_dbContext, orderId, token).ConfigureAwait(false);

                // Le bon cuisine est écrit avant IsDispatched : sa seule présence fige déjà le siège.
                if (item.IsDispatched || await _dbContext.KitchenTickets.AnyAsync(k => k.Items.Any(i => i.OrderItemId == itemId), token).ConfigureAwait(false))
                {
                    return SeatChangeResult.AlreadySent;
                }

                item.SeatNumber = seatNumber;
                await _dbContext.SaveChangesAsync(token).ConfigureAwait(false);
                return SeatChangeResult.Updated;
            }, cancellationToken: ct).ConfigureAwait(false);
    }

    public async Task<bool> DispatchOrderLinesAsync(
        string tableNumber,
        CancellationToken cancellationToken = default)
    {
        var table = await _dbContext.DiningTables
            .FirstOrDefaultAsync(t => t.TableNumber == tableNumber, cancellationToken)
            .ConfigureAwait(false);

        if (table is null)
        {
            var alt = NormalizeAltTableNumber(tableNumber);
            if (alt is not null)
            {
                table = await _dbContext.DiningTables
                    .FirstOrDefaultAsync(t => t.TableNumber == alt, cancellationToken)
                    .ConfigureAwait(false);
            }
        }

        if (table?.ActiveOrderId is null) return false;

        var order = await _dbContext.Orders
            .Include(o => o.Items)
            .FirstOrDefaultAsync(o => o.Id == table.ActiveOrderId.Value, cancellationToken)
            .ConfigureAwait(false);

        if (order is null) return false;

        bool hasUndispatched = false;
        foreach (var item in order.Items.Where(i => !i.IsDispatched))
        {
            item.IsDispatched = true;
            hasUndispatched = true;
        }

        if (hasUndispatched)
        {
            order.Status = OrderStatus.SentToKitchen;
            await _dbContext.SaveChangesAsync(cancellationToken).ConfigureAwait(false);
        }

        return true;
    }

    public async Task<bool> TransferTableAsync(
        string sourceTableNumber,
        string targetTableNumber,
        CancellationToken cancellationToken = default)
    {
        // RepeatableRead: prevents another request from modifying either table
        // between our initial reads and the final SaveChanges.
        return await _dbContext.ExecuteInTransactionAsync(
            async ct =>
            {
                var source = await _dbContext.DiningTables.FindAsync([sourceTableNumber], ct).ConfigureAwait(false);
                var target = await _dbContext.DiningTables.FindAsync([targetTableNumber], ct).ConfigureAwait(false);

                if (source is null || target is null || source.ActiveOrderId is null || target.ActiveOrderId is not null)
                {
                    return false;
                }

                var order = await _dbContext.Orders.FindAsync([source.ActiveOrderId.Value], ct).ConfigureAwait(false);
                if (order is not null)
                {
                    order.TableNumber = targetTableNumber;
                }

                target.ActiveOrderId = source.ActiveOrderId;
                target.Status = TableStatus.Occupied;
                target.CoversCount = source.CoversCount;
                target.AssignedWaiterId = source.AssignedWaiterId;
                target.AssignedWaiterName = source.AssignedWaiterName;
                target.OpenedAtUtc = source.OpenedAtUtc;

                var transferLog = new TableTransferLog
                {
                    SourceTableNumber = sourceTableNumber,
                    TargetTableNumber = targetTableNumber,
                    OrderId = source.ActiveOrderId.Value,
                    OperatorName = source.AssignedWaiterName ?? "Serveur",
                    IsMerge = false,
                    TimestampUtc = DateTimeOffset.UtcNow
                };
                _dbContext.TableTransferLogs.Add(transferLog);

                source.ActiveOrderId = null;
                source.Status = TableStatus.Free;
                source.CoversCount = 0;
                source.AssignedWaiterId = null;
                source.AssignedWaiterName = null;
                source.OpenedAtUtc = null;

                await _dbContext.SaveChangesAsync(ct).ConfigureAwait(false);
                return true;
            },
            System.Data.IsolationLevel.RepeatableRead,
            cancellationToken).ConfigureAwait(false);
    }

    public async Task<bool> MergeTablesAsync(
        string sourceTableNumber,
        string targetTableNumber,
        CancellationToken cancellationToken = default)
    {
        // RepeatableRead: both table + order reads must be stable throughout the merge.
        return await _dbContext.ExecuteInTransactionAsync(
            async ct =>
            {
                var source = await _dbContext.DiningTables.FindAsync([sourceTableNumber], ct).ConfigureAwait(false);
                var target = await _dbContext.DiningTables.FindAsync([targetTableNumber], ct).ConfigureAwait(false);

                if (source is null || target is null || source.ActiveOrderId is null)
                {
                    return false;
                }

                if (target.ActiveOrderId is null)
                {
                    // Target is free: merge is equivalent to transfer (already transactional)
                    return await TransferTableAsync(sourceTableNumber, targetTableNumber, ct).ConfigureAwait(false);
                }

                var sourceOrder = await _dbContext.Orders
                    .Include(o => o.Items)
                    .FirstOrDefaultAsync(o => o.Id == source.ActiveOrderId.Value, ct)
                    .ConfigureAwait(false);

                var targetOrder = await _dbContext.Orders
                    .Include(o => o.Items)
                    .FirstOrDefaultAsync(o => o.Id == target.ActiveOrderId.Value, ct)
                    .ConfigureAwait(false);

                if (sourceOrder is null || targetOrder is null)
                {
                    return false;
                }

                await PaymentSettlementRules.EnsureNoActiveReceiptAsync(_dbContext, sourceOrder.Id, ct).ConfigureAwait(false);
                await PaymentSettlementRules.EnsureNoActiveReceiptAsync(_dbContext, targetOrder.Id, ct).ConfigureAwait(false);

                foreach (var item in sourceOrder.Items)
                {
                    item.OrderId = targetOrder.Id;
                    targetOrder.Items.Add(item);
                }
                sourceOrder.Items.Clear();
                sourceOrder.Status = OrderStatus.Cancelled;

                target.CoversCount += source.CoversCount;

                var transferLog = new TableTransferLog
                {
                    SourceTableNumber = sourceTableNumber,
                    TargetTableNumber = targetTableNumber,
                    OrderId = targetOrder.Id,
                    OperatorName = target.AssignedWaiterName ?? source.AssignedWaiterName ?? "Serveur",
                    IsMerge = true,
                    TimestampUtc = DateTimeOffset.UtcNow
                };
                _dbContext.TableTransferLogs.Add(transferLog);

                source.ActiveOrderId = null;
                source.Status = TableStatus.Free;
                source.CoversCount = 0;
                source.AssignedWaiterId = null;
                source.AssignedWaiterName = null;
                source.OpenedAtUtc = null;

                await _dbContext.SaveChangesAsync(ct).ConfigureAwait(false);
                return true;
            },
            System.Data.IsolationLevel.RepeatableRead,
            cancellationToken).ConfigureAwait(false);
    }

    public async Task<bool> UpdateTableStatusAsync(
        string tableNumber,
        TableStatus newStatus,
        CancellationToken cancellationToken = default)
    {
        var table = await _dbContext.DiningTables.FindAsync([tableNumber], cancellationToken).ConfigureAwait(false);
        if (table is null) return false;

        table.Status = newStatus;
        table.UpdatedAtUtc = DateTimeOffset.UtcNow;
        if (newStatus == TableStatus.Free)
        {
            table.ActiveOrderId = null;
            table.CoversCount = 0;
            table.AssignedWaiterId = null;
            table.AssignedWaiterName = null;
            table.OpenedAtUtc = null;
            await ReservationService.CompleteSeatedAsync(_dbContext, tableNumber, DateTimeOffset.UtcNow, cancellationToken).ConfigureAwait(false);
        }

        await _dbContext.SaveChangesAsync(cancellationToken).ConfigureAwait(false);
        return true;
    }
}
