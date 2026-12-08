using System;
using System.Globalization;
using System.Linq;
using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.Routing;
using Microsoft.AspNetCore.SignalR;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Logging;
using RestaurantPos.Api.Hubs;
using RestaurantPos.Application.Common.Interfaces;
using RestaurantPos.Application.DTOs;
using RestaurantPos.Domain.Entities;
using RestaurantPos.Domain.ValueObjects;
using RestaurantPos.Domain.Common;
using RestaurantPos.Infrastructure.Localization;
using RestaurantPos.Infrastructure.Persistence;
using RestaurantPos.Infrastructure.Printing;
using RestaurantPos.Infrastructure.Services;

namespace RestaurantPos.Api.Endpoints;

public static class HospitalityEndpoints
{
    /// <summary>Refus commun : un reçu actif fige déjà la commande.</summary>
    internal static IResult OrderLocked() => Results.Json(
        new { Success = false, Code = "order_locked_by_receipt", Message = Texts.T("errors.order_locked_by_receipt") },
        statusCode: StatusCodes.Status409Conflict);

    public static void MapHospitalityEndpoints(this IEndpointRouteBuilder app)
    {
        // 9. Hospitality Features
        var tableGroup = app.MapGroup("/api/tables").WithTags("Hospitality & Tables").RequireAuthorization();
        var orderGroup = app.MapGroup("/api/orders").WithTags("Orders & Discounts").RequireAuthorization();
        var hotelGroup = app.MapGroup("/api/hotel").WithTags("Hotel PMS").RequireAuthorization().AddEndpointFilter<StockAvailabilityFilter>();

        tableGroup.MapPost("/{tableNumber}/transfer", async (string tableNumber, TransferTableRequest req, ITableManagementService tableService) =>
        {
            var ok = await tableService.TransferTableAsync(tableNumber, req.TargetTableNumber);
            return ok
                ? Results.Ok(new { Success = true, Message = Texts.T("messages.order_transferred", ("from", tableNumber), ("to", req.TargetTableNumber)) })
                : Results.BadRequest(new { Success = false, Message = Texts.T("errors.table_transfer_failed") });
        });

        tableGroup.MapPost("/{tableNumber}/merge", async (string tableNumber, MergeTablesRequest req, ITableManagementService tableService) =>
        {
            try
            {
                var ok = await tableService.MergeTablesAsync(tableNumber, req.TargetTableNumber);
                return ok
                    ? Results.Ok(new { Success = true, Message = Texts.T("messages.tables_merged", ("from", tableNumber), ("to", req.TargetTableNumber)) })
                    : Results.BadRequest(new { Success = false, Message = Texts.T("errors.table_merge_failed") });
            }
            catch (OrderLockedByReceiptException)
            {
                return OrderLocked();
            }
        });

        orderGroup.MapPost("/{orderId:guid}/discount", async (
            Guid orderId,
            ApplyOrderDiscountRequest req,
            IOrderDiscountService discountService,
            System.Security.Claims.ClaimsPrincipal user) =>
        {
            // Plus de 2 décimales : serveur (AwayFromZero) et clients (Math.round) divergeraient d'un centime.
            if (req.Value != Math.Round(req.Value, 2))
            {
                return Results.BadRequest(new { Success = false, Message = Texts.T("errors.discount_value_precision") });
            }

            var opId = Guid.Empty;
            var subClaim = user.FindFirst(System.Security.Claims.ClaimTypes.NameIdentifier)?.Value
                ?? user.FindFirst("sub")?.Value;
            if (!Guid.TryParse(subClaim, out opId) && req.OperatorId.HasValue)
            {
                opId = req.OperatorId.Value;
            }

            try
            {
                var updated = await discountService.ApplyGlobalDiscountAsync(orderId, req.Type, req.Value, req.Reason, opId);
                return Results.Ok(new { Success = true, TotalTtc = updated.TotalTtc.ToDecimal() });
            }
            catch (OrderLockedByReceiptException)
            {
                return OrderLocked();
            }
            catch (Exception)
            {
                return Results.BadRequest(new { Success = false, Message = Texts.T("errors.discount_failed") });
            }
        }).RequireAuthorization("RequireManagerOrAdmin");

        orderGroup.MapPost("/{orderId:guid}/items/{itemId:guid}/comp", async (
            Guid orderId,
            Guid itemId,
            CompOrderItemRequest req,
            IOrderDiscountService discountService,
            System.Security.Claims.ClaimsPrincipal user) =>
        {
            var opId = Guid.Empty;
            var subClaim = user.FindFirst(System.Security.Claims.ClaimTypes.NameIdentifier)?.Value
                ?? user.FindFirst("sub")?.Value;
            if (!Guid.TryParse(subClaim, out opId) && req.OperatorId.HasValue)
            {
                opId = req.OperatorId.Value;
            }

            try
            {
                var updated = await discountService.CompOrderItemAsync(orderId, itemId, req.Reason, opId);
                return Results.Ok(new { Success = true, TotalTtc = updated.TotalTtc.ToDecimal() });
            }
            catch (OrderLockedByReceiptException)
            {
                return OrderLocked();
            }
            catch (Exception)
            {
                return Results.BadRequest(new { Success = false, Message = Texts.T("errors.comp_failed") });
            }
        }).RequireAuthorization("RequireManagerOrAdmin");

        // Remise en % ou en montant sur une ligne (0 = retirer) : mêmes règles que la remise globale, ligne offerte refusée.
        orderGroup.MapPost("/{orderId:guid}/items/{itemId:guid}/discount", async (
            Guid orderId,
            Guid itemId,
            DiscountOrderItemRequest req,
            IOrderDiscountService discountService,
            System.Security.Claims.ClaimsPrincipal user) =>
        {
            // Un type sans valeur retirerait la remise en silence (Percent vaut 0) : refusé.
            if (req.Type is not null && req.Value is null)
            {
                return Results.BadRequest(new { Success = false, Message = Texts.T("errors.discount_failed") });
            }

            var type = req.Type ?? DiscountType.Percentage;
            var value = req.Value ?? req.Percent;
            if (value != Math.Round(value, 2))
            {
                return Results.BadRequest(new { Success = false, Message = Texts.T("errors.discount_value_precision") });
            }

            var subClaim = user.FindFirst(System.Security.Claims.ClaimTypes.NameIdentifier)?.Value
                ?? user.FindFirst("sub")?.Value;
            if (!Guid.TryParse(subClaim, out var opId) && req.OperatorId.HasValue)
            {
                opId = req.OperatorId.Value;
            }

            try
            {
                var updated = await discountService.DiscountOrderItemAsync(orderId, itemId, type, value, req.Reason, opId);
                return Results.Ok(new { Success = true, TotalTtc = updated.TotalTtc.ToDecimal() });
            }
            catch (OrderLockedByReceiptException)
            {
                return OrderLocked();
            }
            catch (Exception)
            {
                return Results.BadRequest(new { Success = false, Message = Texts.T("errors.discount_failed") });
            }
        }).RequireAuthorization("RequireManagerOrAdmin");

        // Siège d'une ligne non envoyée (null = partagé) : geste de serveur, tout opérateur. Fixe une valeur : pas de clé d'idempotence,
        // pas de diffusion SignalR (comme la remise de ligne) ; les autres appareils le voient au rechargement de la table.
        orderGroup.MapPost("/{orderId:guid}/items/{itemId:guid}/seat", async (
            Guid orderId,
            Guid itemId,
            SetLineSeatRequest req,
            ITableManagementService tableService) =>
        {
            if (req.SeatNumber is < 1 or > 99)
            {
                return Results.BadRequest(new { Success = false, Code = "seat_invalid", Message = Texts.T("errors.seat_invalid") });
            }

            try
            {
                return await tableService.SetLineSeatAsync(orderId, itemId, req.SeatNumber) switch
                {
                    SeatChangeResult.NotFound => Results.NotFound(new { Success = false, Message = Texts.T("errors.order_not_found") }),
                    SeatChangeResult.AlreadySent => Results.Json(
                        new { Success = false, Code = "line_already_sent", Message = Texts.T("errors.line_already_sent") },
                        statusCode: StatusCodes.Status409Conflict),
                    _ => Results.Ok(new { Success = true, req.SeatNumber })
                };
            }
            catch (OrderLockedByReceiptException)
            {
                return OrderLocked();
            }
        }).RequireAuthorization();

        // Ligne envoyée : annulation (manager ou admin, motif, trace, JET). Ligne non envoyée : correction (tout opérateur).
        orderGroup.MapPost("/{orderId:guid}/items/{itemId:guid}/void", async (
            Guid orderId,
            Guid itemId,
            VoidOrderItemRequest req,
            IOrderLineVoidService voidService,
            AppDbContext db,
            IHubContext<KitchenHub> hubContext,
            PrintDispatcher printing,
            ILogger<PrintDispatcher> logger,
            System.Security.Claims.ClaimsPrincipal user,
            [FromHeader(Name = "Idempotency-Key")] string? idempotencyKey) =>
        {
            var subClaim = user.FindFirst(System.Security.Claims.ClaimTypes.NameIdentifier)?.Value ?? user.FindFirst("sub")?.Value;
            _ = Guid.TryParse(subClaim, out var opId);
            // Clé facultative (anciens clients) : un UUID par intention de l'utilisateur, renvoyé tel quel sur une nouvelle tentative.
            Guid? key = null;
            if (idempotencyKey is not null)
            {
                if (!Guid.TryParse(idempotencyKey, out var parsed))
                    return Results.BadRequest(new { Success = false, Code = "idempotency_key_invalid", Message = Texts.T("errors.idempotency_key_invalid") });
                key = parsed;
            }

            var result = await voidService.VoidAsync(orderId, itemId, req.Quantity, req.Reason, opId, key);
            switch (result.Outcome)
            {
                case OrderLineVoidOutcome.NotFound:
                    return Results.NotFound(new { Success = false, Message = Texts.T("errors.order_not_found") });
                case OrderLineVoidOutcome.Forbidden:
                    return Results.Json(new { Success = false, Message = Texts.T("errors.authorization_insufficient") }, statusCode: StatusCodes.Status403Forbidden);
                case OrderLineVoidOutcome.ReasonRequired:
                    return Results.BadRequest(new { Success = false, Message = Texts.T("errors.line_void_reason_required") });
                case OrderLineVoidOutcome.ReasonTooLong:
                    return Results.BadRequest(new { Success = false, Message = Texts.T("errors.line_void_reason_too_long", ("max", OrderLineVoid.MaxReasonLength)) });
                case OrderLineVoidOutcome.InvalidQuantity:
                    return Results.BadRequest(new { Success = false, Message = Texts.T("errors.line_void_quantity_invalid") });
                case OrderLineVoidOutcome.OrderHasReceipts:
                    return Results.Conflict(new { Success = false, Code = "order_has_receipts", Message = Texts.T("errors.order_has_receipts", ("receipts", result.Detail)) });
                case OrderLineVoidOutcome.NotModifiable:
                    return Results.Conflict(new { Success = false, Code = "order_not_modifiable", Message = Texts.T("errors.order_not_modifiable") });
                case OrderLineVoidOutcome.IdempotencyKeyReuse:
                    return Results.Conflict(new { Success = false, Code = "idempotency_key_reuse", Message = Texts.T("errors.idempotency_key_reuse") });
            }
            // Rejeu : même réponse que la première fois, sans diffusion ni bon d'annulation.
            if (result.Replayed)
                return Results.Ok(new { Success = true, result.VoidId, TotalTtc = Money.FromCents(result.TotalTtcCents).ToDecimal() });

            var order = await db.Orders.AsNoTracking().Include(o => o.Items).FirstAsync(o => o.Id == orderId);
            if (result.Outcome == OrderLineVoidOutcome.Voided)
            {
                // L'annulation est validée : ni la diffusion ni l'impression ne doivent la transformer en erreur.
                try
                {
                    await hubContext.Clients.All.SendAsync("ReceiveKitchenUpdate", "ITEM_VOIDED", order.TableNumber);
                }
                catch (Exception ex)
                {
                    HospitalityLogMessages.VoidBroadcastFailed(logger, ex, orderId);
                }
                try
                {
                    await printing.QueueKitchenCancellationAsync(result.VoidId!.Value);
                }
                catch (Exception ex)
                {
                    HospitalityLogMessages.VoidSlipFailed(logger, ex, orderId);
                }
            }
            return Results.Ok(new { Success = true, result.VoidId, TotalTtc = order.TotalTtc.ToDecimal() });
        });

        orderGroup.MapDelete("/{orderId:guid}/discount", async (Guid orderId, IOrderDiscountService discountService) =>
        {
            try
            {
                var updated = await discountService.RemoveDiscountAsync(orderId);
                return Results.Ok(new { Success = true, TotalTtc = updated.TotalTtc.ToDecimal() });
            }
            catch (OrderLockedByReceiptException)
            {
                return OrderLocked();
            }
        }).RequireAuthorization("RequireManagerOrAdmin");

        tableGroup.MapPost("/{tableNumber}/fire-suite", async (string tableNumber, AppDbContext db, IHubContext<KitchenHub> hubContext, PrintDispatcher printing) =>
        {
            var table = await db.DiningTables.FirstOrDefaultAsync(t => t.TableNumber == tableNumber);
            if (table?.ActiveOrderId is not null)
            {
                var order = await db.Orders.Include(o => o.Items).FirstOrDefaultAsync(o => o.Id == table.ActiveOrderId.Value);
                if (order is not null)
                {
                    var suiteItems = order.Items.Where(i => i.Course == CourseType.Suite).ToList();
                    if (suiteItems.Count > 0)
                    {
                        var ticket = new KitchenTicket
                        {
                            Id = UuidV7.NewGuid(),
                            OrderId = order.Id,
                            TableNumber = tableNumber,
                            StationId = "HOT_KITCHEN",
                            Status = TicketStatus.Pending,
                            DispatchedAtUtc = DateTimeOffset.UtcNow,
                            Items = suiteItems.Select(i => new KitchenTicketItem
                            {
                                Id = UuidV7.NewGuid(),
                                ProductId = i.ProductId,
                                ProductName = $"[RÉCLAME SUITE] {i.ProductName}",
                                Quantity = i.Quantity,
                                ModifiersSummary = i.SelectedModifiers.Count > 0 ? string.Join(", ", i.SelectedModifiers) : null
                            }).ToList()
                        };
                        db.KitchenTickets.Add(ticket);
                        await db.SaveChangesAsync();
                        await printing.QueueKitchenTicketsAsync([ticket.Id]);
                    }
                }
            }
            await hubContext.Clients.All.SendAsync("ReceiveKitchenUpdate", "SUITE_CLAIMED", tableNumber);
            return Results.Ok(new { Success = true, Message = Texts.T("messages.next_course_fired", ("table", tableNumber)) });
        });

        hotelGroup.MapGet("/rooms", async (IRoomBillingService roomService) =>
        {
            var rooms = await roomService.GetAllOccupiedRoomsAsync();
            return Results.Ok(rooms);
        });

        hotelGroup.MapGet("/rooms/{roomNumber}", async (string roomNumber, IRoomBillingService roomService) =>
        {
            var room = await roomService.GetRoomOccupantAsync(roomNumber);
            return room is not null ? Results.Ok(room) : Results.NotFound(new { Message = Texts.T("errors.room_not_found", ("room", roomNumber)) });
        });

        hotelGroup.MapPost("/room-charge", async (RoomChargeRequest req, IRoomBillingService roomService, ITableManagementService tableService, ICheckoutPaymentService checkoutService, IDeviceService deviceService, AppDbContext db, HttpContext http) =>
        {
            try
            {
                var charge = await roomService.PostRoomChargeAsync(
                    req.OrderId,
                    req.TableNumber,
                    req.RoomNumber,
                    req.GuestName,
                    Money.FromDecimal(req.Amount, "EUR"),
                    Money.FromDecimal(req.TipAmount, "EUR"),
                    req.SignatureDataUrl,
                    req.Notes
                );

                string terminalId = "POS_MAIN_TERM";
                if (http.Request.Headers.TryGetValue("X-Device-Token", out var token) && !string.IsNullOrWhiteSpace(token))
                {
                    var dev = await deviceService.AuthenticateAsync(token.ToString(), http.RequestAborted);
                    if (dev != null && !string.IsNullOrWhiteSpace(dev.TerminalId)) terminalId = dev.TerminalId;
                }

                var order = await db.Orders.FirstOrDefaultAsync(o => o.Id == req.OrderId);
                if (order != null && PaymentSettlementRules.IsSettleable(order.Status))
                {
                    if (req.TipAmount > 0)
                    {
                        order.TipAmount = Money.FromDecimal(req.TipAmount, "EUR");
                        await db.SaveChangesAsync();
                    }
                    long totalCents = Money.FromDecimal(req.Amount + req.TipAmount, "EUR").AmountInCents;
                    var tenders = new List<PaymentTenderRequest>
                    {
                        new(PaymentMethod.RoomCharge, totalCents, totalCents)
                    };
                    await checkoutService.ProcessPaymentTendersAsync(req.OrderId, terminalId, tenders);
                }

                await tableService.UpdateTableStatusAsync(req.TableNumber, TableStatus.Free);

                return Results.Ok(new
                {
                    Success = true,
                    ChargeId = charge.Id,
                    RoomNumber = charge.RoomNumber,
                    GuestName = charge.GuestName,
                    TotalCharged = (charge.Amount + charge.TipAmount).ToDecimal(),
                    Message = Texts.T("messages.room_charge_recorded",
                        ("amount", (charge.Amount + charge.TipAmount).ToDecimal().ToString("0.00", CultureInfo.InvariantCulture)),
                        ("room", charge.RoomNumber), ("guest", charge.GuestName))
                });
            }
            catch (Exception)
            {
                return Results.BadRequest(new { Success = false, Message = Texts.T("errors.room_charge_failed") });
            }
        }).AddEndpointFilter<IdempotencyFilter<RoomChargeRequest>>();
    }
}

internal static partial class HospitalityLogMessages
{
    [LoggerMessage(EventId = 7001, Level = LogLevel.Warning, Message = "Diffusion ITEM_VOIDED impossible pour la commande {OrderId} ; l'annulation est enregistrée.")]
    public static partial void VoidBroadcastFailed(ILogger logger, Exception exception, Guid orderId);

    [LoggerMessage(EventId = 7002, Level = LogLevel.Warning, Message = "Bon d'annulation non mis en file pour la commande {OrderId} ; l'annulation est enregistrée.")]
    public static partial void VoidSlipFailed(ILogger logger, Exception exception, Guid orderId);
}
