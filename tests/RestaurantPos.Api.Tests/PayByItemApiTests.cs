using System.Net;
using System.Net.Http.Headers;
using System.Net.Http.Json;
using System.Text.Json;
using FluentAssertions;
using Microsoft.AspNetCore.Mvc.Testing;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;
using RestaurantPos.Api.Endpoints;
using RestaurantPos.Application.Common.Interfaces;
using RestaurantPos.Application.DTOs;
using RestaurantPos.Domain.Entities;
using RestaurantPos.Domain.Enums;
using RestaurantPos.Domain.ValueObjects;
using RestaurantPos.Infrastructure.Persistence;

namespace RestaurantPos.Api.Tests;

/// <summary>Paiement par article : montant recalculé par le serveur, reçu à lignes choisies, devis sans écriture.</summary>
public class PayByItemApiTests : IDisposable
{
    private sealed record Seeded(Guid OrderId, string Table, Guid Bottle, Guid Steak, Guid Salad);

    private readonly PosApiApplicationFactory _factory = new();
    private readonly HttpClient _client;
    private PairedDevice _device = null!;

    public PayByItemApiTests()
    {
        _client = _factory.CreateClient();
        _client.DefaultRequestHeaders.AcceptLanguage.ParseAdd("fr");
    }

    public void Dispose()
    {
        _client.Dispose();
        _factory.Dispose();
        GC.SuppressFinalize(this);
    }

    private async Task StartAsync()
    {
        var login = await _client.PostAsJsonAsync("/api/auth/login", new PinLoginRequest("9999"));
        var result = await login.Content.ReadFromJsonAsync<LoginResultDto>();
        _client.DefaultRequestHeaders.Authorization = new AuthenticationHeaderValue("Bearer", result!.Token);
        _device = await DeviceTestHelper.PairAsync(_factory, _client);
    }

    /// <summary>Bordeaux 24,00 (20 %, hors titre-restaurant), 2 entrecôtes à 13,00 (10 %), salade 11,00 (10 %) : 61,00 €.</summary>
    private async Task<Seeded> SeedAsync(string table)
    {
        using var scope = _factory.Services.CreateScope();
        var db = scope.ServiceProvider.GetRequiredService<AppDbContext>();
        var order = new Order { TableNumber = table, Status = OrderStatus.Open, Destination = OrderDestination.EatIn };
        var start = DateTimeOffset.UtcNow;
        OrderItem Item(string name, int qty, long cents, decimal rate, bool voucher, int tick) => new()
        {
            OrderId = order.Id, ProductId = Guid.NewGuid(), ProductName = name, Quantity = qty, UnitPrice = Money.FromCents(cents),
            TaxRatePercent = rate, IsFoodVoucherEligible = voucher, OrderedAtUtc = start.AddTicks(tick),
        };
        var bottle = Item("Bordeaux", 1, 2400, 20m, false, 0);
        var steak = Item("Entrecôte", 2, 1300, 10m, true, 1);
        var salad = Item("Salade", 1, 1100, 10m, true, 2);
        order.Items.AddRange([bottle, steak, salad]);
        db.Orders.Add(order);
        db.DiningTables.Add(new DiningTable { TableNumber = table, ActiveOrderId = order.Id, Status = TableStatus.Occupied, CoversCount = 3 });
        await db.SaveChangesAsync();
        return new Seeded(order.Id, table, bottle.Id, steak.Id, salad.Id);
    }

    private static List<LineSelectionRequest> Pick(Guid item, int quantity = 1, int sharedBy = 1) => [new(item, quantity, sharedBy)];

    private Task<HttpResponseMessage> PayAsync(Seeded s, decimal amount, List<LineSelectionRequest>? lines, PaymentMethod method = PaymentMethod.Cash, decimal tip = 0m, bool print = false) =>
        _client.PostAsJsonAsync("/api/checkout/pay",
            new PaymentSettlementRequest(s.OrderId, s.Table, Guid.NewGuid(), [new TenderItemRequest(method, amount, amount, 0m)], null, print, tip, lines));

    private async Task<List<FiscalReceipt>> ReceiptsAsync(Guid orderId)
    {
        using var scope = _factory.Services.CreateScope();
        var db = scope.ServiceProvider.GetRequiredService<AppDbContext>();
        return await db.FiscalReceipts.AsNoTracking().Include(r => r.Lines).Where(r => r.OrderId == orderId).OrderBy(r => r.SequenceNumber).ToListAsync();
    }

    private static async Task ShouldFailAsync(HttpResponseMessage response, HttpStatusCode status, string code)
    {
        response.StatusCode.Should().Be(status);
        var body = await response.Content.ReadFromJsonAsync<JsonElement>();
        body.GetProperty("code").GetString().Should().Be(code);
        body.GetProperty("message").GetString().Should().NotBeNullOrWhiteSpace();
    }

