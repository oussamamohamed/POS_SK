using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using Microsoft.EntityFrameworkCore;
using RestaurantPos.Application.Common.Interfaces;
using RestaurantPos.Domain.Common;
using RestaurantPos.Domain.Entities;
using RestaurantPos.Domain.ValueObjects;
using RestaurantPos.Infrastructure.Payments;
using RestaurantPos.Infrastructure.Persistence;

namespace RestaurantPos.Infrastructure.Services;

public class CheckoutPaymentService : ICheckoutPaymentService
{
    private readonly AppDbContext _dbContext;
    private readonly INF525FiscalAuditService _fiscalService;
    private readonly IFiscalJournal _fiscalJournal;
    private readonly ICardTerminal? _cardTerminal;

    public CheckoutPaymentService(
        AppDbContext dbContext,
        INF525FiscalAuditService fiscalService,
        IFiscalJournal? fiscalJournal = null,
        ICardTerminal? cardTerminal = null)
    {
        _cardTerminal = cardTerminal;
        _dbContext = dbContext;
        _fiscalService = fiscalService;
        _fiscalJournal = fiscalJournal ?? new FiscalJournalService(dbContext);
    }

    private Task<TransactionJournalEntry> JournalReceiptAsync(FiscalReceipt receipt, Guid? operatorId, CancellationToken ct) =>
        _fiscalJournal.AppendAsync(
            JournalEventTypes.ReceiptIssued,
            new { ReceiptId = receipt.Id, receipt.ReceiptNumber, receipt.TerminalId, receipt.SequenceNumber, receipt.SignatureHash },
            terminalId: receipt.TerminalId,
            operatorId: operatorId,
            cancellationToken: ct);

    public IReadOnlyList<long> CalculateEqualSplitPartitions(long totalAmountCents, int numberOfGuests)
    {
        if (numberOfGuests <= 1) return [totalAmountCents];

        long basePart = totalAmountCents / numberOfGuests;
        long remainder = totalAmountCents % numberOfGuests;

        var parts = new List<long>(numberOfGuests);
        for (int i = 0; i < numberOfGuests; i++)
        {
            long amount = basePart + (i < remainder ? 1 : 0);
            parts.Add(amount);
        }

        return parts;
    }

