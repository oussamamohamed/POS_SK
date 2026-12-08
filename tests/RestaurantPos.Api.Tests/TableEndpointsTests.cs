using System;
using System.Collections.Generic;
using System.Linq;
using System.Net;
using System.Net.Http.Json;
using System.Text.Json;
using System.Threading.Tasks;
using FluentAssertions;
using RestaurantPos.Application.Common.Interfaces;
using RestaurantPos.Application.DTOs;
using RestaurantPos.Domain.Entities;
using Xunit;

namespace RestaurantPos.Api.Tests;

public class TableEndpointsTests : IClassFixture<PosApiApplicationFactory>
{
    private readonly PosApiApplicationFactory _factory;

    public TableEndpointsTests(PosApiApplicationFactory factory)
    {
        _factory = factory;
    }

    private HttpClient CreateAuthenticatedClient(string role = "Waiter")
    {
        var client = _factory.CreateClient();
        client.DefaultRequestHeaders.Add("X-Test-Role", role);
        return client;
    }

    [Fact]
    public async Task GetFloorPlan_Anonymous_IsRefused_AndAuthenticatedReturnsList()
    {
        (await _factory.CreateClient().GetAsync("/api/tables")).StatusCode.Should().Be(HttpStatusCode.Unauthorized);
        var client = CreateAuthenticatedClient();

        var response = await client.GetAsync("/api/tables");

        response.StatusCode.Should().Be(HttpStatusCode.OK);
        var tables = await response.Content.ReadFromJsonAsync<List<DiningTableDto>>();
        tables.Should().NotBeNull();
    }

    [Fact]
    public async Task CreateTable_WithValidData_ReturnsCreated()
    {
        var client = CreateAuthenticatedClient();
        var tableNumber = "T_NEW_" + Random.Shared.Next(1000, 9999);

        var req = new CreateTableRequest(tableNumber, 4, 150.0, 250.0);
        var response = await client.PostAsJsonAsync("/api/tables", req);

        response.StatusCode.Should().Be(HttpStatusCode.Created);
        var created = await response.Content.ReadFromJsonAsync<DiningTableDto>();
        created.Should().NotBeNull();
        created!.TableNumber.Should().Be(tableNumber);
        created.Capacity.Should().Be(4);
    }

    [Fact]
    public async Task CreateTable_WithEmptyTableNumber_ReturnsBadRequest()
    {
        var client = CreateAuthenticatedClient();

        var req = new CreateTableRequest("   ", 4, 0, 0);
        var response = await client.PostAsJsonAsync("/api/tables", req);

        response.StatusCode.Should().Be(HttpStatusCode.BadRequest);
    }

    [Fact]
    public async Task OpenTable_AndGetActiveOrder_Lifecycle()
    {
        var client = CreateAuthenticatedClient();
        var tableNumber = "T_ORD_" + Random.Shared.Next(1000, 9999);

        // 1. Before opening -> 404 NotFound
        var beforeResp = await client.GetAsync($"/api/tables/{tableNumber}/order");
        beforeResp.StatusCode.Should().Be(HttpStatusCode.NotFound);

        // 2. Open table -> 200 OK with ActiveOrderId
        var openReq = new OpenTableRequest("Serveur Marc", 3, Guid.NewGuid());
        var openResp = await client.PostAsJsonAsync($"/api/tables/{tableNumber}/open", openReq);
        openResp.StatusCode.Should().Be(HttpStatusCode.OK);
        var openedTable = await openResp.Content.ReadFromJsonAsync<DiningTableDto>();
        openedTable!.ActiveOrderId.Should().NotBeNull();

        // 3. Add items
        var addReq = new AddOrderItemsRequest(
        [
            new OrderItemInputDto(Guid.NewGuid(), "Entrecôte", 2, 22.00m, 10.0m, "HOT_KITCHEN", null)
        ]);
        var addResp = await client.PostAsJsonAsync($"/api/tables/{tableNumber}/items", addReq);
        addResp.StatusCode.Should().Be(HttpStatusCode.OK);

        // 4. Get active order -> 200 OK
        var orderResp = await client.GetAsync($"/api/tables/{tableNumber}/order");
        orderResp.StatusCode.Should().Be(HttpStatusCode.OK);
        var order = await orderResp.Content.ReadFromJsonAsync<ActiveTableOrderDto>();
        order!.TableNumber.Should().Be(tableNumber);
        order.Lines.Should().HaveCount(1);
        order.Lines[0].ProductName.Should().Be("Entrecôte");

        // 5. Dispatch order lines
        var dispatchResp = await client.PostAsync($"/api/tables/{tableNumber}/dispatch", null);
        dispatchResp.StatusCode.Should().Be(HttpStatusCode.OK);
    }

