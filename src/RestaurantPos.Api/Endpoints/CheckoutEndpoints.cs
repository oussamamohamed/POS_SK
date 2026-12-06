using System;
using System.Globalization;
using System.Linq;
using System.Security.Claims;
using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Routing;
using Microsoft.AspNetCore.SignalR;
using Microsoft.EntityFrameworkCore;
using RestaurantPos.Api.Hubs;
using RestaurantPos.Api.Services;
using RestaurantPos.Application.Common.Interfaces;
using RestaurantPos.Application.DTOs;
using RestaurantPos.Domain.Entities;
using RestaurantPos.Domain.Enums;
using RestaurantPos.Domain.ValueObjects;
using RestaurantPos.Infrastructure.Localization;
using RestaurantPos.Infrastructure.Persistence;
using RestaurantPos.Infrastructure.Printing;
using RestaurantPos.Infrastructure.Services;

namespace RestaurantPos.Api.Endpoints;

public static class CheckoutEndpoints
{
    public static void MapCheckoutEndpoints(this IEndpointRouteBuilder app)
    {
        var group = app.MapGroup("/api/checkout")
                       .WithTags("Checkout & Payments")
                       .RequireAuthorization()
                       .AddEndpointFilter<StockAvailabilityFilter>()
                       .AddEndpointFilter<AlertEvaluationFilter>();

        group.MapPost("/pay", async (PaymentSettlementRequest req, ICheckoutPaymentService checkout, AppDbContext db, IMealVoucherPolicyService mealVoucherPolicyService, PrintDispatcher printing, IHubContext<PosHub, IPosHubClient> hub, CardTerminalCharger cardTerminal, HttpContext http) =>
        {
            var orderId = req.OrderId;
            if (orderId == Guid.Empty || !await db.Orders.AnyAsync(o => o.Id == orderId))
            {
                if (!string.IsNullOrWhiteSpace(req.TableNumber))
                {
                    var alt = NormalizeAltTableNumber(req.TableNumber);
                    var table = await db.DiningTables.FirstOrDefaultAsync(t => t.TableNumber == req.TableNumber || (alt != null && t.TableNumber == alt));
                    if (table?.ActiveOrderId != null && await db.Orders.AnyAsync(o => o.Id == table.ActiveOrderId.Value))
                    {
                        orderId = table.ActiveOrderId.Value;
                    }
                    else
                    {
                        var openOrder = await db.Orders
                            .Where(o => (o.TableNumber == req.TableNumber || (alt != null && o.TableNumber == alt))
                                        && o.Status != OrderStatus.Paid && o.Status != OrderStatus.Cancelled)
                            .OrderByDescending(o => o.CreatedAtUtc)
                            .FirstOrDefaultAsync();
                        if (openOrder is not null)
                        {
                            orderId = openOrder.Id;
                        }
                    }
                }
            }

            if (orderId == Guid.Empty || !await db.Orders.AnyAsync(o => o.Id == orderId))
            {
                long totalTendersCents = req.Tenders != null ? (long)Math.Round(req.Tenders.Sum(t => t.Amount) * 100) : 0;
                // Commande créée à la volée : règlements tous > 0 et total > 0 (comme sync/receipt), sinon rien n'est créé.
                if (req.Lines is null && totalTendersCents > 0 && (req.Tenders ?? []).All(t => t.Amount > 0))
                {
                    // Tout refus se décide avant la création : un pourboire est toujours refusé ici (somme des règlements < reste + pourboire).
                    var flyTenders = req.Tenders!.Select(t => new PaymentTenderRequest(t.Method, (long)Math.Round(t.Amount * 100), (long)Math.Round(t.Tendered * 100))).ToList();
                    if (req.TipAmount != 0 || !PaymentSettlementRules.AreTendersAcceptable(flyTenders, OrderStatus.Open, true, totalTendersCents, 0))
                    {
                        return Results.BadRequest(new { Message = Texts.T("errors.payment_failed") });
                    }

                    var newOrder = new Order
                    {
                        Id = orderId != Guid.Empty ? orderId : Guid.NewGuid(),
                        TableNumber = !string.IsNullOrWhiteSpace(req.TableNumber) ? req.TableNumber : "Comptoir",
                        Status = OrderStatus.Open,
                        CreatedAtUtc = DateTimeOffset.UtcNow
                    };
                    newOrder.Items.Add(new OrderItem
                    {
                        OrderId = newOrder.Id,
                        ProductId = Guid.NewGuid(),
                        ProductName = $"Vente {newOrder.TableNumber}",
                        UnitPrice = Money.FromCents(totalTendersCents),
                        Quantity = 1,
                        TaxRatePercent = 10.0m
                    });
                    db.Orders.Add(newOrder);
                    await db.SaveChangesAsync();
                    orderId = newOrder.Id;
                }
                else if ((req.Tenders ?? []).Any(t => t.Amount <= 0))
                {
                    return Results.BadRequest(new { Message = Texts.T("errors.payment_failed") });
                }
                else
                {
                    return Results.BadRequest(new { Message = Texts.T("errors.order_not_found_for_payment") });
                }
            }

            var tenderRequests = (req.Tenders ?? []).Select(t => new PaymentTenderRequest(
                t.Method,
                (long)Math.Round(t.Amount * 100),
                (long)Math.Round(t.Tendered * 100)
            )).ToList();

            // Paiement par article : le serveur recalcule le montant ; tout refus tombe avant le pourboire, le TPE et l'écriture.
            var selection = req.Lines?.Select(l => new ReceiptLineSelection(l.OrderItemId, l.Quantity, l.SharedBy)).ToList();
            LineQuote? lineQuote = null;
            using var orderGate = selection is not null ? await OrderPaymentGate.EnterAsync(orderId, http.RequestAborted) : null;
            if (selection is not null)
            {
                try
                {
                    lineQuote = await LineSelectionQuoting.QuoteAsync(db, orderId, selection, http.RequestAborted);
                }
                catch (LineSelectionException ex)
                {
                    return LineSelectionFailure(ex);
                }

                if (tenderRequests.Sum(t => t.AmountInCents) - Math.Max(0, (long)Math.Round(req.TipAmount * 100)) != lineQuote.TotalCents)
                {
                    return LineSelectionFailure(new LineSelectionException("amount_mismatch"));
                }

                // Ajout d'articles après un paiement par article : les parts arrondies peuvent dépasser le reste ; refusé avant le TPE, jamais après.
                var dueOrder = await db.Orders.Include(o => o.Items).FirstAsync(o => o.Id == orderId, http.RequestAborted);
                if (lineQuote.TotalCents > PaymentSettlementRules.DueCents(dueOrder, await PaymentSettlementRules.PaidCentsAsync(db, orderId)))
                {
                    return LineSelectionFailure(new LineSelectionException("amount_mismatch"));
                }
            }

            var voucherTender = (req.Tenders ?? []).FirstOrDefault(t => t.Method == PaymentMethod.MealVoucher);
            if (voucherTender != null)
            {
                var orderForVoucher = await db.Orders.Include(o => o.Items).FirstOrDefaultAsync(o => o.Id == orderId);
                if (orderForVoucher != null)
                {
                    var voucherValidation = mealVoucherPolicyService.ValidateVoucherTender(orderForVoucher, voucherTender.Amount, voucherTender.Tendered > 0 ? voucherTender.Tendered : null, MealVoucherOverpaymentPolicy.CapAtBalance);
                    if (!voucherValidation.IsAllowed)
                    {
                        return Results.BadRequest(new { Message = voucherValidation.ErrorMessage });
                    }
                }

                // Plafond propre à la sélection : seuls ses articles éligibles comptent.
                long voucherCap = lineQuote is null ? long.MaxValue : Math.Min(lineQuote.MealVoucherEligibleCents, 2500);
                if ((long)Math.Round(voucherTender.Amount * 100) > voucherCap)
                {
                    return Results.BadRequest(new
                    {
                        Message = Texts.T("errors.meal_voucher_above_legal_cap",
                            ("amount", voucherTender.Amount.ToString("0.00", CultureInfo.InvariantCulture)),
                            ("max", (voucherCap / 100m).ToString("0.00", CultureInfo.InvariantCulture)))
                    });
                }
            }

            if (req.TipAmount < 0)
            {
                return Results.BadRequest(new { Message = Texts.T("errors.tip_invalid") });
            }

            Order? tippedOrder = null;
            long tipCents = (long)Math.Round(req.TipAmount * 100);
            if (tipCents > 0)
            {
                tippedOrder = await db.Orders.Include(o => o.Items).FirstAsync(o => o.Id == orderId);
                var paidCents = await PaymentSettlementRules.PaidCentsAsync(db, orderId);
                var remainingCents = tippedOrder.TotalTtc.AmountInCents + tippedOrder.TipAmount.AmountInCents - paidCents;
                // Un pourboire sur un paiement partiel entrerait dans le montant fiscal du reçu (ratio) : refusé.
                if (tenderRequests.Sum(t => t.AmountInCents) < remainingCents + tipCents)
                {
                    return Results.BadRequest(new { Message = Texts.T("errors.tip_only_on_final_payment") });
                }
                tippedOrder.TipAmount = Money.FromCents(tippedOrder.TipAmount.AmountInCents + tipCents);
                await db.SaveChangesAsync();
            }

            var terminalId = RequireDeviceFilter.PairedDevice(http).TerminalId;

            // TPE : le montant part au terminal avant toute écriture ; refus, délai ou terminal absent = rien n'est soldé, le client relance.
            var card = await cardTerminal.ChargeAsync(tenderRequests, orderId, http.RequestAborted);
            if (card.Failure is not null)
            {
                if (tippedOrder is not null)
                {
                    tippedOrder.TipAmount = Money.FromCents(tippedOrder.TipAmount.AmountInCents - tipCents);
                    await db.SaveChangesAsync();
                }
                return card.Failure;
            }

            CheckoutResult result;
            try
            {
                result = await checkout.ProcessPaymentTendersAsync(orderId, terminalId, tenderRequests, lines: selection);
            }
            catch (LineSelectionException ex)
            {
                // Course perdue entre le devis et l'écriture : rien n'est soldé, le client relance.
                if (card.Reference is not null) cardTerminal.LogApprovedButNotRecorded(orderId, card.Reference);
                if (tippedOrder is not null)
                {
                    db.ChangeTracker.Clear();
                    var order = await db.Orders.FirstAsync(o => o.Id == orderId);
                    order.TipAmount = Money.FromCents(order.TipAmount.AmountInCents - tipCents);
                    await db.SaveChangesAsync();
                }
                return LineSelectionFailure(ex);
            }
            catch when (tippedOrder is not null)
            {
                // Paiement en échec : le pourboire enregistré ci-dessus ne doit pas rester sans reçu.
                // Le suivi EF peut contenir le reçu non écrit : on repart d'un contexte propre.
                db.ChangeTracker.Clear();
                var order = await db.Orders.FirstAsync(o => o.Id == orderId);
                order.TipAmount = Money.FromCents(order.TipAmount.AmountInCents - tipCents);
                await db.SaveChangesAsync();
                throw;
            }

            if (!result.IsSuccess)
            {
                if (card.Reference is not null) cardTerminal.LogApprovedButNotRecorded(orderId, card.Reference);
                if (tippedOrder is not null)
                {
                    tippedOrder.TipAmount = Money.FromCents(tippedOrder.TipAmount.AmountInCents - tipCents);
                    await db.SaveChangesAsync();
                }
                return Results.BadRequest(new { Message = Texts.T("errors.payment_failed") });
            }

            var hasCash = (req.Tenders ?? []).Any(t => t.Method == PaymentMethod.Cash);
            var printQueued = req.RequestReceiptPrint && (result.RemainingBalanceCents == 0 || selection is not null)
                && await printing.QueueTableReceiptAsync(orderId, terminalId, result.ReceiptNumber, hasCash);

            // Une table soldée termine la réservation installée dessus : les écrans de réservations se rechargent.
            if (result.RemainingBalanceCents == 0) await hub.Clients.All.OnReservationsChanged();

            return Results.Ok(new
            {
                result.ReceiptNumber,
                TotalPaid = result.TotalPaidCents / 100.0m,
                ChangeGiven = result.ChangeGivenCents / 100.0m,
                RemainingBalance = result.RemainingBalanceCents / 100.0m,
                result.FiscalSignature,
                FiscalTimestampUtc = DateTimeOffset.UtcNow,
                PrintQueued = printQueued
            });
        }).RequirePairedDevice().AddEndpointFilter<IdempotencyFilter<PaymentSettlementRequest>>();

        // Devis d'un paiement par article : n'écrit rien.
        group.MapPost("/lines-quote", async (LineQuoteRequest req, AppDbContext db, HttpContext http) =>
        {
            try
            {
                var selection = (req.Lines ?? []).Select(l => new ReceiptLineSelection(l.OrderItemId, l.Quantity, l.SharedBy)).ToList();
                var quote = await LineSelectionQuoting.QuoteAsync(db, req.OrderId, selection, http.RequestAborted);
                return Results.Ok(new
                {
                    Amount = quote.TotalCents / 100m,
                    VatByRate = quote.VatByRate.ToDictionary(v => v.Key.ToString(CultureInfo.InvariantCulture), v => v.Value / 100m),
                    MealVoucherEligibleAmount = quote.MealVoucherEligibleCents / 100m,
                    Lines = quote.AmountByItem.Select(a => new { OrderItemId = a.Key, Amount = a.Value / 100m })
                });
            }
            catch (LineSelectionException ex)
            {
                return LineSelectionFailure(ex);
            }
        }).RequirePairedDevice();

        // Void receipt endpoint
        group.MapPost("/void/{receiptId:guid}", async (Guid receiptId, VoidReceiptRequest req, ICheckoutPaymentService checkout, AppDbContext db, INF525FiscalAuditService fiscal, HttpContext http, ClaimsPrincipal user) =>
        {
            var operatorId = Guid.Empty;
            var subClaim = user.FindFirst(ClaimTypes.NameIdentifier)?.Value
                ?? user.FindFirst("sub")?.Value;
            if (Guid.TryParse(subClaim, out var parsedId))
            {
                operatorId = parsedId;
            }
            else if (req.OperatorId != Guid.Empty)
            {
                operatorId = req.OperatorId;
            }

            if (operatorId == Guid.Empty)
            {
                return Results.BadRequest(new { Message = Texts.T("errors.operator_required_for_void") });
            }

            var original = await db.FiscalReceipts.AsNoTracking().FirstOrDefaultAsync(r => r.Id == receiptId);
            if (original is not null && await fiscal.IsInClosedPeriodAsync(original.TerminalId, original.CreatedAtUtc))
            {
                return Results.Json(new { code = "void_after_closure", message = Texts.T("errors.void_after_closure") }, statusCode: StatusCodes.Status409Conflict);
            }

            var hasRoomTender = await db.PaymentTenders.AnyAsync(t => t.FiscalReceiptId == receiptId && t.Method == PaymentMethod.RoomCharge);
            if (hasRoomTender)
            {
                return Results.Json(new { message = "Annulation impossible : ce reçu comprend une facturation chambre (la note de chambre ne serait pas rétablie)." }, statusCode: StatusCodes.Status409Conflict);
            }

            var result = await checkout.VoidReceiptAsync(receiptId, RequireDeviceFilter.PairedDevice(http).TerminalId, operatorId, req.Restock);
            if (!result.IsSuccess)
            {
                return Results.BadRequest(new { Message = Texts.T("errors.void_failed") });
            }

            return Results.Ok(new
            {
                result.ReceiptNumber,
                RefundedAmount = result.TotalPaidCents / 100.0m,
                result.FiscalSignature,
                FiscalTimestampUtc = DateTimeOffset.UtcNow
            });
        }).RequireAuthorization("RequireManagerOrAdmin").RequirePairedDevice().AddEndpointFilter<IdempotencyFilter<VoidReceiptRequest>>();

        group.MapPost("/receipts/{receiptId}/reprint", async (
            string receiptId,
            AppDbContext db,
            PrintDispatcher printing,
            ClaimsPrincipal user,
            CancellationToken ct) =>
        {
            FiscalReceipt? receipt = null;
            if (Guid.TryParse(receiptId, out var id))
            {
                receipt = await db.FiscalReceipts.AsNoTracking().FirstOrDefaultAsync(r => r.Id == id, ct);
            }
            receipt ??= await db.FiscalReceipts.AsNoTracking().FirstOrDefaultAsync(r => r.ReceiptNumber == receiptId, ct);

            if (receipt is null)
            {
                return Results.NotFound(new { code = "receipt_not_found", message = Texts.T("errors.receipt_not_found") });
            }

            Guid? opId = Guid.TryParse(user.FindFirst(ClaimTypes.NameIdentifier)?.Value ?? user.FindFirst("sub")?.Value, out var parsedOpId) ? parsedOpId : null;
            var (printQueued, duplicateNumber) = await printing.QueueReceiptReprintAsync(receipt, opId, ct);
            return Results.Ok(new { printQueued, duplicateNumber });
        }).RequireAuthorization("RequireManagerOrAdmin");
    }

    private static IResult LineSelectionFailure(LineSelectionException ex) =>
        Results.Json(new { Success = false, ex.Code, Message = Texts.T($"errors.{ex.Code}") }, statusCode: ex.Code == "line_exhausted" ? StatusCodes.Status409Conflict : StatusCodes.Status400BadRequest);

    private static string? NormalizeAltTableNumber(string tableNumber)
    {
        if (tableNumber.StartsWith("T0", StringComparison.OrdinalIgnoreCase) && tableNumber.Length == 3)
        {
            return "T" + tableNumber[2];
        }
        if (tableNumber.StartsWith("T", StringComparison.OrdinalIgnoreCase) && tableNumber.Length == 2 && char.IsDigit(tableNumber[1]))
        {
            return "T0" + tableNumber[1];
        }
        return null;
    }
}
