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

/// <summary>Dès qu'un reçu existe sur une commande : plus de fusion, de remise, de gratuité ni de changement sur place / à emporter.</summary>
public class ReceiptLockTests
{
    private sealed class SpyTerminal : ICardTerminal
    {
        public int Calls { get; private set; }

        public Task<CardChargeResult> ChargeAsync(long amountCents, string reference, CancellationToken cancellationToken)
        {
            Calls++;
            return Task.FromResult(new CardChargeResult(CardChargeStatus.Approved, reference));
        }
    }

    private sealed record Seeded(Guid OrderId, Guid ItemId, string Table);

    private sealed class Server : IDisposable
    {
        public SpyTerminal Terminal { get; } = new();
        public WebApplicationFactory<Program> Factory { get; }
        public HttpClient Client { get; private set; } = null!;

        private Server() => Factory = new PosApiApplicationFactory().WithWebHostBuilder(b => b.ConfigureServices(s => s.AddSingleton<ICardTerminal>(Terminal)));

        public static async Task<Server> StartAsync()
        {
            var server = new Server();
            server.Client = server.Factory.CreateClient();
            server.Client.DefaultRequestHeaders.AcceptLanguage.ParseAdd("fr");
            var login = await server.Client.PostAsJsonAsync("/api/auth/login", new PinLoginRequest("9999"));
            var result = await login.Content.ReadFromJsonAsync<LoginResultDto>();
            server.Client.DefaultRequestHeaders.Authorization = new AuthenticationHeaderValue("Bearer", result!.Token);
            await DeviceTestHelper.PairAsync(server.Factory, server.Client);
            return server;
        }

        public async Task<Seeded> SeedAsync(string table, bool onTable = true)
        {
            using var scope = Factory.Services.CreateScope();
            var db = scope.ServiceProvider.GetRequiredService<AppDbContext>();
            var order = new Order { TableNumber = table, Status = OrderStatus.Open, Destination = OrderDestination.EatIn };
            var item = new OrderItem { OrderId = order.Id, ProductId = Guid.NewGuid(), ProductName = "Plat", Quantity = 1, UnitPrice = Money.FromCents(2000), TaxRatePercent = 10 };
            order.Items.Add(item);
            db.Orders.Add(order);
            if (onTable)
            {
                db.DiningTables.Add(new DiningTable { TableNumber = table, ActiveOrderId = order.Id, Status = TableStatus.Occupied, CoversCount = 2 });
            }

            await db.SaveChangesAsync();
            return new Seeded(order.Id, item.Id, table);
        }

        public async Task PayPartAsync(Seeded seeded, decimal amount = 5m)
        {
            var response = await Client.PostAsJsonAsync("/api/checkout/pay",
                new PaymentSettlementRequest(seeded.OrderId, seeded.Table, Guid.NewGuid(), [new TenderItemRequest(PaymentMethod.Cash, amount, amount, 0m)], "T01"));
            response.EnsureSuccessStatusCode();
        }

        /// <summary>État comparable de la commande : un refus ne doit rien en changer.</summary>
        public async Task<string> SnapshotAsync(Guid orderId)
        {
            using var scope = Factory.Services.CreateScope();
            var db = scope.ServiceProvider.GetRequiredService<AppDbContext>();
            var o = await db.Orders.AsNoTracking().Include(x => x.Items).FirstAsync(x => x.Id == orderId);
            var items = string.Join(",", o.Items.OrderBy(i => i.Id).Select(i => $"{i.Id}:{i.Quantity}:{i.IsComp}"));
            return $"{o.Status}|{o.Destination}|{o.GlobalDiscountType}|{o.GlobalDiscountValue}|{o.PickupNumber}|{items}";
        }

        public void Dispose() => Factory.Dispose();
    }

    private static async Task ShouldBeLockedAsync(HttpResponseMessage response)
    {
        response.StatusCode.Should().Be(HttpStatusCode.Conflict);
        var body = await response.Content.ReadFromJsonAsync<JsonElement>();
        body.GetProperty("success").GetBoolean().Should().BeFalse();
        body.GetProperty("code").GetString().Should().Be("order_locked_by_receipt");
        body.GetProperty("message").GetString().Should().Contain("reçu");
    }

    private static Task<HttpResponseMessage> DiscountAsync(Server s, Guid orderId) =>
        s.Client.PostAsJsonAsync($"/api/orders/{orderId}/discount", new ApplyOrderDiscountRequest(DiscountType.Percentage, 10m, "Geste", null));

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task Merge_PaidOrder_409(bool sourcePaid)
    {
        using var s = await Server.StartAsync();
        var source = await s.SeedAsync("S1");
        var target = await s.SeedAsync("S2");
        await s.PayPartAsync(sourcePaid ? source : target);
        var before = (await s.SnapshotAsync(source.OrderId), await s.SnapshotAsync(target.OrderId));

        await ShouldBeLockedAsync(await s.Client.PostAsJsonAsync("/api/tables/S1/merge", new MergeTablesRequest("S2")));
        (await s.SnapshotAsync(source.OrderId), await s.SnapshotAsync(target.OrderId)).Should().Be(before);
    }

