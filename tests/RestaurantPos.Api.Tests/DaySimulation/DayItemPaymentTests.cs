using System.Text.Json;
using FluentAssertions;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;
using RestaurantPos.Domain.Entities;
using RestaurantPos.Infrastructure.Persistence;
using RestaurantPos.Infrastructure.Services;
using Xunit;

namespace RestaurantPos.Api.Tests.DaySimulation;

/// <summary>Paiements par article de la journée simulée (<c>p0</c> à <c>p6</c>) : reçus version 3, parts par ligne et signatures recalculées.</summary>
public class DayItemPaymentTests(DayFixture day) : IClassFixture<DayFixture>
{
    private async Task<List<FiscalReceipt>> ByItemReceiptsAsync()
    {
        using var scope = day.Factory.Services.CreateScope();
        var db = scope.ServiceProvider.GetRequiredService<AppDbContext>();
        var receipts = await db.FiscalReceipts.AsNoTracking().Include(r => r.Tenders).Include(r => r.Lines).AsSplitQuery().ToListAsync();
        return receipts.Where(r => r.VoidedReceiptId is null && r.Lines.Any(l => l.PaidQuantity > 0)).ToList();
    }

    [Fact]
    public async Task EveryItemPaymentOrder_SumsOfReceiptsEqualTheOrder_AndTtcPerRateEqualsTheBreakdown()
    {
        var orders = day.Scenario.Operations.Where(o => o.ItemPayments is { Count: > 0 }).ToList();
        orders.Select(o => o.Ref).Should().Equal("p0", "p1", "p2", "p3", "p4", "p5", "p6");
        var receipts = await ByItemReceiptsAsync();
        receipts.Should().HaveCount(orders.Sum(o => o.ItemPayments!.Count), "un reçu par paiement par article");
        foreach (var r in receipts)
        {
            string because = r.ReceiptNumber;
            r.Lines.Sum(l => l.CoveredTtcCents).Should().Be(r.TotalTtcAmount.AmountInCents, because);
            var vat = JsonSerializer.Deserialize<Dictionary<string, long>>(r.TaxBreakdownJson)!;
            var ht = JsonSerializer.Deserialize<Dictionary<string, long>>(r.HtBreakdownJson!)!;
            foreach (var (rate, cents) in r.Lines.GroupBy(l => l.TaxRatePercent.ToString("0.##", System.Globalization.CultureInfo.InvariantCulture))
                         .ToDictionary(g => g.Key, g => g.Sum(l => l.CoveredTtcCents)).Where(kv => kv.Value != 0))
            {
                (vat[rate] + ht[rate]).Should().Be(cents, $"{because} : TTC du taux {rate} = HT + TVA du reçu");
            }
        }
    }

    [Fact]
    public async Task ItemPaymentReceipts_AreVersion4_WithPaidQuantityAndSharedBy_AndRecomputeSignatures()
    {
        var receipts = await ByItemReceiptsAsync();
        foreach (var r in receipts)
        {
            r.HashVersion.Should().Be(4, r.ReceiptNumber);
            FiscalHashing.ReceiptHash(r).Should().Be(r.SignatureHash, r.ReceiptNumber);
            r.Lines.Where(l => l.PaidQuantity > 0).Should().OnlyContain(l => l.SharedBy >= 1 && l.SharedBy <= 12 && l.PaidQuantity <= l.Quantity);
        }

        // p0 : la bouteille payée à trois, puis à deux, puis seule
        var bottle = receipts.SelectMany(r => r.Lines).Where(l => l.PaidQuantity > 0 && l.Label == "Bouteille").OrderBy(l => l.Id).ToList();
        bottle.Select(l => (l.CoveredTtcCents, l.SharedBy)).Should().BeEquivalentTo(new[] { (1067L, 3), (1067L, 2), (1066L, 1) });
    }

    [Fact]
    public async Task TamperingWithPaidQuantityOrSharedBy_BreaksTheReceiptSignature()
    {
        var receipts = await ByItemReceiptsAsync();
        var receipt = receipts.First();
        FiscalHashing.ReceiptHash(receipt).Should().Be(receipt.SignatureHash);
        var line = receipt.Lines.First(l => l.PaidQuantity > 0);
        (int paid, int shared) = (line.PaidQuantity, line.SharedBy);

        line.PaidQuantity = paid + 1;
        FiscalHashing.ReceiptHash(receipt).Should().NotBe(receipt.SignatureHash, "PaidQuantity est signée");
        line.PaidQuantity = paid;
        line.SharedBy = shared == 12 ? 11 : shared + 1;
        FiscalHashing.ReceiptHash(receipt).Should().NotBe(receipt.SignatureHash, "SharedBy est signé");
        line.SharedBy = shared;
        FiscalHashing.ReceiptHash(receipt).Should().Be(receipt.SignatureHash);
    }

    [Fact]
    public void P6_ARefusedSecondPaymentOnASettledLine_ThenAnAddedItemPaidByItem()
    {
        var p6 = day.Scenario.Operations.Single(o => o.Ref == "p6");
        day.Run.LockAttempts.Should().ContainSingle(a => a.Ref == "p6" && a.Action == "exhausted" && a.Status == 409 && a.Code == "line_exhausted");
        DayLedgerOracle.LinesAfter(p6, "paid").Select(l => l.Name).Should().Equal("Entrecôte", "Eau", "Café");
    }
}