    [Fact]
    public async Task PayByItem_BottleSharedByThree_IssuesReceiptWithPaidQuantityAndSharedBy()
    {
        await StartAsync();
        var s = await SeedAsync("PI1");
        (await PayAsync(s, 8m, Pick(s.Bottle, 1, 3))).StatusCode.Should().Be(HttpStatusCode.OK);

        var receipt = (await ReceiptsAsync(s.OrderId)).Single();
        receipt.TotalTtcAmount.AmountInCents.Should().Be(800);
        receipt.HashVersion.Should().Be(3);
        var bottle = receipt.Lines.Single(l => l.OrderItemId == s.Bottle);
        (bottle.CoveredTtcCents, bottle.PaidQuantity, bottle.SharedBy).Should().Be((800L, 1, 3));
        receipt.Lines.Where(l => l.OrderItemId != s.Bottle).Should().OnlyContain(l => l.CoveredTtcCents == 0 && l.PaidQuantity == 0 && l.SharedBy == 1);
    }

    [Fact]
    public async Task PayByItem_ThenEqualParts_ThenRest_SettlesTheOrderExactly()
    {
        await StartAsync();
        var s = await SeedAsync("PI2");
        (await PayAsync(s, 8m, Pick(s.Bottle, 1, 3))).StatusCode.Should().Be(HttpStatusCode.OK);
        (await PayAsync(s, 20m, null)).StatusCode.Should().Be(HttpStatusCode.OK);
        var last = await PayAsync(s, 33m, null);
        last.StatusCode.Should().Be(HttpStatusCode.OK);
        (await last.Content.ReadFromJsonAsync<JsonElement>()).GetProperty("remainingBalance").GetDecimal().Should().Be(0m);

        var receipts = await ReceiptsAsync(s.OrderId);
        receipts.Sum(r => r.TotalTtcAmount.AmountInCents).Should().Be(6100);
        receipts.SelectMany(r => r.Lines).GroupBy(l => l.OrderItemId).Select(g => g.Sum(l => l.CoveredTtcCents)).OrderBy(c => c)
            .Should().Equal(1100L, 2400L, 2600L);
    }

    [Fact]
    public async Task ItemsAddedAfterAByItemPayment_WithOrderDiscount_NeverQuoteMoreThanTheBalance()
    {
        await StartAsync();
        Guid orderId, a, c;
        using (var scope = _factory.Services.CreateScope())
        {
            var db = scope.ServiceProvider.GetRequiredService<AppDbContext>();
            var order = new Order { TableNumber = "PI9", Status = OrderStatus.Open, Destination = OrderDestination.EatIn, GlobalDiscountType = DiscountType.Percentage, GlobalDiscountValue = 10m };
            var start = DateTimeOffset.UtcNow;
            OrderItem Item(string name, long cents, int tick) => new()
            {
                OrderId = order.Id, ProductId = Guid.NewGuid(), ProductName = name, Quantity = 1, UnitPrice = Money.FromCents(cents),
                TaxRatePercent = 10m, OrderedAtUtc = start.AddTicks(tick),
            };
            var itemA = Item("A", 314, 0);
            var itemC = Item("C", 500, 1);
            order.Items.AddRange([itemA, itemC]);
            db.Orders.Add(order);
            db.DiningTables.Add(new DiningTable { TableNumber = "PI9", ActiveOrderId = order.Id, Status = TableStatus.Occupied, CoversCount = 2 });
            await db.SaveChangesAsync();
            (orderId, a, c) = (order.Id, itemA.Id, itemC.Id);
        }

        var seeded = new Seeded(orderId, "PI9", a, c, c);
        var quoteA = await (await _client.PostAsJsonAsync("/api/checkout/lines-quote", new LineQuoteRequest(orderId, Pick(a)))).Content.ReadFromJsonAsync<JsonElement>();
        (await PayAsync(seeded, quoteA.GetProperty("amount").GetDecimal(), Pick(a))).StatusCode.Should().Be(HttpStatusCode.OK);

        Guid b;
        using (var scope = _factory.Services.CreateScope())
        {
            var db = scope.ServiceProvider.GetRequiredService<AppDbContext>();
            var itemB = new OrderItem { OrderId = orderId, ProductId = Guid.NewGuid(), ProductName = "B", Quantity = 1, UnitPrice = Money.FromCents(134), TaxRatePercent = 10m, OrderedAtUtc = DateTimeOffset.UtcNow.AddSeconds(1) };
            db.OrderItems.Add(itemB);
            await db.SaveChangesAsync();
            b = itemB.Id;
        }

        var both = new List<LineSelectionRequest> { new(c, 1, 1), new(b, 1, 1) };
        var quote = await (await _client.PostAsJsonAsync("/api/checkout/lines-quote", new LineQuoteRequest(orderId, both))).Content.ReadFromJsonAsync<JsonElement>();
        var response = await PayAsync(seeded, quote.GetProperty("amount").GetDecimal(), both);
        // Soit le paiement passe, soit il est refusé avant tout débit (montant incohérent), jamais un échec après le TPE.
        if (response.StatusCode != HttpStatusCode.OK) await ShouldFailAsync(response, HttpStatusCode.BadRequest, "amount_mismatch");
    }