    public async Task<CheckoutResult> ProcessPaymentTendersAsync(
        Guid orderId,
        string terminalId,
        IReadOnlyList<PaymentTenderRequest> tenders,
        IReadOnlyList<ReceiptLineSelection>? lines = null,
        CancellationToken cancellationToken = default)
    {
        // SERIALIZABLE ensures no two concurrent checkouts can claim the same NF525 sequence number.
        return await _dbContext.ExecuteInTransactionAsync(
            async ct =>
            {
                var order = await _dbContext.Orders
                    .Include(o => o.Items)
                    .FirstOrDefaultAsync(o => o.Id == orderId, ct)
                    .ConfigureAwait(false);

                if (order is null)
                {
                    return new CheckoutResult(false, 0, 0, 0, string.Empty, null);
                }

                // Account for prior non-void payments already settled for this order (e.g. split bill)
                var voidedReceiptIds = await _dbContext.FiscalReceipts
                    .Where(r => r.OrderId == order.Id && r.VoidedReceiptId != null)
                    .Select(r => r.VoidedReceiptId!.Value)
                    .ToListAsync(ct)
                    .ConfigureAwait(false);

                var priorReceipts = await _dbContext.FiscalReceipts
                    .Include(r => r.Tenders)
                    .Include(r => r.Lines)
                    .Where(r => r.OrderId == order.Id && r.VoidedReceiptId == null && !voidedReceiptIds.Contains(r.Id))
                    .ToListAsync(ct)
                    .ConfigureAwait(false);

                long previousPaidCents = priorReceipts
                    .SelectMany(r => r.Tenders)
                    .Sum(t => t.Amount.AmountInCents);

                long totalDueCents = order.TotalTtc.AmountInCents + order.TipAmount.AmountInCents;
                long totalPaidCents = tenders.Sum(t => t.AmountInCents);
                long totalTenderedCents = tenders.Sum(t => t.TenderedInCents);

                long remainingBeforeThisPaymentCents = Math.Max(0, totalDueCents - previousPaidCents);

                // Refus (rien n'est écrit) : commande réglée/annulée, règlement ≤ 0, surpaiement (le dû inclut le pourboire ;
                // le rendu monnaie passe par Tendered, jamais par Amount), ou liste vide hors commande à total nul.
                if (!PaymentSettlementRules.AreTendersAcceptable(tenders, order.Status, order.Items.Count > 0, totalDueCents, previousPaidCents))
                {
                    return new CheckoutResult(false, 0, 0, 0, string.Empty, null);
                }
                long changeGivenCents = tenders
                    .Where(t => t.Method == PaymentMethod.Cash)
                    .Sum(t => Math.Max(0, t.TenderedInCents - t.AmountInCents));
                long remainingBalanceCents = Math.Max(0, totalDueCents - (previousPaidCents + totalPaidCents));

                // Fetch last receipt for terminal to chain cryptographic signature (inside transaction lock)
                var lastReceipt = await _dbContext.FiscalReceipts
                    .Where(r => r.TerminalId == terminalId)
                    .OrderByDescending(r => r.SequenceNumber)
                    .FirstOrDefaultAsync(ct)
                    .ConfigureAwait(false);

                long nextSequence = (lastReceipt?.SequenceNumber ?? 0) + 1;
                string receiptNumber = $"{terminalId}-{nextSequence:D6}";
                string prevHash = lastReceipt?.SignatureHash ?? NF525FiscalAuditService.GenesisHash;

                // Montant fiscal de ce paiement : jamais le pourboire. Avec pourboire, la part fiscale est bornée
                // au TTC restant après les reçus antérieurs (hors avoirs) ; sans pourboire, le montant payé.
                long orderTtcCents = order.TotalTtc.AmountInCents;
                bool hasTip = order.TipAmount.AmountInCents > 0;
                long priorFiscalTtcCents = priorReceipts
                    .Where(r => r.VoidedReceiptId == null)
                    .Sum(r => r.TotalTtcAmount.AmountInCents);
                long fiscalPaidCents = hasTip
                    ? Math.Min(totalPaidCents, Math.Max(0, orderTtcCents - priorFiscalTtcCents))
                    : totalPaidCents;

                // Une seule source de calcul : la ventilation de la commande (taux effectif, remise), répartie sur le reçu.
                var coveredByItem = priorReceipts.SelectMany(r => r.Lines).GroupBy(l => l.OrderItemId)
                    .ToDictionary(g => g.Key, g => g.Sum(l => l.CoveredTtcCents));
                var receiptTax = ReceiptTaxCalculator.Compute(order, fiscalPaidCents, coveredByItem, lines);
                string taxJson = ReceiptTaxCalculator.ToJson(receiptTax.VatByRate);
                long receiptTtcCents = receiptTax.TtcCents;
                long receiptHtCents = receiptTax.HtCents;

                var now = DateTimeOffset.UtcNow;
                var context = await ReceiptContextBuilder.BuildAsync(_dbContext, order, ct).ConfigureAwait(false);
                // BOFiP § 150 : le paiement par carte du simulateur est fictif, le reçu (signé) doit le dire.
                if (_cardTerminal is SimulatorCardTerminal && tenders.Any(t => t.Method == PaymentMethod.CreditCard))
                {
                    context = context with { Simulation = true };
                }

                var fiscalReceipt = new FiscalReceipt
                {
                    Id = UuidV7.NewGuid(),
                    TerminalId = terminalId,
                    ReceiptNumber = receiptNumber,
                    OrderId = order.Id,
                    SequenceNumber = nextSequence,
                    TotalTtcAmount = Money.FromCents(receiptTtcCents),
                    TotalHtAmount = Money.FromCents(receiptHtCents),
                    TaxBreakdownJson = taxJson,
                    HtBreakdownJson = ReceiptTaxCalculator.ToJson(receiptTax.HtByRate),
                    PreviousSignatureHash = prevHash,
                    CreatedAtUtc = now,
                    HashVersion = 4,
                    ContextJson = context.ToJson()
                };
                fiscalReceipt.Lines.AddRange(receiptTax.Lines.Select(l => new FiscalReceiptLine
                {
                    ReceiptId = fiscalReceipt.Id, LineNumber = l.LineNumber, OrderItemId = l.OrderItemId, Label = l.Label, Details = l.Details,
                    Quantity = l.Quantity, UnitPriceCents = l.UnitPriceCents, DiscountPercent = l.DiscountPercent,
                    DiscountAmountCents = l.DiscountAmountCents, IsComp = l.IsComp,
                    TaxRatePercent = l.TaxRatePercent, LineTtcCents = l.LineTtcCents, LineHtCents = l.LineHtCents,
                    CoveredTtcCents = l.CoveredTtcCents, CoveredHtCents = l.CoveredHtCents, PaidQuantity = l.PaidQuantity, SharedBy = l.SharedBy
                }));

                foreach (var tenderReq in tenders)
                {
                    long change = (tenderReq.Method == PaymentMethod.Cash)
                        ? Math.Max(0, tenderReq.TenderedInCents - tenderReq.AmountInCents)
                        : 0;

                    fiscalReceipt.Tenders.Add(new PaymentTender
                    {
                        FiscalReceiptId = fiscalReceipt.Id,
                        Method = tenderReq.Method,
                        Amount = Money.FromCents(tenderReq.AmountInCents),
                        Tendered = Money.FromCents(tenderReq.TenderedInCents),
                        ChangeGiven = Money.FromCents(change)
                    });
                }

                string sigHash = FiscalHashing.ReceiptHash(fiscalReceipt);
                fiscalReceipt.SignatureHash = sigHash;
                _dbContext.FiscalReceipts.Add(fiscalReceipt);

                if (remainingBalanceCents == 0)
                {
                    order.Status = OrderStatus.Paid;
                    // Consommation du stock dans la même transaction ; jamais bloquante pour la vente, hors de toute chaîne fiscale.
                    await StockConsumption.RecordSaleAsync(_dbContext, order, null, ct).ConfigureAwait(false);

                    var table = await _dbContext.DiningTables
                        .FindAsync([order.TableNumber], ct)
                        .ConfigureAwait(false);

                    if (table is null && !string.IsNullOrWhiteSpace(order.TableNumber))
                    {
                        var norm = order.TableNumber.Trim();
                        table = await _dbContext.DiningTables
                            .FirstOrDefaultAsync(t => t.TableNumber == norm, ct)
                            .ConfigureAwait(false);
                    }

                    // Une commande rouverte dont la table a été reprise entre-temps ne libère pas la table de l'autre client.
                    if (table is not null && (table.ActiveOrderId is null || table.ActiveOrderId == order.Id))
                    {
                        table.Status = TableStatus.Free;
                        table.ActiveOrderId = null;
                        table.CoversCount = 0;
                        table.AssignedWaiterId = null;
                        table.AssignedWaiterName = null;
                        table.OpenedAtUtc = null;
                        await ReservationService.CompleteSeatedAsync(_dbContext, table.TableNumber, DateTimeOffset.UtcNow, ct).ConfigureAwait(false);
                    }
                }

                await _dbContext.SaveChangesAsync(ct).ConfigureAwait(false);
                await JournalReceiptAsync(fiscalReceipt, null, ct).ConfigureAwait(false);

                return new CheckoutResult(
                    IsSuccess: true,
                    TotalPaidCents: totalPaidCents,
                    ChangeGivenCents: changeGivenCents,
                    RemainingBalanceCents: remainingBalanceCents,
                    ReceiptNumber: receiptNumber,
                    FiscalSignature: sigHash
                );
            },
            System.Data.IsolationLevel.Serializable,
            cancellationToken).ConfigureAwait(false);
    }

