using System;
using System.Collections.Generic;
using System.Linq;
using System.Net;
using System.Net.Http.Json;
using System.Text.Json;
using System.Threading.Tasks;
using FluentAssertions;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;
using RestaurantPos.Application.Common.Interfaces;
using RestaurantPos.Application.DTOs;
using RestaurantPos.Domain.Entities;
using RestaurantPos.Domain.Enums;
using RestaurantPos.Domain.ValueObjects;
using RestaurantPos.Infrastructure.Persistence;
using Xunit;

namespace RestaurantPos.Api.Tests;

public class HospitalityEndpointsTests : IClassFixture<PosApiApplicationFactory>
{
    private readonly PosApiApplicationFactory _factory;

    public HospitalityEndpointsTests(PosApiApplicationFactory factory)
    {
        _factory = factory;
    }

    private HttpClient CreateAuthenticatedClient(string role = "FloorManager")
    {
        var client = _factory.CreateClient();
        client.DefaultRequestHeaders.Add("X-Test-Role", role);
        return client;
    }

    private static async Task<DiningTableDto> OpenTableWithItemAsync(HttpClient client, string tableNumber, decimal price = 10.00m, CourseType course = CourseType.Direct)
    {
        var openResp = await client.PostAsJsonAsync($"/api/tables/{tableNumber}/open", new OpenTableRequest("Serveur 1", 2, Guid.NewGuid()));
        openResp.StatusCode.Should().Be(HttpStatusCode.OK);
        var table = await openResp.Content.ReadFromJsonAsync<DiningTableDto>();

        var addResp = await client.PostAsJsonAsync($"/api/tables/{tableNumber}/items", new AddOrderItemsRequest(
        [
            new OrderItemInputDto(Guid.NewGuid(), "Plat Test", 1, price, 10.0m, "HOT_KITCHEN", null, course)
        ]));
        addResp.StatusCode.Should().Be(HttpStatusCode.OK);

        return table!;
    }

    [Fact]
    public async Task TransferTable_MovesOrderToFreeTable()
    {
        var client = CreateAuthenticatedClient();
        var tableNumber = "T_TR_" + Random.Shared.Next(100, 999);
        var targetTable = "T_TR_DST_" + Random.Shared.Next(100, 999);

        await client.PostAsJsonAsync("/api/tables", new CreateTableRequest(targetTable, 4, 0, 0));
        await OpenTableWithItemAsync(client, tableNumber);

        var transferResp = await client.PostAsJsonAsync($"/api/tables/{tableNumber}/transfer", new TransferTableRequest(targetTable));
        transferResp.StatusCode.Should().Be(HttpStatusCode.OK);

        // Verify target table has the active order now
        var targetOrderResp = await client.GetAsync($"/api/tables/{targetTable}/order");
        targetOrderResp.StatusCode.Should().Be(HttpStatusCode.OK);

        // Source table no longer has an active order
        var sourceOrderResp = await client.GetAsync($"/api/tables/{tableNumber}/order");
        sourceOrderResp.StatusCode.Should().Be(HttpStatusCode.NotFound);
    }

    [Fact]
    public async Task MergeTables_CombinesOrdersAndFreesSourceTable()
    {
        var client = CreateAuthenticatedClient();
        var table1 = "T_MG1_" + Random.Shared.Next(100, 999);
        var table2 = "T_MG2_" + Random.Shared.Next(100, 999);

        await OpenTableWithItemAsync(client, table1, 10.00m);
        await OpenTableWithItemAsync(client, table2, 15.00m);

        var mergeResp = await client.PostAsJsonAsync($"/api/tables/{table1}/merge", new MergeTablesRequest(table2));
        mergeResp.StatusCode.Should().Be(HttpStatusCode.OK);

        // table1 order is moved and freed
        var sourceOrderResp = await client.GetAsync($"/api/tables/{table1}/order");
        sourceOrderResp.StatusCode.Should().Be(HttpStatusCode.NotFound);

        // table2 has both items
        var targetOrderResp = await client.GetAsync($"/api/tables/{table2}/order");
        targetOrderResp.StatusCode.Should().Be(HttpStatusCode.OK);
        var order = await targetOrderResp.Content.ReadFromJsonAsync<ActiveTableOrderDto>();
        order!.Lines.Should().HaveCount(2);
        order.TotalTtcAmount.Should().Be(25.00m);
    }

