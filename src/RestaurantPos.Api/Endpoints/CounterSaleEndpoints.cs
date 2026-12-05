using System;
using System.Collections.Generic;
using System.Linq;
using System.Security.Claims;
using System.Text.Json;
using System.Threading.Tasks;
using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Routing;
using Microsoft.EntityFrameworkCore;
using RestaurantPos.Api.Security;
using RestaurantPos.Api.Services;
using RestaurantPos.Application.Common.Interfaces;
using RestaurantPos.Application.DTOs;
using RestaurantPos.Domain.Common;
using RestaurantPos.Domain.Entities;
using RestaurantPos.Domain.Enums;
using RestaurantPos.Domain.ValueObjects;
using RestaurantPos.Infrastructure.Localization;
using RestaurantPos.Infrastructure.Persistence;
using RestaurantPos.Infrastructure.Printing;
using RestaurantPos.Infrastructure.Services;

namespace RestaurantPos.Api.Endpoints;

public static class CounterSaleEndpoints
{
    public static void MapCounterSaleEndpoints(this IEndpointRouteBuilder app)
    {
        var group = app.MapGroup("/api/orders/counter")
                       .WithTags("Counter & Takeaway Sales")
                       .RequireAuthorization()
                       .AddEndpointFilter<StockAvailabilityFilter>()
                       .AddEndpointFilter<AlertEvaluationFilter>();

        // 1. Get or Open Direct Counter Order
        group.MapPost("/direct", async (DirectCounterOpenRequest req, AppDbContext db, ITableManagementService tableService) =>
        {
            const string counterTableNumber = "Comptoir";
            var table = await db.DiningTables.FirstOrDefaultAsync(t => t.TableNumber == counterTableNumber);
            if (table == null)
            {
                table = new DiningTable
                {
                    TableNumber = counterTableNumber,
                    Capacity = 1,
                    Status = TableStatus.Free,
                    PositionX = 0,
                    PositionY = 0
                };
                db.DiningTables.Add(table);
                await db.SaveChangesAsync();
            }

            Order order;
            if (table.ActiveOrderId.HasValue)
            {
                order = await db.Orders
                    .Include(o => o.Items)
                    .FirstOrDefaultAsync(o => o.Id == table.ActiveOrderId.Value) ?? new Order();
            }
            else
            {
                order = new Order
                {
                    TableNumber = counterTableNumber,
                    Status = OrderStatus.Open,
                    Destination = req.Destination ?? OrderDestination.Takeaway
                };
                db.Orders.Add(order);
                table.ActiveOrderId = order.Id;
                table.Status = TableStatus.Occupied;
                table.OpenedAtUtc = DateTimeOffset.UtcNow;
                await db.SaveChangesAsync();
            }

            var activeOrderDto = await tableService.GetActiveOrderForTableAsync(counterTableNumber);
            return Results.Ok(activeOrderDto);
        });

        // 2. Switch Destination & Recalculate Taxes
        app.MapPost("/api/orders/{orderId:guid}/destination", async (Guid orderId, SwitchDestinationRequest req, AppDbContext db, ITableManagementService tableService) =>
        {
            Order? order;
            try
            {
                order = await db.ExecuteInTransactionAsync(async ct =>
                {
                    var found = await db.Orders.Include(o => o.Items).FirstOrDefaultAsync(o => o.Id == orderId, ct);
                    if (found is null)
                    {
                        return null;
                    }

                    if (found.Destination != req.Destination)
                    {
                        await PaymentSettlementRules.EnsureNoActiveReceiptAsync(db, orderId, ct);
                        found.Destination = req.Destination;
                        await db.SaveChangesAsync(ct);
                    }

                    return found;
                });
            }
            catch (OrderLockedByReceiptException)
            {
                return HospitalityEndpoints.OrderLocked();
            }

            if (order == null)
            {
                return Results.NotFound(new { Message = Texts.T("errors.order_not_found") });
            }

            var activeOrderDto = await tableService.GetActiveOrderForTableAsync(order.TableNumber);
            return Results.Ok(activeOrderDto);
        }).RequireAuthorization();

        // 3. Park Cart on Hold
        group.MapPost("/hold", async (HoldCounterOrderRequest req, AppDbContext db, IHeldOrderStorageService heldStorage, ClaimsPrincipal user) =>
        {
            var order = await db.Orders
                .Include(o => o.Items)
                .FirstOrDefaultAsync(o => o.Id == req.OrderId);

            if (order == null || order.Items.Count == 0)
            {
                return Results.BadRequest(new { Message = Texts.T("errors.hold_empty_cart") });
            }

            // Comme l'iPad : une commande déjà en partie réglée (note partagée, ou rouverte après annulation d'une part) ne part pas en attente,
            // son annulation au code superviseur laisserait un encaissement sur une commande annulée.
            if (await PaymentSettlementRules.PaidCentsAsync(db, order.Id) != 0)
            {
                return Results.Json(new { Message = Texts.T("errors.hold_partially_paid") }, statusCode: StatusCodes.Status409Conflict);
            }

            string terminalId = !string.IsNullOrWhiteSpace(req.TerminalId) ? req.TerminalId : "POS_MAIN_TERM";
            Guid staffId = req.StaffId ?? Guid.Empty;
            if (staffId == Guid.Empty && Guid.TryParse(user.FindFirstValue(ClaimTypes.NameIdentifier), out var parsedUserId))
            {
                staffId = parsedUserId;
            }

            var heldOrder = await heldStorage.HoldOrderAsync(order, terminalId, staffId, req.CustomerLabel);

            // Detach from active table so register is free for next sale
            var table = await db.DiningTables.FirstOrDefaultAsync(t => t.TableNumber == order.TableNumber);
            if (table != null)
            {
                table.ActiveOrderId = null;
                table.Status = TableStatus.Free;
                table.OpenedAtUtc = null;
                await db.SaveChangesAsync();
            }

            return Results.Ok(new HeldOrderDto(
                heldOrder.Id,
                heldOrder.TerminalId,
                heldOrder.OrderId,
                heldOrder.CustomerLabel,
                heldOrder.Destination,
                heldOrder.ItemCount,
                heldOrder.TotalTtc,
                heldOrder.HeldAtUtc,
                heldOrder.HeldByStaffId
            ));
        });

        // 4. List Held Orders
        group.MapGet("/held", async (string? terminalId, IHeldOrderStorageService heldStorage) =>
        {
            string term = terminalId ?? "POS_MAIN_TERM";
            var list = await heldStorage.GetActiveHeldOrdersAsync(term);
            return Results.Ok(list);
        });

        // 5. Recall Held Order
        group.MapPost("/held/{holdId:guid}/recall", async (Guid holdId, AppDbContext db, IHeldOrderStorageService heldStorage, ITableManagementService tableService) =>
        {
            const string counterTableNumber = "Comptoir";
            var table = await db.DiningTables.FirstOrDefaultAsync(t => t.TableNumber == counterTableNumber);
            if (table?.ActiveOrderId != null)
            {
                var current = await db.Orders.Include(o => o.Items).FirstOrDefaultAsync(o => o.Id == table.ActiveOrderId.Value);
                if (current != null && current.Items.Count > 0 && current.Status == OrderStatus.Open)
                {
                    return Results.Json(new { Message = "Le comptoir a déjà une vente en cours." }, statusCode: StatusCodes.Status409Conflict);
                }
                if (current != null && current.Items.Count == 0 && current.Status == OrderStatus.Open)
                {
                    current.Status = OrderStatus.Cancelled;
                }
            }

            var order = await heldStorage.RecallOrderAsync(holdId);
            if (order == null)
            {
                return Results.NotFound(new { Message = Texts.T("errors.held_order_not_found_or_recalled") });
            }

            if (table == null)
            {
                table = new DiningTable { TableNumber = counterTableNumber, Capacity = 1, Status = TableStatus.Occupied, PositionX = 0, PositionY = 0 };
                db.DiningTables.Add(table);
            }

            table.ActiveOrderId = order.Id;
            table.Status = TableStatus.Occupied;
            table.OpenedAtUtc ??= DateTimeOffset.UtcNow;
            await db.SaveChangesAsync();

            var activeOrderDto = await tableService.GetActiveOrderForTableAsync(counterTableNumber);
            return Results.Ok(activeOrderDto);
        });

        // 6. Void Held Order (Supervisor PIN Protected)
        group.MapPost("/held/{holdId:guid}/void", async (Guid holdId, VoidHeldOrderRequest req, AppDbContext db, IHeldOrderStorageService heldStorage, IOperatorAuthenticationService authService, IPinRateLimiterService rateLimiter, HttpContext http, IFiscalJournal fiscalJournal) =>
        {
            var guard = await SupervisorPinGuard.CheckAsync(req.SupervisorPin, http, authService, rateLimiter, http.RequestAborted);
            if (!guard.Allowed)
            {
                return guard.Rejection!;
            }

            var success = await heldStorage.VoidHeldOrderAsync(holdId, guard.OperatorId!.Value, req.VoidReason);
            if (!success)
            {
                return Results.NotFound(new { Message = Texts.T("errors.held_order_not_found") });
            }

            // Log JET audit event
            await fiscalJournal.AppendAsync(
                JournalEventTypes.EventHeldOrderVoided,
                new { HoldId = holdId, VoidedBy = guard.OperatorName, Reason = req.VoidReason },
                terminalId: !string.IsNullOrWhiteSpace(req.TerminalId) ? req.TerminalId : "POS_MAIN_TERM",
                operatorId: guard.OperatorId);

            return Results.Ok(new { Message = Texts.T("messages.held_order_cancelled") });
        });

        // 7. Counter & Takeaway Multi-Tender Checkout
        group.MapPost("/checkout", async (CounterCheckoutRequest req, AppDbContext db, ICheckoutPaymentService checkout, ITakeawayCounterService counterService, IMealVoucherPolicyService mealVoucherPolicyService, PrintDispatcher printing, CardTerminalCharger cardTerminal, HttpContext http) =>
        {
            var order = await db.Orders
                .Include(o => o.Items)
                .FirstOrDefaultAsync(o => o.Id == req.OrderId);

            if (order == null || order.Items.Count == 0)
            {
                return Results.BadRequest(new { Message = Texts.T("errors.order_not_found_or_empty") });
            }

            string terminalId = RequireDeviceFilter.PairedDevice(http).TerminalId;

            var paymentTenderRequests = req.Tenders.Select(t => new PaymentTenderRequest(
                t.Method,
                (long)Math.Round(t.Amount * 100),
                (long)Math.Round(t.Tendered * 100)
            )).ToList();

            // 1. Tout refus se décide AVANT la moindre écriture (numéro de retrait, pourboire, avoir) : une relance repart d'une commande intacte.
            var tipCents = req.TipAmount > 0 ? Money.FromDecimal(req.TipAmount, "EUR").AmountInCents : order.TipAmount.AmountInCents;
            var dueCents = order.TotalTtc.AmountInCents + tipCents;
            if (!PaymentSettlementRules.AreTendersAcceptable(paymentTenderRequests, order.Status, order.Items.Count > 0, dueCents, await PaymentSettlementRules.PaidCentsAsync(db, order.Id)))
            {
                return Results.BadRequest(new { Message = Texts.T("errors.payment_failed") });
            }

            // Un reçu actif fige la destination (taux de TVA) : refus avant le TPE.
            if (order.Destination != req.Destination && (await PaymentSettlementRules.ActiveReceiptsAsync(db, order.Id)).Count > 0)
            {
                return HospitalityEndpoints.OrderLocked();
            }

            // 2. Meal voucher overpayment and eligibility policy enforcement
            var policy = req.MealVoucherPolicy ?? MealVoucherOverpaymentPolicy.CapAtBalance;
            MealVoucherValidationResult? voucherValidation = null;
            var voucherTender = req.Tenders.FirstOrDefault(t => t.Method == PaymentMethod.MealVoucher);
            if (voucherTender != null)
            {
                voucherValidation = mealVoucherPolicyService.ValidateVoucherTender(order, voucherTender.Amount, voucherTender.FacialValue, policy);
                if (!voucherValidation.IsAllowed)
                {
                    return Results.BadRequest(new { Message = voucherValidation.ErrorMessage });
                }
            }

            // 2 bis. TPE : le montant part au terminal avant la moindre écriture ; refus ou délai = commande intacte, le client relance.
            var card = await cardTerminal.ChargeAsync(paymentTenderRequests, order.Id, http.RequestAborted);
            if (card.Failure is not null) return card.Failure;

            // 3. Assign sequential daily pickup number (#A-01 .. #A-99)
            string pickupNumber = await counterService.GetNextPickupNumberAsync(terminalId);
            var previousTip = order.TipAmount;
            var previousOperatorId = order.OperatorId;
            var previousPickupNumber = order.PickupNumber;
            var previousDestination = order.Destination;
            var previousBuzzer = order.PickupBuzzer;
            var previousScheduledAtUtc = order.PickupScheduledAtUtc;
            order.PickupNumber = pickupNumber;
            order.Destination = req.Destination;
            order.PickupBuzzer = req.PickupBuzzer;
            order.PickupScheduledAtUtc = req.PickupScheduledAtUtc;
            var cashierIdClaim = http.User.FindFirst(ClaimTypes.NameIdentifier)?.Value ?? http.User.FindFirst("sub")?.Value;
            if (order.OperatorId == Guid.Empty && Guid.TryParse(cashierIdClaim, out var cashierId))
            {
                order.OperatorId = cashierId;   // pourboire comptoir attribué à l'opérateur qui encaisse
            }
            if (req.TipAmount > 0)
            {
                order.TipAmount = Money.FromCents(tipCents);
            }
            await db.SaveChangesAsync();

            // 4. Process payment tenders through NF525 checkout service
            CheckoutResult checkoutResult;
            try
            {
                checkoutResult = await checkout.ProcessPaymentTendersAsync(order.Id, terminalId, paymentTenderRequests);
            }
            catch
            {
                // Exception (base occupée, conflit) : le suivi EF peut contenir le reçu non écrit, on repart d'un contexte propre
                // et on restitue pourboire, opérateur, numéro de retrait et mentions de retrait. ponytail: le compteur de retrait reste consommé.
                db.ChangeTracker.Clear();
                var failedOrder = await db.Orders.FirstAsync(o => o.Id == req.OrderId);
                failedOrder.TipAmount = previousTip;
                failedOrder.OperatorId = previousOperatorId;
                failedOrder.PickupNumber = previousPickupNumber;
                failedOrder.Destination = previousDestination;
                failedOrder.PickupBuzzer = previousBuzzer;
                failedOrder.PickupScheduledAtUtc = previousScheduledAtUtc;
                await db.SaveChangesAsync();
                throw;
            }

            if (!checkoutResult.IsSuccess)
            {
                // Échec résiduel (concurrence) : on restitue le pourboire d'origine.
                if (card.Reference is not null) cardTerminal.LogApprovedButNotRecorded(order.Id, card.Reference);
                order.TipAmount = previousTip;
                await db.SaveChangesAsync();
                return Results.BadRequest(new { Message = Texts.T("errors.payment_failed") });
            }

            // 5. Avoir client émis seulement une fois le règlement enregistré
            CustomerCreditVoucherDto? issuedCreditVoucher = null;
            if (voucherValidation is { SurplusAmount: > 0 } && policy == MealVoucherOverpaymentPolicy.CustomerCreditVoucher)
            {
                string voucherCode = "CR-" + Guid.NewGuid().ToString("N")[..8].ToUpperInvariant();
                var creditVoucher = new CustomerCreditVoucher
                {
                    VoucherCode = voucherCode,
                    OriginalOrderId = order.Id,
                    TerminalId = terminalId,
                    Amount = Money.FromDecimal(voucherValidation.SurplusAmount, "EUR"),
                    ExpiresAtUtc = DateTimeOffset.UtcNow.AddDays(90)
                };
                db.CustomerCreditVouchers.Add(creditVoucher);
                await db.SaveChangesAsync();

                issuedCreditVoucher = new CustomerCreditVoucherDto(voucherCode, voucherValidation.SurplusAmount, creditVoucher.ExpiresAtUtc);
            }

            bool hasCash = req.Tenders.Any(t => t.Method == PaymentMethod.Cash);
            bool printPickupVoucher = true; // Systematic takeaway pickup coupon
            bool printFiscalReceipt = req.RequestFiscalReceiptPrint; // Anti-waste AGEC: only if requested

            bool printQueued = checkoutResult.RemainingBalanceCents == 0
                && await printing.QueueCounterSaleAsync(order.Id, terminalId, checkoutResult.ReceiptNumber, printFiscalReceipt, hasCash);

            return Results.Ok(new CounterCheckoutResponse(
                order.Id,
                pickupNumber,
                checkoutResult.TotalPaidCents / 100.0m,
                checkoutResult.ChangeGivenCents / 100.0m,
                checkoutResult.RemainingBalanceCents / 100.0m,
                checkoutResult.ReceiptNumber,
                checkoutResult.FiscalSignature,
                issuedCreditVoucher,
                printPickupVoucher,
                printFiscalReceipt,
                hasCash,
                printQueued
            ));
        }).RequirePairedDevice().AddEndpointFilter<IdempotencyFilter<CounterCheckoutRequest>>();

        // 8. Lookup and Redeem Customer Credit Vouchers
        group.MapGet("/vouchers/{code}", async (string code, AppDbContext db) =>
        {
            var voucher = await db.CustomerCreditVouchers.FirstOrDefaultAsync(v => v.VoucherCode == code);
            if (voucher == null)
            {
                return Results.NotFound(new { Message = "Avoir introuvable." });
            }
            if (voucher.IsRedeemed)
            {
                return Results.BadRequest(new { Message = "Cet avoir a déjà été utilisé." });
            }
            if (voucher.ExpiresAtUtc < DateTimeOffset.UtcNow)
            {
                return Results.BadRequest(new { Message = "Cet avoir est expiré." });
            }
            return Results.Ok(new CustomerCreditVoucherDto(voucher.VoucherCode, voucher.Amount.ToDecimal(), voucher.ExpiresAtUtc));
        });

        group.MapPost("/vouchers/{code}/redeem", async (string code, Guid orderId, AppDbContext db) =>
        {
            var voucher = await db.CustomerCreditVouchers.FirstOrDefaultAsync(v => v.VoucherCode == code);
            if (voucher == null || voucher.IsRedeemed || voucher.ExpiresAtUtc < DateTimeOffset.UtcNow)
            {
                return Results.BadRequest(new { Message = "Avoir invalide ou déjà utilisé." });
            }
            voucher.IsRedeemed = true;
            voucher.RedeemedAtUtc = DateTimeOffset.UtcNow;
            voucher.RedeemedOrderId = orderId;
            await db.SaveChangesAsync();
            return Results.Ok(new { Success = true, Message = "Avoir utilisé avec succès." });
        });
    }
}
