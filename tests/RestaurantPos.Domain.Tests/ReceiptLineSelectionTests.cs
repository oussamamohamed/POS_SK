using FluentAssertions;
using RestaurantPos.Domain.Entities;
using RestaurantPos.Domain.Enums;
using RestaurantPos.Domain.ValueObjects;
using Xunit;

namespace RestaurantPos.Domain.Tests;

public class ReceiptLineSelectionTests
{
    private static readonly int[] Shares = [3, 2, 1];

    private static OrderItem Item(string name, int quantity, long unitCents, decimal rate, bool comp = false) =>
        new() { ProductName = name, Quantity = quantity, UnitPrice = Money.FromCents(unitCents), TaxRatePercent = rate, IsComp = comp };

    private static Order OrderOf(params OrderItem[] items)
    {
        var order = new Order { TableNumber = "T1", Destination = OrderDestination.EatIn };
        var start = DateTimeOffset.UtcNow;
        for (int i = 0; i < items.Length; i++)
        {
            items[i].OrderedAtUtc = start.AddTicks(i);
            order.Items.Add(items[i]);
        }

        return order;
    }

    /// <summary>Un paiement par article : devis, puis reçu ; la part couverte s'ajoute au cumul des reçus actifs.</summary>
    private static ReceiptTax Pay(Order order, Dictionary<Guid, long> covered, params ReceiptLineSelection[] selection)
    {
        var quote = ReceiptTaxCalculator.QuoteSelection(order, selection, covered);
        var tax = ReceiptTaxCalculator.Compute(order, quote.TotalCents, covered, selection);
        foreach (var line in tax.Lines)
        {
            covered[line.OrderItemId] = covered.GetValueOrDefault(line.OrderItemId) + line.CoveredTtcCents;
        }

        return tax;
    }

    [Fact]
    public void Bottle24_SharedBy3_Then2_Then1_PaysEightEachTime()
    {
        var bottle = Item("Bordeaux", 1, 2400, 20m);
        var order = OrderOf(bottle);
        var covered = new Dictionary<Guid, long>();
        foreach (int sharedBy in Shares)
        {
            Pay(order, covered, new ReceiptLineSelection(bottle.Id, 1, sharedBy)).TtcCents.Should().Be(800);
        }

        covered[bottle.Id].Should().Be(2400);
    }

    [Fact]
    public void Bottle10_SharedBy3_SplitsToTheCent()
    {
        var bottle = Item("Bordeaux", 1, 1000, 20m);
        var order = OrderOf(bottle);
        var covered = new Dictionary<Guid, long>();
        var amounts = Shares.Select(n => Pay(order, covered, new ReceiptLineSelection(bottle.Id, 1, n)).TtcCents).ToList();
        amounts.Should().Equal(334, 333, 333);
        amounts.Sum().Should().Be(1000);
    }

    [Fact]
    public void QuantityTwoOfThree_PaysTwoThirdsOfTheNet()
    {
        var steak = Item("Entrecôte", 3, 1000, 10m);
        var order = OrderOf(steak);
        Pay(order, [], new ReceiptLineSelection(steak.Id, 2, 1)).TtcCents.Should().Be(2000);
    }

    [Fact]
    public void AmountIsCappedToTheLineRemainder()
    {
        var steak = Item("Entrecôte", 3, 1000, 10m);
        var order = OrderOf(steak);
        var covered = new Dictionary<Guid, long> { [steak.Id] = 2500 };
        Pay(order, covered, new ReceiptLineSelection(steak.Id, 2, 1)).TtcCents.Should().Be(500);
    }

    [Fact]
    public void ExhaustedLine_ThrowsLineExhausted()
    {
        var bottle = Item("Bordeaux", 1, 2400, 20m);
        var order = OrderOf(bottle);
        var act = () => ReceiptTaxCalculator.QuoteSelection(order, [new ReceiptLineSelection(bottle.Id, 1, 1)], new Dictionary<Guid, long> { [bottle.Id] = 2400 });
        act.Should().Throw<LineSelectionException>().Which.Code.Should().Be("line_exhausted");
    }

    [Fact]
    public void CompLine_ThrowsInvalidSelection()
    {
        var gift = Item("Offert", 1, 500, 10m, comp: true);
        var order = OrderOf(Item("Plat", 1, 1000, 10m), gift);
        var act = () => ReceiptTaxCalculator.QuoteSelection(order, [new ReceiptLineSelection(gift.Id, 1, 1)], null);
        act.Should().Throw<LineSelectionException>().Which.Code.Should().Be("invalid_selection");
    }