    [Fact]
    public async Task Quote_DoesNotWrite_AndMatchesPay()
    {
        await StartAsync();
        var s = await SeedAsync("PI3");
        var response = await _client.PostAsJsonAsync("/api/checkout/lines-quote", new LineQuoteRequest(s.OrderId, Pick(s.Bottle, 1, 3)));
        response.StatusCode.Should().Be(HttpStatusCode.OK);
        var quote = await response.Content.ReadFromJsonAsync<JsonElement>();
        quote.GetProperty("amount").GetDecimal().Should().Be(8m);
        quote.GetProperty("vatByRate").GetProperty("20").GetDecimal().Should().Be(1.33m);
        quote.GetProperty("mealVoucherEligibleAmount").GetDecimal().Should().Be(0m);
        var line = quote.GetProperty("lines").EnumerateArray().Single();
        (line.GetProperty("orderItemId").GetGuid(), line.GetProperty("amount").GetDecimal()).Should().Be((s.Bottle, 8m));
        (await ReceiptsAsync(s.OrderId)).Should().BeEmpty();

        (await PayAsync(s, quote.GetProperty("amount").GetDecimal(), Pick(s.Bottle, 1, 3))).StatusCode.Should().Be(HttpStatusCode.OK);
        (await ReceiptsAsync(s.OrderId)).Single().TotalTtcAmount.AmountInCents.Should().Be(800);
    }

    [Theory]
    [InlineData(0)]
    [InlineData(13)]
    public async Task Quote_WithInvalidSharedBy_Returns400InvalidSelection(int sharedBy)
    {
        await StartAsync();
        var s = await SeedAsync("PI3B");
        await ShouldFailAsync(await _client.PostAsJsonAsync("/api/checkout/lines-quote", new LineQuoteRequest(s.OrderId, Pick(s.Bottle, 1, sharedBy))),
            HttpStatusCode.BadRequest, "invalid_selection");
    }

    [Fact]
    public async Task Pay_WithWrongAmount_Returns400AmountMismatch_AndWritesNothing()
    {
        await StartAsync();
        var s = await SeedAsync("PI4");
        await ShouldFailAsync(await PayAsync(s, 7m, Pick(s.Bottle, 1, 3)), HttpStatusCode.BadRequest, "amount_mismatch");
        (await ReceiptsAsync(s.OrderId)).Should().BeEmpty();
    }

    [Fact]
    public async Task SecondClientOnExhaustedLine_Returns409LineExhausted_AndWritesNothing()
    {
        await StartAsync();
        var s = await SeedAsync("PI5");
        (await PayAsync(s, 24m, Pick(s.Bottle))).StatusCode.Should().Be(HttpStatusCode.OK);
        await ShouldFailAsync(await PayAsync(s, 8m, Pick(s.Bottle, 1, 3)), HttpStatusCode.Conflict, "line_exhausted");
        (await ReceiptsAsync(s.OrderId)).Should().HaveCount(1);
    }

    [Fact]
    public async Task ActiveOrderLines_ExposeNetAndPaidAmount()
    {
        await StartAsync();
        var s = await SeedAsync("PI6");
        (await PayAsync(s, 8m, Pick(s.Bottle, 1, 3))).StatusCode.Should().Be(HttpStatusCode.OK);

        var order = await (await _client.GetAsync($"/api/tables/{s.Table}/order")).Content.ReadFromJsonAsync<ActiveTableOrderDto>();
        var amounts = order!.Lines.ToDictionary(l => l.LineId, l => (l.NetAmount, l.PaidAmount));
        amounts[s.Bottle].Should().Be((24m, 8m));
        amounts[s.Steak].Should().Be((26m, 0m));
        amounts[s.Salad].Should().Be((11m, 0m));
    }

