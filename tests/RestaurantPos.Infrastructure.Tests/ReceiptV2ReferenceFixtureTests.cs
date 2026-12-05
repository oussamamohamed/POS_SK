using System.Globalization;
using System.Text.Json;
using FluentAssertions;
using RestaurantPos.Domain.Entities;
using RestaurantPos.Domain.Enums;
using RestaurantPos.Domain.ValueObjects;
using Xunit;

namespace RestaurantPos.Infrastructure.Tests;

/// <summary>
/// Reçus version 2 (lignes figées) partagés avec l'iPad. Régénérer avec
/// <c>WRITE_RECEIPT_V2_FIXTURE=1 dotnet test tests/RestaurantPos.Infrastructure.Tests --filter ReceiptV2ReferenceFixtureTests</c>,
/// puis rejouer les tests PosKit.
/// </summary>
public class ReceiptV2ReferenceFixtureTests
{
    private static readonly JsonSerializerOptions Options = new() { WriteIndented = true, PropertyNamingPolicy = JsonNamingPolicy.CamelCase };

    private sealed record Line(string Name, long UnitPriceCents, string TaxRate, int Quantity = 1, long ModifiersExtraCents = 0,
        string DiscountPercent = "0", bool IsComp = false, string? TakeawayRate = null, string[]? Modifiers = null);

    private sealed record Scenario(string Name, Line[] Lines, long[] Payments, OrderDestination Destination = OrderDestination.EatIn,
        DiscountType? Discount = null, string DiscountValue = "0");

    private static readonly Scenario[] Scenarios =
    [
        new("partial_pro_rata", [new("Plat", 2400, "10"), new("Dessert", 600, "10")], [1500]),
        new("three_equal_parts", [new("Plat", 2400, "10"), new("Dessert", 600, "10")], [1000, 1000, 1000]),
        new("two_rates_global_discount", [new("Plat", 2000, "10"), new("Eau", 1000, "5.5")], [1000, 1700],
            Discount: DiscountType.Percentage, DiscountValue: "10"),
        new("comp_line", [new("Plat", 1000, "10"), new("Offert", 500, "20", IsComp: true)], [1000]),
        new("three_unequal_payments",
            [new("Crème | brûlée : été", 790, "10.0", Quantity: 3, ModifiersExtraCents: 50, Modifiers: ["Sans sucre", "قهوة"]),
             new("Vin", 1250, "20", DiscountPercent: "15"), new("Pain", 333, "10", TakeawayRate: "5.5")],
            [1, 1234, 99999], Destination: OrderDestination.Takeaway),
    ];

    private static decimal Number(string text) => decimal.Parse(text, CultureInfo.InvariantCulture);

    private static string Text(decimal value) => value.ToString(CultureInfo.InvariantCulture);

    private static object Describe(Scenario s)
    {
        var order = new Order
        {
            TableNumber = "T1", Destination = s.Destination, GlobalDiscountType = s.Discount, GlobalDiscountValue = Number(s.DiscountValue),
        };
        for (int i = 0; i < s.Lines.Length; i++)
        {
            var l = s.Lines[i];
            order.Items.Add(new OrderItem
            {
                Id = Guid.Parse($"00000000-0000-0000-0000-{i + 1:D12}"),
                ProductName = l.Name,
                Quantity = l.Quantity,
                UnitPrice = Money.FromCents(l.UnitPriceCents),
                ModifiersPriceExtra = Money.FromCents(l.ModifiersExtraCents),
                SelectedModifiers = [.. l.Modifiers ?? []],
                TaxRatePercent = Number(l.TaxRate),
                TaxRateTakeawayPercent = l.TakeawayRate is null ? null : Number(l.TakeawayRate),
                DiscountPercent = Number(l.DiscountPercent),
                IsComp = l.IsComp,
                OrderedAtUtc = new DateTimeOffset(2026, 12, 5, 12, 0, i, TimeSpan.Zero),
            });
        }

        var covered = new Dictionary<Guid, long>();
        long paidSoFar = 0;
        var receipts = new List<object>();
        foreach (long payment in s.Payments)
        {
            long amount = Math.Min(payment, order.CalculateTotalTtc().AmountInCents - paidSoFar);
            var tax = ReceiptTaxCalculator.Compute(order, amount, covered);
            paidSoFar += tax.TtcCents;
            foreach (var line in tax.Lines)
            {
                covered[line.OrderItemId] = covered.GetValueOrDefault(line.OrderItemId) + line.CoveredTtcCents;
            }

            receipts.Add(new
            {
                paidCents = amount,
                totalTtcCents = tax.TtcCents,
                totalHtCents = tax.HtCents,
                taxBreakdownJson = ReceiptTaxCalculator.ToJson(tax.VatByRate),
                htBreakdownJson = ReceiptTaxCalculator.ToJson(tax.HtByRate),
                lines = tax.Lines.Select(l => new
                {
                    l.LineNumber, orderItemId = l.OrderItemId.ToString(), l.Label, l.Details, l.Quantity, l.UnitPriceCents,
                    discountPercent = Text(l.DiscountPercent), l.IsComp, taxRatePercent = Text(l.TaxRatePercent),
                    l.LineTtcCents, l.LineHtCents, l.CoveredTtcCents, l.CoveredHtCents,
                }).ToList(),
            });
        }

        return new
        {
            name = s.Name,
            destination = (int)s.Destination,
            globalDiscountType = (int?)s.Discount,
            globalDiscountValue = s.DiscountValue,
            lines = s.Lines.Select((l, i) => new
            {
                id = order.Items[i].Id.ToString(), name = l.Name, l.UnitPriceCents, l.Quantity, taxRatePercent = l.TaxRate,
                takeawayRatePercent = l.TakeawayRate, l.DiscountPercent, l.IsComp, l.ModifiersExtraCents, modifiers = l.Modifiers ?? [],
            }).ToList(),
            receipts,
        };
    }

    [Fact]
    public async Task FixtureMatchesTheCurrentBackend()
    {
        var dir = new DirectoryInfo(AppContext.BaseDirectory);
        while (dir is not null && !File.Exists(Path.Combine(dir.FullName, "RestaurantPos.slnx")))
        {
            dir = dir.Parent;
        }

        string path = Path.Combine(dir!.FullName, "ios", "Packages", "PosKit", "Tests", "PosKitTests", "Fixtures", "receipt_v2_reference.json");
        string actual = JsonSerializer.Serialize(new { scenarios = Scenarios.Select(Describe).ToList() }, Options).ReplaceLineEndings("\n") + "\n";
        if (Environment.GetEnvironmentVariable("WRITE_RECEIPT_V2_FIXTURE") == "1")
        {
            await File.WriteAllTextAsync(path, actual);
        }

        (await File.ReadAllTextAsync(path)).ReplaceLineEndings("\n").Should().Be(actual, "régénérer avec WRITE_RECEIPT_V2_FIXTURE=1");
    }
}
