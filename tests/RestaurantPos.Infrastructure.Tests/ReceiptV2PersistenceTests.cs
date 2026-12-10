using FluentAssertions;
using Microsoft.EntityFrameworkCore;
using RestaurantPos.Application.Common.Interfaces;
using RestaurantPos.Domain.Entities;
using RestaurantPos.Domain.ValueObjects;
using RestaurantPos.Infrastructure.Persistence;
using RestaurantPos.Infrastructure.Services;
using Xunit;

namespace RestaurantPos.Infrastructure.Tests;

/// <summary>Reçus version 2 : lignes figées à l'encaissement, signées et vérifiées.</summary>
public class ReceiptV2PersistenceTests
{
    private const string Terminal = "T01";

    private static AppDbContext Db(bool interceptor = false)
    {
        var options = new DbContextOptionsBuilder<AppDbContext>().UseSqlite(TestDb.Connection(Guid.NewGuid().ToString("N")));
        if (interceptor) options.AddInterceptors(new FiscalImmutabilityInterceptor());
        return new AppDbContext(options.Options);
    }

    private static CheckoutPaymentService Checkout(AppDbContext db) => new(db, new NF525FiscalAuditService(db));

    private static async Task<Order> OrderAsync(AppDbContext db, long tipCents, params long[] linesCents)
    {
        var order = new Order { TableNumber = "T1", TipAmount = Money.FromCents(tipCents) };
        var at = new DateTimeOffset(2026, 12, 5, 12, 0, 0, TimeSpan.Zero);
        foreach (long cents in linesCents)
        {
            order.Items.Add(new OrderItem { ProductName = "Plat", UnitPrice = Money.FromCents(cents), TaxRatePercent = 10m, OrderedAtUtc = at = at.AddSeconds(1) });
        }

        db.Orders.Add(order);
        await db.SaveChangesAsync();
        return order;
    }

    private static async Task<FiscalReceipt> PayAsync(AppDbContext db, Order order, long cents)
    {
        var result = await Checkout(db).ProcessPaymentTendersAsync(order.Id, Terminal, [new PaymentTenderRequest(PaymentMethod.Cash, cents, cents)]);
        result.IsSuccess.Should().BeTrue();
        return await db.FiscalReceipts.Include(r => r.Lines).Include(r => r.Tenders).SingleAsync(r => r.ReceiptNumber == result.ReceiptNumber);
    }

    private static IEnumerable<long> Covered(FiscalReceipt r) => r.Lines.OrderBy(l => l.LineNumber).Select(l => l.CoveredTtcCents);

    private static async Task<ChainBreakDto?> BreakAsync(AppDbContext db, string chain) =>
        (await new FiscalChainVerificationService(db).VerifyAllChainsAsync()).Chains.Single(c => c.Chain == chain).Break;

    [Fact]
    public async Task Pay_WritesVersion4ReceiptWithLines()
    {
        using var db = Db();
        var receipt = await PayAsync(db, await OrderAsync(db, 0, 2400, 600), 1500);
        receipt.HashVersion.Should().Be(4);
        receipt.ContextJson.Should().Contain("\"tableNumber\":\"T1\"");
        Covered(receipt).Should().Equal(1200, 300);
        receipt.SignatureHash.Should().Be(FiscalHashing.ReceiptHash(receipt));
        (await BreakAsync(db, "receipts")).Should().BeNull();
        (await new NF525FiscalAuditService(db).ValidateAuditChainIntegrityAsync(Terminal)).IsChainValid.Should().BeTrue();
    }

