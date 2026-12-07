using System.Globalization;
using System.Text.Json;
using FluentAssertions;
using RestaurantPos.Domain.Entities;
using RestaurantPos.Domain.Enums;
using RestaurantPos.Domain.ValueObjects;
using RestaurantPos.Infrastructure.Services;
using Xunit;

namespace RestaurantPos.Infrastructure.Tests;

/// <summary>
/// Paiement par article (sélection de lignes et signature version 3) partagé avec l'iPad. Régénérer avec
/// <c>WRITE_LINESEL_FIXTURE=1 dotnet test tests/RestaurantPos.Infrastructure.Tests --filter LineSelectionReferenceFixtureTests</c>,
/// puis rejouer les tests PosKit.
/// </summary>
public class LineSelectionReferenceFixtureTests
{
    private static readonly JsonSerializerOptions Options = new() { WriteIndented = true, PropertyNamingPolicy = JsonNamingPolicy.CamelCase };

    private sealed record Line(string Name, long UnitPriceCents, string TaxRate, int Quantity = 1, bool IsComp = false, long DiscountAmountCents = 0);

    /// <summary>Un paiement : une sélection d'articles (indices de lignes) ou, si <c>Selection</c> est nul, un montant libre réparti sur les restes.</summary>
    private sealed record Step(Choice[]? Selection = null, long Amount = 0);

    private sealed record Choice(int Item, int Quantity, int SharedBy);

    private sealed record Scenario(string Name, Line[] Lines, Step[] Steps, DiscountType? Discount = null, string DiscountValue = "0");

    private static readonly Line Bottle24 = new("Bordeaux", 2400, "20");
    private static readonly Line Salad = new("Salade", 1100, "10");

    private static readonly Scenario[] Scenarios =
    [
        new("bottle24_shared_3_2_1", [Bottle24, Salad], [new([new(0, 1, 3)]), new([new(0, 1, 2)]), new([new(0, 1, 1)])]),
        new("bottle10_shared_3_2_1", [new("Bordeaux", 1000, "20")], [new([new(0, 1, 3)]), new([new(0, 1, 2)]), new([new(0, 1, 1)])]),
        new("two_rates_discount_mixed",
            [new("Plat", 1500, "10", Quantity: 2), new("Vin", 2400, "20")],
            [new([new(1, 1, 3)]), new([new(0, 1, 1)]), new(Amount: 1000), new([new(1, 1, 2), new(0, 1, 1)]), new([new(1, 1, 1)])],
            DiscountType.Percentage, "10"),
        new("quantity_two_of_three_then_capped", [new("Entrecôte", 1000, "10", Quantity: 3)], [new(Amount: 2500), new([new(0, 2, 1)])]),
        new("exhausted_line", [Bottle24, Salad], [new([new(0, 1, 1)]), new([new(0, 1, 3)])]),
        new("comp_line_refused", [Bottle24, new("Offert", 500, "10", IsComp: true)], [new([new(1, 1, 1)])]),
        new("invalid_selections", [Bottle24],
            [new([new(0, 1, 13)]), new([new(0, 1, 0)]), new([new(0, 2, 1)]), new([new(0, 1, 1), new(0, 1, 1)]), new([new(5, 1, 1)]), new([])]),
        new("sharedBy_12", [new("Magnum", 9999, "20")], [new([new(0, 1, 12)])]),
        new("line_amount_discount", [new("Café", 250, "10", Quantity: 3, DiscountAmountCents: 200)], [new([new(0, 1, 1)]), new([new(0, 2, 1)])]), // 184 puis 366
    ];

    private static decimal Number(string text) => decimal.Parse(text, CultureInfo.InvariantCulture);

    private static string Text(decimal value) => value.ToString(CultureInfo.InvariantCulture);

    private static object FrozenLine(ReceiptLineDraft l) => new
    {
        l.LineNumber, orderItemId = l.OrderItemId.ToString(), l.Label, l.Details, l.Quantity, l.UnitPriceCents,
        discountPercent = Text(l.DiscountPercent), l.DiscountAmountCents, l.IsComp, taxRatePercent = Text(l.TaxRatePercent),
        l.LineTtcCents, l.LineHtCents, l.CoveredTtcCents, l.CoveredHtCents, l.PaidQuantity, l.SharedBy,
    };