    [Fact]
    public async Task VoidOfAByItemReceipt_MakesItsLinesPayableAgain()
    {
        await StartAsync();
        var s = await SeedAsync("PI7");
        (await PayAsync(s, 24m, Pick(s.Bottle))).StatusCode.Should().Be(HttpStatusCode.OK);
        var receipt = (await ReceiptsAsync(s.OrderId)).Single();
        var voided = await _client.PostAsJsonAsync($"/api/checkout/void/{receipt.Id}", new VoidReceiptRequest { TerminalId = _device.TerminalId, OperatorId = Guid.NewGuid() });
        voided.StatusCode.Should().Be(HttpStatusCode.OK);

        var order = await (await _client.GetAsync($"/api/tables/{s.Table}/order")).Content.ReadFromJsonAsync<ActiveTableOrderDto>();
        order!.Lines.Single(l => l.LineId == s.Bottle).PaidAmount.Should().Be(0m);
        (await PayAsync(s, 8m, Pick(s.Bottle, 1, 3))).StatusCode.Should().Be(HttpStatusCode.OK);
    }

    [Fact]
    public async Task Tip_OnlyOnTheSettlingByItemPayment()
    {
        await StartAsync();
        var s = await SeedAsync("PI8");
        (await PayAsync(s, 9m, Pick(s.Bottle, 1, 3), tip: 1m)).StatusCode.Should().Be(HttpStatusCode.BadRequest);
        (await ReceiptsAsync(s.OrderId)).Should().BeEmpty();

        var all = new List<LineSelectionRequest> { new(s.Bottle, 1, 1), new(s.Steak, 2, 1), new(s.Salad, 1, 1) };
        (await PayAsync(s, 62m, all, tip: 1m)).StatusCode.Should().Be(HttpStatusCode.OK);
        var receipt = (await ReceiptsAsync(s.OrderId)).Single();
        receipt.TotalTtcAmount.AmountInCents.Should().Be(6100);
        receipt.Lines.Should().OnlyContain(l => l.PaidQuantity == (l.OrderItemId == s.Steak ? 2 : 1));
    }

    [Fact]
    public async Task MealVoucher_CapUsesEligibleAmountOfTheSelection()
    {
        await StartAsync();
        var s = await SeedAsync("PI9");
        (await PayAsync(s, 5m, Pick(s.Bottle, 1, 4), PaymentMethod.MealVoucher)).StatusCode.Should().Be(HttpStatusCode.BadRequest);
        (await ReceiptsAsync(s.OrderId)).Should().BeEmpty();
        (await PayAsync(s, 11m, Pick(s.Salad), PaymentMethod.MealVoucher)).StatusCode.Should().Be(HttpStatusCode.OK);
    }

    [Fact]
    public async Task ByItemReceipt_PrintsOnRequestEvenWhenOrderIsNotSettled()
    {
        await StartAsync();
        var s = await SeedAsync("PI10");
        using (var scope = _factory.Services.CreateScope())
        {
            var db = scope.ServiceProvider.GetRequiredService<AppDbContext>();
            db.PrinterConfigurations.Add(new PrinterConfiguration { Name = "Caisse", IpAddress = "10.0.0.1", AssignedStationIds = ["RECEIPT"] });
            await db.SaveChangesAsync();
        }

        (await (await PayAsync(s, 8m, Pick(s.Bottle, 1, 3), print: true)).Content.ReadFromJsonAsync<JsonElement>()).GetProperty("printQueued").GetBoolean().Should().BeTrue();
        // Paiement partiel classique : pas d'impression avant le solde (règle inchangée).
        (await (await PayAsync(s, 5m, null, print: true)).Content.ReadFromJsonAsync<JsonElement>()).GetProperty("printQueued").GetBoolean().Should().BeFalse();
        using var check = _factory.Services.CreateScope();
        check.ServiceProvider.GetRequiredService<AppDbContext>().PrintJobs.AsNoTracking().Should().ContainSingle().Which.Kind.Should().Be(PrintJobKind.Receipt);
    }

    [Fact]
    public async Task Counter_IgnoresLines()
    {
        await StartAsync();
        var s = await SeedAsync("Comptoir");
        var body = new
        {
            orderId = s.OrderId, terminalId = "T01", destination = OrderDestination.Takeaway, tipAmount = 0m, requestFiscalReceiptPrint = false,
            tenders = new[] { new { method = PaymentMethod.Cash, amount = 61m, tendered = 61m } },
            lines = Pick(s.Bottle, 1, 3),
        };
        var response = await _client.PostAsJsonAsync("/api/orders/counter/checkout", body);
        response.StatusCode.Should().Be(HttpStatusCode.OK);
        var receipt = (await ReceiptsAsync(s.OrderId)).Single();
        receipt.TotalTtcAmount.AmountInCents.Should().Be(6100);
        receipt.Lines.Should().OnlyContain(l => l.PaidQuantity == 0 && l.SharedBy == 1);
    }
}