    [Fact]
    public async Task OrderDiscount_ApplyRemoveAndComp()
    {
        var client = CreateAuthenticatedClient();
        var tableNumber = "T_DISC_" + Random.Shared.Next(100, 999);

        var table = await OpenTableWithItemAsync(client, tableNumber, 20.00m);
        var orderResp = await client.GetFromJsonAsync<ActiveTableOrderDto>($"/api/tables/{tableNumber}/order");
        var orderId = orderResp!.OrderId;
        var itemId = orderResp.Lines[0].LineId;

        // Apply 10% discount -> 18.00 EUR
        var discResp = await client.PostAsJsonAsync($"/api/orders/{orderId}/discount", new ApplyOrderDiscountRequest(
            DiscountType.Percentage, 10m, "Remise fidélité", Guid.NewGuid()
        ));
        discResp.StatusCode.Should().Be(HttpStatusCode.OK);
        var discBody = await discResp.Content.ReadFromJsonAsync<JsonElement>();
        discBody.GetProperty("totalTtc").GetDecimal().Should().Be(18.00m);

        // Remove discount -> 20.00 EUR
        var delResp = await client.DeleteAsync($"/api/orders/{orderId}/discount");
        delResp.StatusCode.Should().Be(HttpStatusCode.OK);
        var delBody = await delResp.Content.ReadFromJsonAsync<JsonElement>();
        delBody.GetProperty("totalTtc").GetDecimal().Should().Be(20.00m);

        // Comp line item -> 0.00 EUR
        var compResp = await client.PostAsJsonAsync($"/api/orders/{orderId}/items/{itemId}/comp", new CompOrderItemRequest(
            "Geste commercial", Guid.NewGuid()
        ));
        compResp.StatusCode.Should().Be(HttpStatusCode.OK);
        var compBody = await compResp.Content.ReadFromJsonAsync<JsonElement>();
        compBody.GetProperty("totalTtc").GetDecimal().Should().Be(0.00m);
    }

    [Fact]
    public async Task LineDiscount_AppliesPercentToOneLineValidatesAndClears()
    {
        var client = CreateAuthenticatedClient();
        var tableNumber = "T_LDISC_" + Random.Shared.Next(100, 999);
        await OpenTableWithItemAsync(client, tableNumber, 20.00m);
        var order = await client.GetFromJsonAsync<ActiveTableOrderDto>($"/api/tables/{tableNumber}/order");
        var url = $"/api/orders/{order!.OrderId}/items/{order.Lines[0].LineId}/discount";

        (await client.PostAsJsonAsync(url, new DiscountOrderItemRequest(10m, " ", null))).StatusCode.Should().Be(HttpStatusCode.BadRequest, "motif obligatoire");
        (await client.PostAsJsonAsync(url, new DiscountOrderItemRequest(101m, "Fidélité", null))).StatusCode.Should().Be(HttpStatusCode.BadRequest);
        (await client.PostAsJsonAsync(url, new DiscountOrderItemRequest(10.555m, "Fidélité", null))).StatusCode.Should().Be(HttpStatusCode.BadRequest);

        var resp = await client.PostAsJsonAsync(url, new DiscountOrderItemRequest(10m, "Fidélité", Guid.NewGuid()));
        resp.StatusCode.Should().Be(HttpStatusCode.OK);
        (await resp.Content.ReadFromJsonAsync<JsonElement>()).GetProperty("totalTtc").GetDecimal().Should().Be(18.00m);
        var after = await client.GetFromJsonAsync<ActiveTableOrderDto>($"/api/tables/{tableNumber}/order");
        after!.Lines[0].DiscountPercent.Should().Be(10m);
        using (var scope = _factory.Services.CreateScope())
        {
            var audits = await scope.ServiceProvider.GetRequiredService<IOrderDiscountService>().GetDiscountAuditTrailAsync(order.OrderId);
            audits.Should().ContainSingle(a => a.OrderItemId == order.Lines[0].LineId && a.Value == 10m && a.AmountSaved.AmountInCents == 200);
        }

        var cleared = await client.PostAsJsonAsync(url, new DiscountOrderItemRequest(0m, "", null));
        (await cleared.Content.ReadFromJsonAsync<JsonElement>()).GetProperty("totalTtc").GetDecimal().Should().Be(20.00m, "0 % retire la remise de la ligne");

        (await client.PostAsJsonAsync($"/api/orders/{order.OrderId}/items/{order.Lines[0].LineId}/comp", new CompOrderItemRequest("Geste", null))).EnsureSuccessStatusCode();
        (await client.PostAsJsonAsync(url, new DiscountOrderItemRequest(10m, "Fidélité", null))).StatusCode.Should().Be(HttpStatusCode.BadRequest, "ligne déjà offerte");
    }

