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

    private async Task<(HttpClient Client, string Table, Guid OrderId, Guid ItemId)> SeatSetupAsync(string role = "FloorManager")
    {
        var client = CreateAuthenticatedClient(role);
        var table = "T_SEAT_" + Random.Shared.Next(1000, 9999);
        await OpenTableWithItemAsync(client, table);
        var order = await client.GetFromJsonAsync<ActiveTableOrderDto>($"/api/tables/{table}/order");
        return (client, table, order!.OrderId, order.Lines[0].LineId);
    }

    private static Task<HttpResponseMessage> SetSeatAsync(HttpClient c, Guid orderId, Guid itemId, int? seat) =>
        c.PostAsJsonAsync($"/api/orders/{orderId}/items/{itemId}/seat", new SetLineSeatRequest(seat));

    private static async Task<int?> SeatOfAsync(HttpClient c, string table) =>
        (await c.GetFromJsonAsync<ActiveTableOrderDto>($"/api/tables/{table}/order"))!.Lines[0].SeatNumber;

    [Fact]
    public async Task SetSeat_UnsentLine_Updates()
    {
        var (c, table, orderId, itemId) = await SeatSetupAsync();
        (await SetSeatAsync(c, orderId, itemId, 4)).StatusCode.Should().Be(HttpStatusCode.OK);
        (await SeatOfAsync(c, table)).Should().Be(4);
    }

    [Fact]
    public async Task KitchenTickets_ExposeSeat()
    {
        var (c, table, orderId, itemId) = await SeatSetupAsync();
        (await SetSeatAsync(c, orderId, itemId, 2)).EnsureSuccessStatusCode();
        (await c.PostAsync($"/api/tables/{table}/dispatch", null)).EnsureSuccessStatusCode();
        var tickets = await c.GetFromJsonAsync<List<JsonElement>>("/api/kds/tickets");
        tickets!.Where(t => t.GetProperty("orderId").GetGuid() == orderId)
            .SelectMany(t => t.GetProperty("items").EnumerateArray())
            .Should().ContainSingle().Which.GetProperty("seatNumber").GetInt32().Should().Be(2);
    }

    [Fact]
    public async Task SetSeat_ThenDispatch_KitchenTicketHasNewSeat()
    {
        var (c, table, orderId, itemId) = await SeatSetupAsync();
        (await SetSeatAsync(c, orderId, itemId, 1)).EnsureSuccessStatusCode();
        (await SetSeatAsync(c, orderId, itemId, 2)).EnsureSuccessStatusCode();
        (await c.PostAsync($"/api/tables/{table}/dispatch", null)).EnsureSuccessStatusCode();
        using var scope = _factory.Services.CreateScope();
        var db = scope.ServiceProvider.GetRequiredService<AppDbContext>();
        (await db.KitchenTickets.Include(t => t.Items).Where(t => t.OrderId == orderId).SelectMany(t => t.Items).SingleAsync())
            .SeatNumber.Should().Be(2);
    }

    [Fact]
    public async Task SetSeat_Null_ClearsSeat()
    {
        var (c, table, orderId, itemId) = await SeatSetupAsync();
        (await SetSeatAsync(c, orderId, itemId, 4)).EnsureSuccessStatusCode();
        (await SetSeatAsync(c, orderId, itemId, null)).StatusCode.Should().Be(HttpStatusCode.OK);
        (await SeatOfAsync(c, table)).Should().BeNull();
    }

    [Fact]
    public async Task SetSeat_SentLine_Returns409()
    {
        var (c, table, orderId, itemId) = await SeatSetupAsync();
        (await c.PostAsync($"/api/tables/{table}/dispatch", null)).EnsureSuccessStatusCode();
        var resp = await SetSeatAsync(c, orderId, itemId, 2);
        resp.StatusCode.Should().Be(HttpStatusCode.Conflict);
        (await resp.Content.ReadFromJsonAsync<JsonElement>()).GetProperty("code").GetString().Should().Be("line_already_sent");
        (await SeatOfAsync(c, table)).Should().BeNull();
    }

    // Fenêtre de l'envoi : le ticket cuisine existe déjà, la ligne n'est pas encore marquée envoyée.
    [Fact]
    public async Task SetSeat_LineAlreadyOnKitchenTicket_Returns409()
    {
        var (c, table, orderId, itemId) = await SeatSetupAsync();
        using (var scope = _factory.Services.CreateScope())
        {
            await scope.ServiceProvider.GetRequiredService<IKitchenRoutingService>().SplitAndRouteOrderAsync(orderId);
        }

        (await SetSeatAsync(c, orderId, itemId, 2)).StatusCode.Should().Be(HttpStatusCode.Conflict);
        (await SeatOfAsync(c, table)).Should().BeNull();
    }

    [Fact]
    public async Task SetSeat_UnknownLine_Returns404()
    {
        var (c, _, orderId, _) = await SeatSetupAsync();
        (await SetSeatAsync(c, orderId, Guid.NewGuid(), 2)).StatusCode.Should().Be(HttpStatusCode.NotFound);
    }

    [Theory]
    [InlineData(0)]
    [InlineData(100)]
    public async Task SetSeat_OutOfRange_Returns400(int seat)
    {
        var (c, table, orderId, itemId) = await SeatSetupAsync();
        (await SetSeatAsync(c, orderId, itemId, seat)).StatusCode.Should().Be(HttpStatusCode.BadRequest);
        (await SeatOfAsync(c, table)).Should().BeNull();
    }

    [Fact]
    public async Task SetSeat_WaiterAllowed_AnonymousRefused()
    {
        var (c, _, orderId, itemId) = await SeatSetupAsync("Waiter");
        (await SetSeatAsync(_factory.CreateClient(), orderId, itemId, 3)).StatusCode.Should().Be(HttpStatusCode.Unauthorized);
        (await SetSeatAsync(c, orderId, itemId, 3)).StatusCode.Should().Be(HttpStatusCode.OK);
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

        (await SetSeatAsync(client, order.OrderId, order.Lines.Single(l => l.SeatNumber == 2).LineId, 1)).StatusCode.Should().Be(HttpStatusCode.OK);

        var after = await client.GetFromJsonAsync<ActiveTableOrderDto>($"/api/tables/{table}/order");
        after!.Lines.Should().HaveCount(2).And.OnlyContain(l => l.SeatNumber == 1 && l.Quantity == 1);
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
}