    public async Task<CheckoutResult> VoidReceiptAsync(
        Guid originalReceiptId,
        string terminalId,
        Guid operatorId,
        bool restock = false,
        CancellationToken cancellationToken = default)
    {
        return await _dbContext.ExecuteInTransactionAsync(
            async ct =>
            {
                var original = await _dbContext.FiscalReceipts
                    .Include(r => r.Tenders)
                    .Include(r => r.Lines)
                    .FirstOrDefaultAsync(r => r.Id == originalReceiptId, ct)
                    .ConfigureAwait(false);

                if (original is null || original.TerminalId != terminalId || original.VoidedReceiptId != null || original.Tenders.Any(t => t.Method == PaymentMethod.RoomCharge))
                {
                    return new CheckoutResult(false, 0, 0, 0, string.Empty, null);
                }

                var alreadyVoided = await _dbContext.FiscalReceipts
                    .AnyAsync(r => r.VoidedReceiptId == original.Id, ct)
                    .ConfigureAwait(false);

                if (alreadyVoided)
                {
                    return new CheckoutResult(false, 0, 0, 0, string.Empty, null);
                }

                // Create a corrective receipt
                var lastReceipt = await _dbContext.FiscalReceipts
                    .Where(r => r.TerminalId == terminalId)
                    .OrderByDescending(r => r.SequenceNumber)
                    .FirstOrDefaultAsync(ct)
                    .ConfigureAwait(false);

                long nextSequence = (lastReceipt?.SequenceNumber ?? 0) + 1;
                string receiptNumber = $"{terminalId}-VOID-{nextSequence:D6}";
                string prevHash = lastReceipt?.SignatureHash ?? NF525FiscalAuditService.GenesisHash;

                // Invert VAT values for the void receipt
                var originalVat = string.IsNullOrWhiteSpace(original.TaxBreakdownJson) || original.TaxBreakdownJson == "{}"
                    ? new Dictionary<string, long>()
                    : JsonSerializer.Deserialize<Dictionary<string, long>>(original.TaxBreakdownJson) ?? new Dictionary<string, long>();

                var voidVat = new Dictionary<string, long>();
                foreach (var kvp in originalVat)
                {
                    voidVat[kvp.Key] = -kvp.Value;
                }
                string taxJson = JsonSerializer.Serialize(voidVat);

                var now = DateTimeOffset.UtcNow;
                var order = await _dbContext.Orders.Include(o => o.Items).FirstOrDefaultAsync(o => o.Id == original.OrderId, ct).ConfigureAwait(false);
                // En-tête figé de la vente d'origine ; un original en version 1 n'en a pas.
                string? contextJson = original.ContextJson
                    ?? (order is null ? null : (await ReceiptContextBuilder.BuildAsync(_dbContext, order, ct).ConfigureAwait(false)).ToJson());

                var voidReceipt = new FiscalReceipt
                {
                    Id = UuidV7.NewGuid(),
                    TerminalId = terminalId,
                    ReceiptNumber = receiptNumber,
                    OrderId = original.OrderId,
                    SequenceNumber = nextSequence,
                    TotalTtcAmount = Money.FromCents(-original.TotalTtcAmount.AmountInCents),
                    TotalHtAmount = Money.FromCents(-original.TotalHtAmount.AmountInCents),
                    TaxBreakdownJson = taxJson,
                    HtBreakdownJson = original.HtBreakdownJson is null ? null : ReceiptTaxCalculator.Negate(original.HtBreakdownJson),
                    PreviousSignatureHash = prevHash,
                    CreatedAtUtc = now,
                    VoidedReceiptId = original.Id,
                    HashVersion = 4,
                    ContextJson = contextJson
                };
                voidReceipt.Lines.AddRange(original.Lines.Select(l => new FiscalReceiptLine
                {
                    ReceiptId = voidReceipt.Id, LineNumber = l.LineNumber, OrderItemId = l.OrderItemId, Label = l.Label, Details = l.Details,
                    Quantity = -l.Quantity, UnitPriceCents = l.UnitPriceCents, DiscountPercent = l.DiscountPercent,
                    DiscountAmountCents = l.DiscountAmountCents, IsComp = l.IsComp,
                    TaxRatePercent = l.TaxRatePercent, LineTtcCents = -l.LineTtcCents, LineHtCents = -l.LineHtCents,
                    CoveredTtcCents = -l.CoveredTtcCents, CoveredHtCents = -l.CoveredHtCents, PaidQuantity = -l.PaidQuantity, SharedBy = l.SharedBy
                }));

                foreach (var tender in original.Tenders)
                {
                    voidReceipt.Tenders.Add(new PaymentTender
                    {
                        FiscalReceiptId = voidReceipt.Id,
                        Method = tender.Method,
                        Amount = Money.FromCents(-tender.Amount.AmountInCents),
                        Tendered = Money.FromCents(-tender.Tendered.AmountInCents),
                        ChangeGiven = Money.FromCents(-tender.ChangeGiven.AmountInCents)
                    });
                }

                string sigHash = FiscalHashing.ReceiptHash(voidReceipt);
                voidReceipt.SignatureHash = sigHash;
                _dbContext.FiscalReceipts.Add(voidReceipt);

                if (order is not null)
                {
                    // Retirer la part de pourboire portée par le reçu annulé (excédent de règlement au-delà du TTC fiscal du reçu).
                    long receiptTipCents = Math.Max(0, original.Tenders.Sum(t => t.Amount.AmountInCents) - original.TotalTtcAmount.AmountInCents);
                    if (receiptTipCents > 0)
                    {
                        order.TipAmount = Money.FromCents(Math.Max(0, order.TipAmount.AmountInCents - receiptTipCents));
                    }

                    // Un reçu partiel (part d'une note partagée) ne ferme pas la commande : elle redevient réglable.
                    order.Status = original.TotalTtcAmount.AmountInCents == order.CalculateTotalTtc().AmountInCents
                        ? OrderStatus.Cancelled
                        : OrderStatus.BillRequested;
                    if (order.Status == OrderStatus.BillRequested)
                    {
                        // Réouverte : la commande retrouve sa table si elle est libre (déjà reprise par une autre commande : elle reste sans table).
                        var table = await _dbContext.DiningTables.FindAsync([order.TableNumber], ct).ConfigureAwait(false);
                        if (table is { ActiveOrderId: null })
                        {
                            table.ActiveOrderId = order.Id;
                            table.Status = TableStatus.Occupied;
                            table.OpenedAtUtc ??= DateTimeOffset.UtcNow;
                            table.UpdatedAtUtc = DateTimeOffset.UtcNow;
                        }
                    }
                    // Le stock n'est restitué que sur annulation complète de la commande (jamais sur une part de note partagée, qui rouvre la commande).
                    if (restock && order.Status == OrderStatus.Cancelled) await StockConsumption.RestoreSaleAsync(_dbContext, order.Id, operatorId, ct).ConfigureAwait(false);
                }

                await _dbContext.SaveChangesAsync(ct).ConfigureAwait(false);

                await JournalReceiptAsync(voidReceipt, operatorId, ct).ConfigureAwait(false);
                await _fiscalJournal.AppendAsync(
                    JournalEventTypes.ReceiptVoided,
                    new
                    {
                        OriginalReceiptId = original.Id,
                        OriginalReceiptNumber = original.ReceiptNumber,
                        VoidReceiptId = voidReceipt.Id,
                        VoidReceiptNumber = voidReceipt.ReceiptNumber,
                        TotalTtcCents = original.TotalTtcAmount.AmountInCents
                    },
                    terminalId: terminalId,
                    operatorId: operatorId,
                    cancellationToken: ct
                ).ConfigureAwait(false);

                return new CheckoutResult(
                    IsSuccess: true,
                    TotalPaidCents: -original.TotalTtcAmount.AmountInCents,
                    ChangeGivenCents: 0,
                    RemainingBalanceCents: 0,
                    ReceiptNumber: receiptNumber,
                    FiscalSignature: sigHash
                );
            },
            System.Data.IsolationLevel.Serializable,
            cancellationToken).ConfigureAwait(false);
    }
}

