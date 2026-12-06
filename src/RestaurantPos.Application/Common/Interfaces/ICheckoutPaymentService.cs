using System;
using System.Collections.Generic;
using System.Threading;
using System.Threading.Tasks;
using RestaurantPos.Domain.Entities;
using RestaurantPos.Domain.ValueObjects;

namespace RestaurantPos.Application.Common.Interfaces;

public record PaymentTenderRequest(
    PaymentMethod Method,
    long AmountInCents,
    long TenderedInCents);

public record CheckoutResult(
    bool IsSuccess,
    long TotalPaidCents,
    long ChangeGivenCents,
    long RemainingBalanceCents,
    string ReceiptNumber,
    string? FiscalSignature);

public interface ICheckoutPaymentService
{
    Task<CheckoutResult> ProcessPaymentTendersAsync(
        Guid orderId,
        string terminalId,
        IReadOnlyList<PaymentTenderRequest> tenders,
        IReadOnlyList<ReceiptLineSelection>? lines = null,
        CancellationToken cancellationToken = default);

    Task<CheckoutResult> VoidReceiptAsync(
        Guid originalReceiptId,
        string terminalId,
        Guid operatorId,
        bool restock = false,
        CancellationToken cancellationToken = default);

    IReadOnlyList<long> CalculateEqualSplitPartitions(long totalAmountCents, int numberOfGuests);
}