    [Theory]
    [InlineData("discount")]
    [InlineData("remove")]
    [InlineData("comp")]
    [InlineData("destination")]
    public async Task Change_AfterPartial_409(string action)
    {
        using var s = await Server.StartAsync();
        var seeded = await s.SeedAsync("L1");
        if (action == "remove")
        {
            (await DiscountAsync(s, seeded.OrderId)).EnsureSuccessStatusCode();
        }

        await s.PayPartAsync(seeded);
        var before = await s.SnapshotAsync(seeded.OrderId);

        var response = action switch
        {
            "discount" => await DiscountAsync(s, seeded.OrderId),
            "remove" => await s.Client.DeleteAsync($"/api/orders/{seeded.OrderId}/discount"),
            "comp" => await s.Client.PostAsJsonAsync($"/api/orders/{seeded.OrderId}/items/{seeded.ItemId}/comp", new CompOrderItemRequest("Geste", null)),
            _ => await s.Client.PostAsJsonAsync($"/api/orders/{seeded.OrderId}/destination", new SwitchDestinationRequest(OrderDestination.Takeaway)),
        };

        await ShouldBeLockedAsync(response);
        (await s.SnapshotAsync(seeded.OrderId)).Should().Be(before);
    }

    [Fact]
    public async Task Destination_Same_200()
    {
        using var s = await Server.StartAsync();
        var seeded = await s.SeedAsync("D1");
        await s.PayPartAsync(seeded);
        (await s.Client.PostAsJsonAsync($"/api/orders/{seeded.OrderId}/destination", new SwitchDestinationRequest(OrderDestination.EatIn)))
            .StatusCode.Should().Be(HttpStatusCode.OK);
    }

    [Fact]
    public async Task CounterCheckout_DestinationChanged_409_TerminalNotCalled()
    {
        using var s = await Server.StartAsync();
        var seeded = await s.SeedAsync("Comptoir", onTable: false);
        await s.PayPartAsync(seeded);
        var before = await s.SnapshotAsync(seeded.OrderId);

        await ShouldBeLockedAsync(await s.Client.PostAsJsonAsync("/api/orders/counter/checkout", new
        {
            orderId = seeded.OrderId, destination = (int)OrderDestination.Takeaway, tipAmount = 0m, requestFiscalReceiptPrint = false,
            tenders = new[] { new { method = (int)PaymentMethod.CreditCard, amount = 15m, tendered = 15m } },
        }));
        s.Terminal.Calls.Should().Be(0);
        (await s.SnapshotAsync(seeded.OrderId)).Should().Be(before);
    }

    [Fact]
    public async Task AddItems_AfterPartial_200()
    {
        using var s = await Server.StartAsync();
        var seeded = await s.SeedAsync("A1");
        await s.PayPartAsync(seeded);
        var request = new AddOrderItemsRequest([new OrderItemInputDto(Guid.NewGuid(), "Café", 1, 2m, 10m, "HOT_KITCHEN", null)]);
        (await s.Client.PostAsJsonAsync("/api/tables/A1/items", request)).StatusCode.Should().Be(HttpStatusCode.OK);
    }

    [Fact]
    public async Task TransferToFreeTable_AfterPartial_200()
    {
        using var s = await Server.StartAsync();
        var seeded = await s.SeedAsync("F1");
        using (var scope = s.Factory.Services.CreateScope())
        {
            var db = scope.ServiceProvider.GetRequiredService<AppDbContext>();
            db.DiningTables.Add(new DiningTable { TableNumber = "F2", Status = TableStatus.Free });
            await db.SaveChangesAsync();
        }

        await s.PayPartAsync(seeded);
        // La fusion vers une table libre est un transfert : permise elle aussi.
        (await s.Client.PostAsJsonAsync("/api/tables/F1/merge", new MergeTablesRequest("F2"))).StatusCode.Should().Be(HttpStatusCode.OK);
        (await s.Client.PostAsJsonAsync("/api/tables/F2/transfer", new TransferTableRequest("F1"))).StatusCode.Should().Be(HttpStatusCode.OK);
    }

    [Fact]
    public async Task Discount_AfterVoidOfOnlyReceipt_200()
    {
        using var s = await Server.StartAsync();
        var seeded = await s.SeedAsync("V1");
        await s.PayPartAsync(seeded);
        Guid receiptId;
        using (var scope = s.Factory.Services.CreateScope())
        {
            receiptId = (await scope.ServiceProvider.GetRequiredService<AppDbContext>().FiscalReceipts.SingleAsync(r => r.OrderId == seeded.OrderId)).Id;
        }

        (await s.Client.PostAsJsonAsync($"/api/checkout/void/{receiptId}", new { operatorId = Guid.NewGuid() })).EnsureSuccessStatusCode();
        (await DiscountAsync(s, seeded.OrderId)).StatusCode.Should().Be(HttpStatusCode.OK);
    }

    [Fact]
    public async Task SetSeat_AfterPartial_409()
    {
        using var s = await Server.StartAsync();
        var seeded = await s.SeedAsync("L_SEAT");
        await s.PayPartAsync(seeded);

        await ShouldBeLockedAsync(await s.Client.PostAsJsonAsync($"/api/orders/{seeded.OrderId}/items/{seeded.ItemId}/seat", new SetLineSeatRequest(2)));
    }
}