    [Fact]
    public async Task Dispatch_WithNonExistentTable_ReturnsNotFound()
    {
        var client = CreateAuthenticatedClient();

        var response = await client.PostAsync("/api/tables/UNKNOWN_TABLE_9999/dispatch", null);

        response.StatusCode.Should().Be(HttpStatusCode.NotFound);
    }

    private static OrderItemInputDto SeatLine(Guid productId, int? seat, string name = "Entrecôte") =>
        new OrderItemInputDto(productId, name, 1, 22.00m, 10.0m, "HOT_KITCHEN", null) with { SeatNumber = seat };

    private static async Task<ActiveTableOrderDto> AddAsync(HttpClient client, string table, params OrderItemInputDto[] items)
    {
        var resp = await client.PostAsJsonAsync($"/api/tables/{table}/items", new AddOrderItemsRequest([.. items]));
        resp.StatusCode.Should().Be(HttpStatusCode.OK);
        return (await resp.Content.ReadFromJsonAsync<ActiveTableOrderDto>())!;
    }

    [Fact]
    public async Task AddItems_WithSeat_ReturnsSeatOnLine()
    {
        var client = CreateAuthenticatedClient();
        var table = "T_SEAT_" + Random.Shared.Next(10000, 99999);

        var order = await AddAsync(client, table, SeatLine(Guid.NewGuid(), 2));

        order.Lines.Should().ContainSingle().Which.SeatNumber.Should().Be(2);
        var json = await client.GetStringAsync($"/api/tables/{table}/order");
        json.Should().Contain("\"seatNumber\":2");
    }

    [Fact]
    public async Task AddItems_WithoutSeat_LeavesSeatNull()
    {
        var client = CreateAuthenticatedClient();
        var table = "T_SEAT_" + Random.Shared.Next(10000, 99999);
        var body = new { items = new[] { new { productId = Guid.NewGuid(), productName = "Café", quantity = 1, unitPrice = 2.0m, taxRatePercent = 10.0m } } };

        var resp = await client.PostAsJsonAsync($"/api/tables/{table}/items", body);

        resp.StatusCode.Should().Be(HttpStatusCode.OK);
        var order = await resp.Content.ReadFromJsonAsync<ActiveTableOrderDto>();
        order!.Lines.Should().ContainSingle().Which.SeatNumber.Should().BeNull();
    }

    [Theory]
    [InlineData(0)]
    [InlineData(100)]
    [InlineData(-1)]
    public async Task AddItems_SeatOutOfRange_Returns400(int seat)
    {
        var client = CreateAuthenticatedClient();
        var table = "T_SEAT_" + Random.Shared.Next(10000, 99999);

        var resp = await client.PostAsJsonAsync($"/api/tables/{table}/items", new AddOrderItemsRequest([SeatLine(Guid.NewGuid(), seat)]));

        resp.StatusCode.Should().Be(HttpStatusCode.BadRequest);
    }

    [Fact]
    public async Task AddItems_SameProductTwoSeats_KeepsTwoLines()
    {
        var client = CreateAuthenticatedClient();
        var table = "T_SEAT_" + Random.Shared.Next(10000, 99999);
        var productId = Guid.NewGuid();

        await AddAsync(client, table, SeatLine(productId, 1));
        var order = await AddAsync(client, table, SeatLine(productId, 2));

        order.Lines.Should().HaveCount(2);
        order.Lines.Select(l => l.SeatNumber).Should().BeEquivalentTo(new int?[] { 1, 2 });
        order.Lines.Should().OnlyContain(l => l.Quantity == 1);
    }

    [Fact]
    public async Task AddItems_SameProductSameSeat_Merges()
    {
        var client = CreateAuthenticatedClient();
        var table = "T_SEAT_" + Random.Shared.Next(10000, 99999);
        var productId = Guid.NewGuid();

        await AddAsync(client, table, SeatLine(productId, 1));
        var order = await AddAsync(client, table, SeatLine(productId, 1));

        var line = order.Lines.Should().ContainSingle().Subject;
        line.Quantity.Should().Be(2);
        line.SeatNumber.Should().Be(1);
    }
}
