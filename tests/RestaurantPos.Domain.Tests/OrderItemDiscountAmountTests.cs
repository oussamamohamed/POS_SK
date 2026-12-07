using FluentAssertions;
using RestaurantPos.Domain.Entities;
using RestaurantPos.Domain.ValueObjects;
using Xunit;

namespace RestaurantPos.Domain.Tests;

public class OrderItemDiscountAmountTests
{
    private static OrderItem Item(long unitCents, int qty, long amount = 0, bool comp = false) => new()
    {
        ProductName = "Produit",
        Quantity = qty,
        UnitPrice = Money.FromCents(unitCents),
        DiscountAmountCents = amount,
        IsComp = comp,
    };

    [Fact]
    public void AmountDiscount_SubtractsFromTheWholeLine() // 3 × 2,50 − 2,00 = 5,50
        => Item(250, 3, amount: 200).CalculateTotalTtc().AmountInCents.Should().Be(550);

    [Fact]
    public void AmountDiscount_IsCappedAtTheLineTotal() // 1 × 5,00 − 8,00 = 0
        => Item(500, 1, amount: 800).CalculateTotalTtc().AmountInCents.Should().Be(0);

    [Fact]
    public void AmountDiscount_IsRecappedWhenQuantityDrops()
    {
        var item = Item(250, 3, amount: 200);
        item.Quantity = 1; // 2,50 − 2,00 = 0,50, montant stocké inchangé
        item.CalculateTotalTtc().AmountInCents.Should().Be(50);
        item.DiscountAmountCents.Should().Be(200);
    }

    [Fact]
    public void CompWins()
        => Item(500, 1, amount: 200, comp: true).CalculateTotalTtc().AmountInCents.Should().Be(0);

    [Fact]
    public void OrderDiscounts_CountsTheRealAmountSaved() // 5,00 − 8,00 : remises = 500, pas 800
    {
        var order = new Order { TableNumber = "T1" };
        order.Items.Add(Item(500, 1, amount: 800));
        OrderDiscounts.Of(order).DiscountsCents.Should().Be(500);
    }
}