    [Fact]
    public async Task Pay_ThenVoid_ThenPay_RestoresCoverage()
    {
        using var db = Db();
        var order = await OrderAsync(db, 0, 1000, 1000, 1000);
        var first = await PayAsync(db, order, 1000);
        await PayAsync(db, order, 500);
        (await Checkout(db).VoidReceiptAsync(first.Id, Terminal, Guid.NewGuid())).IsSuccess.Should().BeTrue();
        await PayAsync(db, order, 2500);

        var voided = await db.FiscalReceipts.Where(r => r.VoidedReceiptId != null).Select(r => r.VoidedReceiptId!.Value).ToListAsync();
        var active = await db.FiscalReceipts.Include(r => r.Lines).Where(r => r.VoidedReceiptId == null && !voided.Contains(r.Id)).ToListAsync();
        active.SelectMany(r => r.Lines).GroupBy(l => l.LineNumber).OrderBy(g => g.Key).Select(g => g.Sum(l => l.CoveredTtcCents)).Should().Equal(1000, 1000, 1000);
        (await BreakAsync(db, "receipts")).Should().BeNull();
    }

    [Fact]
    public async Task Pay_WithTip_LinesExcludeTip()
    {
        using var db = Db();
        var receipt = await PayAsync(db, await OrderAsync(db, 200, 2400, 600), 3200);
        Covered(receipt).Sum().Should().Be(3000);
    }

    [Fact]
    public async Task Void_CopiesLinesNegated()
    {
        using var db = Db();
        var original = await PayAsync(db, await OrderAsync(db, 0, 2400, 600), 1500);
        await Checkout(db).VoidReceiptAsync(original.Id, Terminal, Guid.NewGuid());
        var mirror = await db.FiscalReceipts.Include(r => r.Lines).SingleAsync(r => r.VoidedReceiptId == original.Id);
        mirror.HashVersion.Should().Be(4);
        mirror.ContextJson.Should().Be(original.ContextJson);
        mirror.Lines.OrderBy(l => l.LineNumber).Select(l => (l.Quantity, l.LineTtcCents, l.LineHtCents, l.CoveredTtcCents, l.CoveredHtCents))
            .Should().Equal((-1, -2400L, -2182L, -1200L, -1091L), (-1, -600L, -545L, -300L, -273L));
        mirror.Lines.Select(l => l.Id).Should().NotIntersectWith(original.Lines.Select(l => l.Id));
        (await BreakAsync(db, "receipts")).Should().BeNull();
    }

    [Fact]
    public async Task Checkout_IssuesV4WithTheLineAmount()
    {
        using var db = Db();
        var order = new Order { TableNumber = "T1" };
        order.Items.Add(new OrderItem { ProductName = "Café", UnitPrice = Money.FromCents(250), Quantity = 3, TaxRatePercent = 10m, DiscountAmountCents = 200 });
        db.Orders.Add(order);
        await db.SaveChangesAsync();

        var receipt = await PayAsync(db, order, 550);
        receipt.HashVersion.Should().Be(4);
        receipt.Lines.Single().Should().Match<FiscalReceiptLine>(l => l.DiscountAmountCents == 200 && l.LineTtcCents == 550);

        (await Checkout(db).VoidReceiptAsync(receipt.Id, Terminal, Guid.NewGuid())).IsSuccess.Should().BeTrue();
        var mirror = await db.FiscalReceipts.Include(r => r.Lines).SingleAsync(r => r.VoidedReceiptId == receipt.Id);
        mirror.HashVersion.Should().Be(4);
        mirror.Lines.Single().Should().Match<FiscalReceiptLine>(l => l.DiscountAmountCents == 200 && l.LineTtcCents == -550);
        (await BreakAsync(db, "receipts")).Should().BeNull();
    }

    private static async Task<FiscalReceipt> AddVersion1Async(AppDbContext db, Order order, long sequence, string previous)
    {
        var receipt = new FiscalReceipt
        {
            TerminalId = Terminal, ReceiptNumber = $"{Terminal}-{sequence:D6}", OrderId = order.Id, SequenceNumber = sequence,
            TotalTtcAmount = Money.FromCents(500), TotalHtAmount = Money.FromCents(455), TaxBreakdownJson = "{\"10\":45}", PreviousSignatureHash = previous,
        };
        receipt.Tenders.Add(new PaymentTender { Method = PaymentMethod.Cash, Amount = Money.FromCents(500), Tendered = Money.FromCents(500) });
        receipt.SignatureHash = FiscalHashing.ReceiptHash(receipt);
        db.FiscalReceipts.Add(receipt);
        await db.SaveChangesAsync();
        return receipt;
    }