    private static object Describe(Scenario s)
    {
        var order = new Order { TableNumber = "T1", Destination = OrderDestination.EatIn, GlobalDiscountType = s.Discount, GlobalDiscountValue = Number(s.DiscountValue) };
        for (int i = 0; i < s.Lines.Length; i++)
        {
            var l = s.Lines[i];
            order.Items.Add(new OrderItem
            {
                Id = Guid.Parse($"00000000-0000-0000-0000-{i + 1:D12}"), ProductName = l.Name, Quantity = l.Quantity,
                UnitPrice = Money.FromCents(l.UnitPriceCents), TaxRatePercent = Number(l.TaxRate), IsComp = l.IsComp, DiscountAmountCents = l.DiscountAmountCents,
                OrderedAtUtc = new DateTimeOffset(2026, 12, 6, 12, 0, i, TimeSpan.Zero),
            });
        }

        var covered = new Dictionary<Guid, long>();
        long paidSoFar = 0;
        var steps = new List<object>();
        foreach (var step in s.Steps)
        {
            var selection = step.Selection?.Select(c => new ReceiptLineSelection(order.Items[Math.Min(c.Item, order.Items.Count - 1)].Id, c.Quantity, c.SharedBy)).ToList();
            if (step.Selection is not null && step.Selection.Any(c => c.Item >= order.Items.Count))
            {
                selection![step.Selection.ToList().FindIndex(c => c.Item >= order.Items.Count)] = new ReceiptLineSelection(Guid.Parse("00000000-0000-0000-0000-0000000000ff"), 1, 1);
            }

            string? error = null;
            ReceiptTax? tax = null;
            SelectionQuote? quote = null;
            long amount = 0;
            try
            {
                if (selection is not null)
                {
                    quote = ReceiptTaxCalculator.QuoteSelection(order, selection, covered);
                    amount = quote.TotalCents;
                    tax = ReceiptTaxCalculator.Compute(order, amount, covered, selection);
                }
                else
                {
                    amount = Math.Min(step.Amount, order.CalculateTotalTtc().AmountInCents - paidSoFar);
                    tax = ReceiptTaxCalculator.Compute(order, amount, covered);
                }
            }
            catch (LineSelectionException ex)
            {
                error = ex.Code;
            }

            if (tax is not null)
            {
                paidSoFar += tax.TtcCents;
                foreach (var line in tax.Lines)
                {
                    covered[line.OrderItemId] = covered.GetValueOrDefault(line.OrderItemId) + line.CoveredTtcCents;
                }
            }

            steps.Add(new
            {
                selection = step.Selection?.Select(c => new { item = c.Item, quantity = c.Quantity, sharedBy = c.SharedBy }).ToList(),
                amountCents = step.Selection is null ? amount : (long?)null,
                error,
                quoteTotalCents = quote?.TotalCents,
                amountByItem = quote?.AmountByItem.Select(kv => new { orderItemId = kv.Key.ToString(), cents = kv.Value }).OrderBy(a => a.orderItemId, StringComparer.Ordinal).ToList(),
                receipt = tax is null ? null : new
                {
                    totalTtcCents = tax.TtcCents, totalHtCents = tax.HtCents, taxBreakdownJson = ReceiptTaxCalculator.ToJson(tax.VatByRate),
                    htBreakdownJson = ReceiptTaxCalculator.ToJson(tax.HtByRate), lines = tax.Lines.Select(FrozenLine).ToList(),
                },
            });
        }

        return new
        {
            name = s.Name,
            globalDiscountType = (int?)s.Discount,
            globalDiscountValue = s.DiscountValue,
            lines = s.Lines.Select((l, i) => new { id = order.Items[i].Id.ToString(), name = l.Name, l.UnitPriceCents, l.Quantity, taxRatePercent = l.TaxRate, l.IsComp, l.DiscountAmountCents }).ToList(),
            steps,
        };
    }