    [Fact]
    public async Task LineAmountDiscount_AppliesClearsAndExcludesPercent()
    {
        var client = CreateAuthenticatedClient();
        var tableNumber = "T_LADISC_" + Random.Shared.Next(100, 999);
        await OpenTableWithItemAsync(client, tableNumber, 20.00m);
        var order = await client.GetFromJsonAsync<ActiveTableOrderDto>($"/api/tables/{tableNumber}/order");
        var url = $"/api/orders/{order!.OrderId}/items/{order.Lines[0].LineId}/discount";

        var resp = await client.PostAsJsonAsync(url, new DiscountOrderItemRequest(0m, "Fidélité", null, DiscountType.FixedAmount, 2.5m));
        resp.StatusCode.Should().Be(HttpStatusCode.OK);
        (await resp.Content.ReadFromJsonAsync<JsonElement>()).GetProperty("totalTtc").GetDecimal().Should().Be(17.50m);
        var after = await client.GetFromJsonAsync<ActiveTableOrderDto>($"/api/tables/{tableNumber}/order");
        after!.Lines[0].DiscountPercent.Should().Be(0m);
        after.Lines[0].DiscountAmount.Should().Be(2.50m);
        using (var scope = _factory.Services.CreateScope())
        {
            var audits = await scope.ServiceProvider.GetRequiredService<IOrderDiscountService>().GetDiscountAuditTrailAsync(order.OrderId);
            audits.Should().ContainSingle(a => a.DiscountType == DiscountType.FixedAmount && a.Value == 2.5m && a.AmountSaved.AmountInCents == 250);
        }

        var pct = await client.PostAsJsonAsync(url, new DiscountOrderItemRequest(0m, "x", null, DiscountType.Percentage, 10m));
        (await pct.Content.ReadFromJsonAsync<JsonElement>()).GetProperty("totalTtc").GetDecimal().Should().Be(18.00m);
        after = await client.GetFromJsonAsync<ActiveTableOrderDto>($"/api/tables/{tableNumber}/order");
        after!.Lines[0].DiscountAmount.Should().Be(0m, "exclusivité : un % remet le montant à 0");
        after.Lines[0].DiscountPercent.Should().Be(10m);

        var rejected = new[]
        {
            new DiscountOrderItemRequest(0m, "x", null, DiscountType.FixedAmount, 2.555m),
            new DiscountOrderItemRequest(0m, "x", null, DiscountType.FixedAmount, -1m),
            new DiscountOrderItemRequest(0m, " ", null, DiscountType.FixedAmount, 2m),
            new DiscountOrderItemRequest(0m, "x", null, DiscountType.Comp, 2m),
            new DiscountOrderItemRequest(0m, "x", null, (DiscountType)7, 5m),
            new DiscountOrderItemRequest(0m, "x", null, DiscountType.FixedAmount) // type sans valeur : ne retire pas la remise en silence
        };
        foreach (var bad in rejected)
        {
            (await client.PostAsJsonAsync(url, bad)).StatusCode.Should().Be(HttpStatusCode.BadRequest);
            after = await client.GetFromJsonAsync<ActiveTableOrderDto>($"/api/tables/{tableNumber}/order");
            after!.Lines[0].DiscountPercent.Should().Be(10m, "ligne inchangée après un rejet");
            after.Lines[0].DiscountAmount.Should().Be(0m);
        }
        using (var scope = _factory.Services.CreateScope())
        {
            var audits = await scope.ServiceProvider.GetRequiredService<IOrderDiscountService>().GetDiscountAuditTrailAsync(order.OrderId);
            audits.Should().NotContain(a => (int)a.DiscountType == 7);
        }

        await client.PostAsJsonAsync(url, new DiscountOrderItemRequest(0m, "x", null, DiscountType.FixedAmount, 2m));
        var cleared = await client.PostAsJsonAsync(url, new DiscountOrderItemRequest(0m, "", null, DiscountType.FixedAmount, 0m));
        (await cleared.Content.ReadFromJsonAsync<JsonElement>()).GetProperty("totalTtc").GetDecimal().Should().Be(20.00m);
    }

