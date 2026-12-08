using System;
using System.Collections.Generic;
using System.Linq;
using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Routing;
using Microsoft.EntityFrameworkCore;
using RestaurantPos.Application.Common;
using RestaurantPos.Application.Common.Interfaces;
using RestaurantPos.Application.DTOs;
using RestaurantPos.Infrastructure.Localization;
using RestaurantPos.Infrastructure.Persistence;
using RestaurantPos.Infrastructure.Printing;

namespace RestaurantPos.Api.Endpoints;

public static class TableEndpoints
{
    public static void MapTableEndpoints(this IEndpointRouteBuilder app)
    {
        var group = app.MapGroup("/api/tables")
                       .WithTags("Tables")
                       .RequireAuthorization();

        group.MapGet("/", async (ITableManagementService tableService) =>
        {
            var list = await tableService.GetFloorPlanTablesAsync();
            return Results.Ok(list);
        });

        group.MapPost("/", async (CreateTableRequest req, ITableManagementService tableService) =>
        {
            if (string.IsNullOrWhiteSpace(req.TableNumber))
            {
                return Results.BadRequest(new { Message = Texts.T("errors.table_number_required") });
            }

            var created = await tableService.CreateTableAsync(req.TableNumber, req.Capacity <= 0 ? 2 : req.Capacity, req.PositionX ?? 0, req.PositionY ?? 0);
            return Results.Created($"/api/tables/{created.TableNumber}", created);
        });

        group.MapPost("/{tableNumber}/open", async (string tableNumber, OpenTableRequest req, ITableManagementService tableService) =>
        {
            var operatorId = req.OperatorId ?? Guid.Empty;
            var table = await tableService.OpenTableAsync(tableNumber, req.CoversCount <= 0 ? 2 : req.CoversCount, operatorId, req.WaiterName ?? "Serveur");
            return Results.Ok(table);
        });

        group.MapGet("/{tableNumber}/order", async (string tableNumber, ITableManagementService tableService) =>
        {
            var order = await tableService.GetActiveOrderForTableAsync(tableNumber);
            return order is not null ? Results.Ok(order) : Results.NotFound(new { Message = Texts.T("errors.no_active_order_on_table", ("table", tableNumber)) });
        });

        group.MapPost("/{tableNumber}/items", async (string tableNumber, AddOrderItemsRequest req, ITableManagementService tableService) =>
        {
            if (req.Items.Any(i => i.Quantity <= 0 || i.UnitPrice < 0 || i.ModifiersPriceExtra < 0 || i.SeatNumber is < 1 or > 99))
            {
                return Results.BadRequest(new { Message = Texts.T("errors.order_item_invalid") });
            }

            try
            {
                var updated = await tableService.AddOrUpdateTableOrderItemsAsync(tableNumber, req.Items);
                return Results.Ok(updated);
            }
            catch (ProductUnavailableException ex)
            {
                return Results.Conflict(new { code = "product_unavailable", productId = ex.ProductId, Message = Texts.T("errors.product_unavailable") });
            }
        }).AddEndpointFilter<IdempotencyFilter<AddOrderItemsRequest>>();

        group.MapPost("/{tableNumber}/dispatch", async (string tableNumber, ITableManagementService tableService, IKitchenRoutingService kds, AppDbContext db, PrintDispatcher printing) =>
        {
            var table = await db.DiningTables.FirstOrDefaultAsync(t => t.TableNumber == tableNumber);
            if (table is null)
            {
                var altNumber = tableNumber.StartsWith("T0", StringComparison.OrdinalIgnoreCase) && tableNumber.Length > 2
                    ? "T" + tableNumber[2..]
                    : (tableNumber.StartsWith("T", StringComparison.OrdinalIgnoreCase) && tableNumber.Length == 2 && char.IsDigit(tableNumber[1]))
                        ? "T0" + tableNumber[1]
                        : null;
                if (altNumber is not null)
                {
                    table = await db.DiningTables.FirstOrDefaultAsync(t => t.TableNumber == altNumber);
                }
            }

            IReadOnlyList<KitchenTicketDto> tickets = [];
            if (table?.ActiveOrderId is not null)
            {
                tickets = await kds.SplitAndRouteOrderAsync(table.ActiveOrderId.Value);
            }

            var ok = await tableService.DispatchOrderLinesAsync(tableNumber);
            await printing.QueueKitchenTicketsAsync(tickets.Select(t => t.TicketId).ToList());
            return ok ? Results.Ok(new { Success = true }) : Results.NotFound();
        });
    }
}