    /// <summary>
    /// Reçu version 3 ou 4 : libellés avec <c>|</c>, <c>:</c>, accents, arabe, 12 convives, avoir (quantité payée négative), remise en montant
    /// (positive sur l'avoir, ignorée par la version 3).
    /// </summary>
    private static object Signature(int version)
    {
        var at = new DateTimeOffset(2026, 12, 6, 12, 30, 45, 120, TimeSpan.Zero);
        var context = new ReceiptContext("Terrasse|2", 1, "Zoë", "Chez L'été SARL", "1 rue A:B\n75001 Paris", "123 456 789 00012", "FR12345678900", "1.0.0", "");
        var receipt = new FiscalReceipt
        {
            TerminalId = "T01", ReceiptNumber = "T01-000009", OrderId = Guid.Parse("11111111-2222-3333-4444-55555555abcd"), SequenceNumber = 9,
            TotalTtcAmount = Money.FromCents(-833), TotalHtAmount = Money.FromCents(-694), TaxBreakdownJson = "{\"20\":-139}", HtBreakdownJson = "{\"20\":-694}",
            VoidedReceiptId = Guid.Parse("99999999-8888-7777-6666-55555555abcd"), PreviousSignatureHash = NF525FiscalAuditService.GenesisHash,
            CreatedAtUtc = at, HashVersion = version, ContextJson = context.ToJson(),
        };
        receipt.Tenders.Add(new PaymentTender { Method = PaymentMethod.Cash, Amount = Money.FromCents(-833), Tendered = Money.FromCents(-1000), ChangeGiven = Money.FromCents(-167) });
        var labels = new[] { "A:B|C", "Crème brûlée\nsans sucre", "قهوة 🍕" };
        for (int i = labels.Length - 1; i >= 0; i--)
        {
            receipt.Lines.Add(new FiscalReceiptLine
            {
                LineNumber = i + 1, OrderItemId = Guid.Parse($"aaaaaaaa-0000-0000-0000-{i + 1:D12}"), Label = labels[i], Details = i == 1 ? "é, ب" : "",
                Quantity = i == 0 ? -1 : -(i + 1), UnitPriceCents = 9999, DiscountPercent = i == 2 ? 12.50m : 0m, IsComp = false, TaxRatePercent = i == 2 ? 5.50m : 20.0m,
                LineTtcCents = -9999, LineHtCents = -8333, CoveredTtcCents = i == 0 ? -833 : 0, CoveredHtCents = i == 0 ? -694 : 0,
                PaidQuantity = i == 0 ? -1 : 0, SharedBy = i == 0 ? 12 : 1, DiscountAmountCents = i == 1 ? 200 : 0,
            });
        }

        return new
        {
            previousHash = receipt.PreviousSignatureHash, terminalId = receipt.TerminalId, sequence = receipt.SequenceNumber,
            receiptNumber = receipt.ReceiptNumber, orderId = receipt.OrderId.ToString(), voidedReceiptId = receipt.VoidedReceiptId.ToString(),
            ttcCents = -833, htCents = -694, timestamp = at.ToString("O", CultureInfo.InvariantCulture),
            taxBreakdownJson = receipt.TaxBreakdownJson, htBreakdownJson = receipt.HtBreakdownJson, contextJson = receipt.ContextJson,
            tenders = receipt.Tenders.Select(t => new { method = (int)t.Method, amountCents = t.Amount.AmountInCents, tenderedCents = t.Tendered.AmountInCents, changeCents = t.ChangeGiven.AmountInCents }).ToList(),
            lines = receipt.Lines.Select(l => new
            {
                l.LineNumber, orderItemId = l.OrderItemId.ToString(), l.Label, l.Details, l.Quantity, l.UnitPriceCents,
                discountPercent = Text(l.DiscountPercent), l.DiscountAmountCents, l.IsComp, taxRatePercent = Text(l.TaxRatePercent),
                l.LineTtcCents, l.LineHtCents, l.CoveredTtcCents, l.CoveredHtCents, l.PaidQuantity, l.SharedBy,
            }).ToList(),
            hashVersion = version,
            canonical = version >= 4 ? FiscalHashing.ReceiptCanonicalV4(receipt) : FiscalHashing.ReceiptCanonicalV3(receipt),
            hash = FiscalHashing.ReceiptHash(receipt),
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

        string path = Path.Combine(dir!.FullName, "ios", "Packages", "PosKit", "Tests", "PosKitTests", "Fixtures", "line_selection_reference.json");
        string actual = JsonSerializer.Serialize(new { scenarios = Scenarios.Select(Describe).ToList(), signature = Signature(3), signatureV4 = Signature(4) }, Options).ReplaceLineEndings("\n") + "\n";
        if (Environment.GetEnvironmentVariable("WRITE_LINESEL_FIXTURE") == "1")
        {
            await File.WriteAllTextAsync(path, actual);
        }

        (await File.ReadAllTextAsync(path)).ReplaceLineEndings("\n").Should().Be(actual, "régénérer avec WRITE_LINESEL_FIXTURE=1");
    }
}