    [Theory]
    [InlineData(13, 1)]
    [InlineData(0, 1)]
    [InlineData(1, 0)]
    [InlineData(1, 2)]
    public void OutOfRangeSharedByOrQuantity_ThrowsInvalidSelection(int sharedBy, int quantity)
    {
        var bottle = Item("Bordeaux", 1, 2400, 20m);
        var order = OrderOf(bottle);
        var act = () => ReceiptTaxCalculator.QuoteSelection(order, [new ReceiptLineSelection(bottle.Id, quantity, sharedBy)], null);
        act.Should().Throw<LineSelectionException>().Which.Code.Should().Be("invalid_selection");
    }

    [Fact]
    public void EmptyOrRepeatedSelection_ThrowsInvalidSelection()
    {
        var bottle = Item("Bordeaux", 2, 1200, 20m);
        var order = OrderOf(bottle);
        var empty = () => ReceiptTaxCalculator.QuoteSelection(order, [], null);
        empty.Should().Throw<LineSelectionException>().Which.Code.Should().Be("invalid_selection");
        var twice = () => ReceiptTaxCalculator.QuoteSelection(order, [new(bottle.Id, 1, 1), new(bottle.Id, 1, 1)], null);
        twice.Should().Throw<LineSelectionException>().Which.Code.Should().Be("invalid_selection");
    }

    [Fact]
    public void TwoRatesWithOrderDiscount_SumOfReceiptsEqualsOrderTotalAndTtcPerRate()
    {
        var food = Item("Plat", 2, 1500, 10m);
        var wine = Item("Vin", 1, 2400, 20m);
        var order = OrderOf(food, wine);
        order.GlobalDiscountType = DiscountType.Percentage;
        order.GlobalDiscountValue = 10m;
        long total = order.CalculateTotalTtc().AmountInCents;
        var covered = new Dictionary<Guid, long>();
        var receipts = new List<ReceiptTax>
        {
            Pay(order, covered, new ReceiptLineSelection(wine.Id, 1, 3)),
            Pay(order, covered, new ReceiptLineSelection(food.Id, 1, 1)),
            Pay(order, covered, new ReceiptLineSelection(wine.Id, 1, 2), new ReceiptLineSelection(food.Id, 1, 1)),
        };
        receipts.Add(Pay(order, covered, new ReceiptLineSelection(wine.Id, 1, 1)));

        receipts.Sum(r => r.TtcCents).Should().Be(total);
        var expected = order.CalculateTaxBreakdown().ToDictionary(b => b.TaxRatePercent, b => b.TaxableBaseCents + b.TaxAmountCents);
        var perRate = receipts.SelectMany(r => r.Lines).GroupBy(l => l.TaxRatePercent).ToDictionary(g => g.Key, g => g.Sum(l => l.CoveredTtcCents));
        perRate.Should().BeEquivalentTo(expected);
    }

    [Fact]
    public void Compute_WithSelection_CoveredEqualsQuoteAndTotalsAreTheSum()
    {
        var bottle = Item("Bordeaux", 1, 2400, 20m);
        var salad = Item("Salade", 1, 1100, 10m);
        var order = OrderOf(bottle, salad);
        var tax = Pay(order, [], new ReceiptLineSelection(bottle.Id, 1, 3));
        tax.TtcCents.Should().Be(800);
        tax.Lines.Sum(l => l.CoveredTtcCents).Should().Be(800);
        tax.Lines.Sum(l => l.CoveredHtCents).Should().Be(tax.HtCents);
        var line = tax.Lines.Single(l => l.OrderItemId == bottle.Id);
        (line.CoveredTtcCents, line.PaidQuantity, line.SharedBy).Should().Be((800L, 1, 3));
        var other = tax.Lines.Single(l => l.OrderItemId == salad.Id);
        (other.CoveredTtcCents, other.PaidQuantity, other.SharedBy).Should().Be((0L, 0, 1));
    }

    [Fact]
    public void Compute_WithSelection_ThrowsAmountMismatch()
    {
        var bottle = Item("Bordeaux", 1, 2400, 20m);
        var order = OrderOf(bottle);
        var act = () => ReceiptTaxCalculator.Compute(order, 700, null, [new ReceiptLineSelection(bottle.Id, 1, 3)]);
        act.Should().Throw<LineSelectionException>().Which.Code.Should().Be("amount_mismatch");
    }
}