    [Fact]
    public async Task AddingTheSameProductAfterAComp_CreatesAPaidLineInsteadOfGrowingTheOfferedOne()
    {
        var client = CreateAuthenticatedClient();
        var tableNumber = "T_COMPADD_" + Random.Shared.Next(100, 999);
        var productId = Guid.NewGuid();
        var item = new OrderItemInputDto(productId, "Plat Test", 1, 20.00m, 10.0m, "HOT_KITCHEN", null, CourseType.Direct);
        await client.PostAsJsonAsync($"/api/tables/{tableNumber}/open", new OpenTableRequest("Serveur 1", 2, Guid.NewGuid()));
        (await client.PostAsJsonAsync($"/api/tables/{tableNumber}/items", new AddOrderItemsRequest([item]))).StatusCode.Should().Be(HttpStatusCode.OK);
        var order = await client.GetFromJsonAsync<ActiveTableOrderDto>($"/api/tables/{tableNumber}/order");
        var compResp = await client.PostAsJsonAsync($"/api/orders/{order!.OrderId}/items/{order.Lines[0].LineId}/comp", new CompOrderItemRequest("Geste commercial", Guid.NewGuid()));
        compResp.StatusCode.Should().Be(HttpStatusCode.OK);

        (await client.PostAsJsonAsync($"/api/tables/{tableNumber}/items", new AddOrderItemsRequest([item]))).StatusCode.Should().Be(HttpStatusCode.OK);

        var after = await client.GetFromJsonAsync<ActiveTableOrderDto>($"/api/tables/{tableNumber}/order");
        after!.Lines.Should().HaveCount(2, "l'unité ajoutée n'est pas fusionnée dans la ligne offerte");
        after.Lines.Single(l => l.IsComp).Quantity.Should().Be(1);
        after.Lines.Single(l => !l.IsComp).Quantity.Should().Be(1);
        after.TotalTtcAmount.Should().Be(20.00m, "seule l'unité ajoutée est payante");
    }