    [Fact]
    public async Task Pay_OrderWithVersion1Receipt_Succeeds()
    {
        using var db = Db();
        var order = await OrderAsync(db, 0, 2400, 600);
        await AddVersion1Async(db, order, 1, NF525FiscalAuditService.GenesisHash);
        var receipt = await PayAsync(db, order, 2500);
        Covered(receipt).Sum().Should().Be(2500);
        (await BreakAsync(db, "receipts")).Should().BeNull();
    }

    [Fact]
    public async Task Verify_Version1AfterVersion2_Breaks()
    {
        using var db = Db();
        var order = await OrderAsync(db, 0, 2400);
        var first = await PayAsync(db, order, 1000);
        await AddVersion1Async(db, order, 2, first.SignatureHash);
        (await BreakAsync(db, "receipts"))!.Kind.Should().Be("version_downgrade");
        (await new NF525FiscalAuditService(db).ValidateAuditChainIntegrityAsync(Terminal)).IsChainValid.Should().BeFalse();
    }

    [Theory]
    [InlineData("line")]
    [InlineData("tender")]
    [InlineData("ht")]
    [InlineData("number")]
    [InlineData("context")]
    public async Task Verify_Tampered_Breaks(string field)
    {
        using var db = Db();
        var receipt = await PayAsync(db, await OrderAsync(db, 0, 2400, 600), 1500);
        switch (field)
        {
            case "line": receipt.Lines[0].Label = "Autre"; break;
            case "tender": receipt.Tenders[0].Method = PaymentMethod.CreditCard; break;
            case "ht": receipt.TotalHtAmount = Money.FromCents(1); break;
            case "number": receipt.ReceiptNumber += "-X"; break;
            default: receipt.ContextJson = "{}"; break;
        }

        TestDb.DropAppendOnlyTriggers(db);
        await db.SaveChangesAsync();
        (await BreakAsync(db, "receipts"))!.Kind.Should().Be("signature_mismatch");
    }

    [Theory]
    [InlineData("perpetual")]
    [InlineData("tenders")]
    [InlineData("fiscalYear")]
    public async Task Verify_TamperedClosure_Breaks(string field)
    {
        using var db = Db();
        await PayAsync(db, await OrderAsync(db, 0, 2400), 2400);
        await new NF525FiscalAuditService(db).ExecuteDailyZClosureAsync(Terminal, Guid.NewGuid(), "Gérant");
        var closure = await db.DailyFiscalClosures.SingleAsync();
        closure.HashVersion.Should().Be(3);
        (await BreakAsync(db, "z_closures")).Should().BeNull();
        if (field == "perpetual") closure.PerpetualGrandTotalCents = 1; else if (field == "fiscalYear") closure.FiscalYearTotalCents = 1; else closure.TenderTotalsJson = "{}";
        TestDb.DropAppendOnlyTriggers(db);
        await db.SaveChangesAsync();
        (await BreakAsync(db, "z_closures"))!.Kind.Should().Be("signature_mismatch");
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task Interceptor_RejectsLineUpdateAndDelete(bool delete)
    {
        using var db = Db(interceptor: true);
        var receipt = await PayAsync(db, await OrderAsync(db, 0, 2400), 2400);
        if (delete) db.Remove(receipt.Lines[0]); else receipt.Lines[0].Label = "Autre";
        var save = () => db.SaveChangesAsync();
        await save.Should().ThrowAsync<InvalidOperationException>().WithMessage("*immutable*");
    }
}
