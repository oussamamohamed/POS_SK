using System.Net;
using FluentAssertions;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;
using RestaurantPos.Domain.Entities;
using RestaurantPos.Infrastructure.Persistence;
using Xunit;

namespace RestaurantPos.Api.Tests;

public class SalesCsvApiTests
{
    [Fact]
    public async Task Export_ReturnsCsvFile_AndLogsTheJetEvent()
    {
        using var factory = new PosApiApplicationFactory();
        var client = factory.CreateClient();
        client.DefaultRequestHeaders.Add("X-Test-Role", "FloorManager");

        // Dates inversées : remises en ordre dans le nom et dans le journal.
        var response = await client.GetAsync("/api/fiscal/sales-csv?from=2026-09-30&to=2026-09-01");

        response.StatusCode.Should().Be(HttpStatusCode.OK);
        response.Content.Headers.ContentType?.MediaType.Should().Be("text/csv");
        response.Content.Headers.ContentDisposition?.FileName.Should().Be("ventes-20260901-20260930.csv");

        using var scope = factory.Services.CreateScope();
        var db = scope.ServiceProvider.GetRequiredService<AppDbContext>();
        var jet = await db.JournalEntries.SingleAsync(j => j.EventType == JournalEventTypes.SalesCsvExported);
        jet.PayloadJson.Should().Be("""{"From":"2026-09-01","To":"2026-09-30","FileName":"ventes-20260901-20260930.csv"}""");
    }

    [Theory]
    [InlineData("/api/fiscal/sales-csv?from=2026-09-01")]
    [InlineData("/api/fiscal/sales-csv?from=hier&to=2026-09-01")]
    public async Task Export_RejectsAMissingOrUnreadableDate(string url)
    {
        using var factory = new PosApiApplicationFactory();
        var client = factory.CreateClient();
        client.DefaultRequestHeaders.Add("X-Test-Role", "FloorManager");

        (await client.GetAsync(url)).StatusCode.Should().Be(HttpStatusCode.BadRequest);
    }
}