    [Fact]
    public async Task FireSuite_CreatesKitchenTicketWithReclameSuite()
    {
        var client = CreateAuthenticatedClient();
        var tableNumber = "T_SUITE_" + Random.Shared.Next(100, 999);

        await OpenTableWithItemAsync(client, tableNumber, 15.00m, CourseType.Suite);

        var fireResp = await client.PostAsync($"/api/tables/{tableNumber}/fire-suite", null);
        fireResp.StatusCode.Should().Be(HttpStatusCode.OK);

        using var scope = _factory.Services.CreateScope();
        var db = scope.ServiceProvider.GetRequiredService<AppDbContext>();
        var ticket = await db.KitchenTickets.Include(t => t.Items)
            .FirstOrDefaultAsync(t => t.TableNumber == tableNumber);

        ticket.Should().NotBeNull();
        ticket!.Items.Should().Contain(i => i.ProductName.StartsWith("[RÉCLAME SUITE]"));
    }

    [Fact]
    public async Task HotelRooms_GetRoomsAndOccupant()
    {
        var client = CreateAuthenticatedClient();

        // Seeded rooms: 201, 204, 305
        var roomsResp = await client.GetAsync("/api/hotel/rooms");
        roomsResp.StatusCode.Should().Be(HttpStatusCode.OK);
        var rooms = await roomsResp.Content.ReadFromJsonAsync<List<JsonElement>>();
        rooms.Should().NotBeNull();
        rooms.Should().NotBeEmpty();

        var roomResp = await client.GetAsync("/api/hotel/rooms/204");
        roomResp.StatusCode.Should().Be(HttpStatusCode.OK);

        var notFoundResp = await client.GetAsync("/api/hotel/rooms/9999");
        notFoundResp.StatusCode.Should().Be(HttpStatusCode.NotFound);
    }

    [Fact]
    public async Task HotelRoomCharge_ChargesResidentAndFreesTable()
    {
        var client = CreateAuthenticatedClient();
        var tableNumber = "T_ROOM_" + Random.Shared.Next(100, 999);

        await OpenTableWithItemAsync(client, tableNumber, 35.00m);
        var orderResp = await client.GetFromJsonAsync<ActiveTableOrderDto>($"/api/tables/{tableNumber}/order");

        var chargeReq = new RoomChargeRequest(
            orderResp!.OrderId,
            tableNumber,
            "204",
            "Alexandre Dupont",
            35.00m,
            5.00m,
            "data:image/png;base64,signature",
            "Dîner restaurant"
        );

        var chargeResp = await client.PostAsJsonAsync("/api/hotel/room-charge", chargeReq);
        chargeResp.StatusCode.Should().Be(HttpStatusCode.OK);

        var body = await chargeResp.Content.ReadFromJsonAsync<JsonElement>();
        body.GetProperty("success").GetBoolean().Should().BeTrue();
        body.GetProperty("totalCharged").GetDecimal().Should().Be(40.00m);

        // Table is now free
        var tableOrderResp = await client.GetAsync($"/api/tables/{tableNumber}/order");
        tableOrderResp.StatusCode.Should().Be(HttpStatusCode.NotFound);
    }

    private static async Task<(Guid OrderId, ActiveOrderLineDto Line)> SeatTableAsync(HttpClient client, string table, int? seat)
    {
        var resp = await client.PostAsJsonAsync($"/api/tables/{table}/items", new AddOrderItemsRequest(
        [
            new OrderItemInputDto(Guid.NewGuid(), "Plat Siège", 1, 12.00m, 10.0m, "HOT_KITCHEN", null) with { SeatNumber = seat }
        ]));
        resp.StatusCode.Should().Be(HttpStatusCode.OK);
        var order = (await resp.Content.ReadFromJsonAsync<ActiveTableOrderDto>())!;
        return (order.OrderId, order.Lines.Single());
    }

    private static Task<HttpResponseMessage> SetSeatAsync(HttpClient client, Guid orderId, Guid lineId, int? seat) =>
        client.PostAsJsonAsync($"/api/orders/{orderId}/items/{lineId}/seat", new SetLineSeatRequest(seat));

