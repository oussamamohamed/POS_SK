using FluentAssertions;
using RestaurantPos.Domain.Entities;
using RestaurantPos.Domain.Enums;
using RestaurantPos.Domain.ValueObjects;
using Xunit;

namespace RestaurantPos.Domain.Tests;

public class ReceiptTaxCalculatorTests
{
    private static Order TwoRates(OrderDestination destination = OrderDestination.EatIn)
    {
        var order = new Order { TableNumber = "T1", Destination = destination };
        order.Items.Add(new OrderItem { ProductName = "A", Quantity = 1, UnitPrice = Money.FromCents(1000), TaxRatePercent = 10m });
        order.Items.Add(new OrderItem { ProductName = "B", Quantity = 1, UnitPrice = Money.FromCents(2000), TaxRatePercent = 20m });
        return order;
    }

    [Fact]
    public void FullPayment_IsTheOrderBreakdown()
    {
        var tax = ReceiptTaxCalculator.Compute(TwoRates(), 3000);
        tax.TtcCents.Should().Be(3000);
        tax.HtCents.Should().Be(2576);
        tax.VatByRate.Select(v => (v.Key, v.Value)).Should().Equal((10m, 91L), (20m, 333L));
    }

    [Fact]
    public void PartialPayment_SpreadsTheAmountOnTheRates_AndStaysExact()
    {
        var tax = ReceiptTaxCalculator.Compute(TwoRates(), 1000); // parts exactes 333,33 / 666,67 -> 333 / 667
        tax.TtcCents.Should().Be(1000);
        (tax.TtcCents - tax.HtCents).Should().Be(tax.VatByRate.Sum(v => v.Value));
        tax.VatByRate.Should().OnlyContain(v => v.Value >= 0);
    }

    [Fact]
    public void ThePaidAmountIsClampedToTheOrderTotal_AndToZero()
    {
        ReceiptTaxCalculator.Compute(TwoRates(), 99_999).TtcCents.Should().Be(3000);
        ReceiptTaxCalculator.Compute(TwoRates(), -10).TtcCents.Should().Be(0);
    }

    [Fact]
    public void ZeroTotalOrder_GivesZeroVatPerRate()
    {
        var order = new Order { TableNumber = "T1" };
        order.Items.Add(new OrderItem { ProductName = "A", Quantity = 1, UnitPrice = Money.FromCents(500), TaxRatePercent = 10m, IsComp = true });
        var tax = ReceiptTaxCalculator.Compute(order, 0);
        tax.TtcCents.Should().Be(0);
        tax.HtCents.Should().Be(0);
        tax.VatByRate.Select(v => (v.Key, v.Value)).Should().Equal((10m, 0L));
    }

    [Fact]
    public void TakeawayReceipt_IsDeclaredAtTheReducedRate()
    {
        var order = new Order { TableNumber = "Comptoir", Destination = OrderDestination.Takeaway };
        order.Items.Add(new OrderItem { ProductName = "A", Quantity = 1, UnitPrice = Money.FromCents(1000), TaxRatePercent = 10m, TaxRateTakeawayPercent = 5.5m });
        var tax = ReceiptTaxCalculator.Compute(order, 1000);
        tax.VatByRate.Select(v => (v.Key, v.Value)).Should().Equal((5.5m, 52L));
        tax.HtCents.Should().Be(948);
    }

    [Fact]
    public void HtByRate_SumsToTheReceiptHt_OnFullAndPartialReceipts()
    {
        var full = ReceiptTaxCalculator.Compute(TwoRates(), 3000);
        full.HtByRate.Select(h => (h.Key, h.Value)).Should().Equal((10m, 909L), (20m, 1667L));
        full.HtByRate.Sum(h => h.Value).Should().Be(full.HtCents);

        var partial = ReceiptTaxCalculator.Compute(TwoRates(), 1000);
        partial.HtByRate.Select(h => h.Key).Should().Equal(partial.VatByRate.Select(v => v.Key));
        partial.HtByRate.Sum(h => h.Value).Should().Be(partial.HtCents);
    }