    private static async Task<int?> SeatOnTableAsync(HttpClient client, string table, Guid lineId)
    {
        var order = await client.GetFromJsonAsync<ActiveTableOrderDto>($"/api/tables/{table}/order");
        return order!.Lines.Single(l => l.LineId == lineId).SeatNumber;
    }

    [Fact]
    public async Task SetSeat_UnsentLine_Updates()
    {
        var client = CreateAuthenticatedClient();
        var table = "T_SS_" + Random.Shared.Next(10000, 99999);
        var (orderId, line) = await SeatTableAsync(client, table, 1);

        var resp = await SetSeatAsync(client, orderId, line.LineId, 4);

        resp.StatusCode.Should().Be(HttpStatusCode.OK);
        (await SeatOnTableAsync(client, table, line.LineId)).Should().Be(4);
    }

    [Fact]
    public async Task SetSeat_Null_ClearsSeat()
    {
        var client = CreateAuthenticatedClient();
        var table = "T_SS_" + Random.Shared.Next(10000, 99999);
        var (orderId, line) = await SeatTableAsync(client, table, 2);

        var resp = await SetSeatAsync(client, orderId, line.LineId, null);

        resp.StatusCode.Should().Be(HttpStatusCode.OK);
        (await SeatOnTableAsync(client, table, line.LineId)).Should().BeNull();
    }

    [Fact]
    public async Task SetSeat_SentLine_Returns409()
    {
        var client = CreateAuthenticatedClient();
        var table = "T_SS_" + Random.Shared.Next(10000, 99999);
        var (orderId, line) = await SeatTableAsync(client, table, 1);
        (await client.PostAsync($"/api/tables/{table}/dispatch", null)).StatusCode.Should().Be(HttpStatusCode.OK);

        var resp = await SetSeatAsync(client, orderId, line.LineId, 2);

        resp.StatusCode.Should().Be(HttpStatusCode.Conflict);
        var body = await resp.Content.ReadFromJsonAsync<JsonElement>();
        body.GetProperty("code").GetString().Should().Be("line_already_sent");
        (await SeatOnTableAsync(client, table, line.LineId)).Should().Be(1);
    }

    [Fact]
    public async Task SetSeat_UnknownLine_Returns404()
    {
        var client = CreateAuthenticatedClient();
        var table = "T_SS_" + Random.Shared.Next(10000, 99999);
        var (orderId, _) = await SeatTableAsync(client, table, 1);

        (await SetSeatAsync(client, orderId, Guid.NewGuid(), 2)).StatusCode.Should().Be(HttpStatusCode.NotFound);
        (await SetSeatAsync(client, Guid.NewGuid(), Guid.NewGuid(), 2)).StatusCode.Should().Be(HttpStatusCode.NotFound);
    }

    [Theory]
    [InlineData(0)]
    [InlineData(100)]
    public async Task SetSeat_OutOfRange_Returns400(int seat)
    {
        var client = CreateAuthenticatedClient();
        var table = "T_SS_" + Random.Shared.Next(10000, 99999);
        var (orderId, line) = await SeatTableAsync(client, table, 1);

        (await SetSeatAsync(client, orderId, line.LineId, seat)).StatusCode.Should().Be(HttpStatusCode.BadRequest);
        (await SeatOnTableAsync(client, table, line.LineId)).Should().Be(1);
    }

    [Fact]
    public async Task SetSeat_WaiterAllowed_AnonymousRefused()
    {
        var waiter = CreateAuthenticatedClient("Waiter");
        var table = "T_SS_" + Random.Shared.Next(10000, 99999);
        var (orderId, line) = await SeatTableAsync(waiter, table, 1);

        (await SetSeatAsync(_factory.CreateClient(), orderId, line.LineId, 3)).StatusCode.Should().Be(HttpStatusCode.Unauthorized);
        (await SetSeatAsync(waiter, orderId, line.LineId, 3)).StatusCode.Should().Be(HttpStatusCode.OK);
        (await SeatOnTableAsync(waiter, table, line.LineId)).Should().Be(3);
    }