    [Fact]
    public void HtBreakdownJson_UsesTheSameKeysAndOrderAsTheVatJson()
    {
        var tax = ReceiptTaxCalculator.Compute(TwoRates(), 3000);
        ReceiptTaxCalculator.ToJson(tax.HtByRate).Should().Be("{\"10\":909,\"20\":1667}");
        ReceiptTaxCalculator.ToJson(tax.VatByRate).Should().Be("{\"10\":91,\"20\":333}");
        ReceiptTaxCalculator.Negate("{\"10\":909,\"20\":1667}").Should().Be("{\"10\":-909,\"20\":-1667}");
    }

    private static Order Lines(params (long Cents, decimal Rate, bool Comp)[] lines)
    {
        var order = new Order { TableNumber = "T1", Destination = OrderDestination.EatIn };
        var at = new DateTimeOffset(2026, 12, 5, 12, 0, 0, TimeSpan.Zero);
        foreach (var (cents, rate, comp) in lines)
        {
            at = at.AddSeconds(1);
            order.Items.Add(new OrderItem { ProductName = "L", UnitPrice = Money.FromCents(cents), TaxRatePercent = rate, IsComp = comp, OrderedAtUtc = at });
        }

        return order;
    }

    [Fact]
    public void Partial_CoversEachLineProRata()
    {
        var tax = ReceiptTaxCalculator.Compute(Lines((2400, 10m, false), (600, 10m, false)), 1500);
        tax.Lines.Select(l => l.CoveredTtcCents).Should().Equal(1200, 300);
        tax.Lines.Select(l => l.CoveredHtCents).Should().Equal(1091, 273);
        tax.Lines.Select(l => (l.LineNumber, l.LineTtcCents, l.LineHtCents)).Should().Equal((1, 2400L, 2182L), (2, 600L, 545L));
        (tax.TtcCents, tax.HtCents).Should().Be((1500L, 1364L));
    }

    [Fact]
    public void ThreeEqualParts_CoverEveryLineExactly()
    {
        var order = Lines((2400, 10m, false), (600, 10m, false));
        var covered = new Dictionary<Guid, long>();
        for (int i = 0; i < 3; i++)
        {
            var tax = ReceiptTaxCalculator.Compute(order, 1000, covered);
            tax.Lines.Select(l => l.CoveredTtcCents).Should().Equal(800, 200);
            foreach (var line in tax.Lines) covered[line.OrderItemId] = covered.GetValueOrDefault(line.OrderItemId) + line.CoveredTtcCents;
        }

        order.Items.Select(i => covered[i.Id]).Should().Equal(2400, 600);
    }

    [Fact]
    public void TwoRates_GlobalDiscount_Partial()
    {
        var order = Lines((2000, 10m, false), (1000, 5.5m, false));
        order.GlobalDiscountType = DiscountType.Percentage;
        order.GlobalDiscountValue = 10m;
        var tax = ReceiptTaxCalculator.Compute(order, 1000);
        tax.Lines.Select(l => l.LineTtcCents).Should().Equal(1800, 900);
        tax.Lines.Select(l => l.CoveredTtcCents).Should().Equal(667, 333);
        tax.HtCents.Should().Be(922);
        tax.VatByRate.Select(v => v.Key).Should().Equal(5.5m, 10m);
    }

    [Fact]
    public void CompLine_IsListedWithZero()
    {
        var tax = ReceiptTaxCalculator.Compute(Lines((1000, 10m, false), (500, 20m, true)), 1000);
        tax.Lines.Should().HaveCount(2);
        (tax.Lines[1].IsComp, tax.Lines[1].LineTtcCents, tax.Lines[1].CoveredTtcCents, tax.Lines[1].UnitPriceCents).Should().Be((true, 0L, 0L, 500L));
        tax.VatByRate.Select(v => (v.Key, v.Value)).Should().Equal((10m, 91L), (20m, 0L));
    }

    [Fact]
    public void ReceiptAmountIsAlwaysCoveredByLines_EvenWhenPriorCoverageExceedsWhatRemains()
    {
        var order = Lines((1000, 10m, false));
        var tax = ReceiptTaxCalculator.Compute(order, 600, new Dictionary<Guid, long> { [order.Items[0].Id] = 900 });
        tax.TtcCents.Should().Be(600);
        tax.Lines.Sum(l => l.CoveredTtcCents).Should().Be(600);
    }
}