    [Fact]
    public async Task SetSeat_DoesNotMergeWithIdenticalLineOfTargetSeat()
    {
        var client = CreateAuthenticatedClient();
        var table = "T_SS_" + Random.Shared.Next(10000, 99999);
        var productId = Guid.NewGuid();
        OrderItemInputDto Line(int seat) => new OrderItemInputDto(productId, "Café", 1, 2.00m, 10.0m, null, null) with { SeatNumber = seat };
        await client.PostAsJsonAsync($"/api/tables/{table}/items", new AddOrderItemsRequest([Line(1)]));
        var resp = await client.PostAsJsonAsync($"/api/tables/{table}/items", new AddOrderItemsRequest([Line(2)]));
        var order = (await resp.Content.ReadFromJsonAsync<ActiveTableOrderDto>())!;
        var seat2 = order.Lines.Single(l => l.SeatNumber == 2);

        (await SetSeatAsync(client, order.OrderId, seat2.LineId, 1)).StatusCode.Should().Be(HttpStatusCode.OK);

        var after = await client.GetFromJsonAsync<ActiveTableOrderDto>($"/api/tables/{table}/order");
        after!.Lines.Should().HaveCount(2).And.OnlyContain(l => l.SeatNumber == 1 && l.Quantity == 1);
    }

    private static async Task<List<JsonElement>> KdsItemsAsync(HttpClient client, Guid orderId)
    {
        var tickets = await client.GetFromJsonAsync<List<JsonElement>>("/api/kds/tickets");
        return tickets!.Where(t => t.GetProperty("orderId").GetGuid() == orderId)
            .SelectMany(t => t.GetProperty("items").EnumerateArray()).ToList();
    }

    [Fact]
    public async Task KitchenTickets_ExposeSeat()
    {
        var client = CreateAuthenticatedClient();
        var table = "T_SK_" + Random.Shared.Next(10000, 99999);
        await client.PostAsJsonAsync($"/api/tables/{table}/items", new AddOrderItemsRequest(
        [
            new OrderItemInputDto(Guid.NewGuid(), "Entrecôte", 1, 22.00m, 10.0m, "HOT_KITCHEN", null) with { SeatNumber = 2 },
            new OrderItemInputDto(Guid.NewGuid(), "Pain", 1, 1.00m, 10.0m, "HOT_KITCHEN", null)
        ]));
        var order = await client.GetFromJsonAsync<ActiveTableOrderDto>($"/api/tables/{table}/order");
        (await client.PostAsync($"/api/tables/{table}/dispatch", null)).StatusCode.Should().Be(HttpStatusCode.OK);

        var items = await KdsItemsAsync(client, order!.OrderId);

        items.Single(i => i.GetProperty("productName").GetString() == "Entrecôte").GetProperty("seatNumber").GetInt32().Should().Be(2);
        items.Single(i => i.GetProperty("productName").GetString() == "Pain").GetProperty("seatNumber").ValueKind.Should().Be(JsonValueKind.Null);
    }

    [Fact]
    public async Task SetSeat_ThenDispatch_KitchenTicketHasNewSeat()
    {
        var client = CreateAuthenticatedClient();
        var table = "T_SK_" + Random.Shared.Next(10000, 99999);
        var (orderId, line) = await SeatTableAsync(client, table, 1);
        (await SetSeatAsync(client, orderId, line.LineId, 2)).StatusCode.Should().Be(HttpStatusCode.OK);

        (await client.PostAsync($"/api/tables/{table}/dispatch", null)).StatusCode.Should().Be(HttpStatusCode.OK);

        var item = (await KdsItemsAsync(client, orderId)).Single();
        item.GetProperty("seatNumber").GetInt32().Should().Be(2);
    }
}
