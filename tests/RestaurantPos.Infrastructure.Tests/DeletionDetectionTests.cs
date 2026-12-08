using System;
using System.Linq;
using System.Threading.Tasks;
using FluentAssertions;
using Microsoft.Data.Sqlite;
using Microsoft.EntityFrameworkCore;
using RestaurantPos.Application.Common.Interfaces;
using RestaurantPos.Domain.Entities;
using RestaurantPos.Domain.ValueObjects;
using RestaurantPos.Infrastructure.Persistence;
using RestaurantPos.Infrastructure.Services;
using Xunit;

namespace RestaurantPos.Infrastructure.Tests;

/// <summary>Suppressions faites directement en base (SQL), que les chaînes seules ne voient pas.</summary>
public sealed class DeletionDetectionTests : IDisposable
{
    private readonly SqliteConnection _connection = new("DataSource=:memory:");
    private readonly AppDbContext _db;

    public DeletionDetectionTests()
    {
        _connection.Open();
        _db = new AppDbContext(new DbContextOptionsBuilder<AppDbContext>().UseSqlite(_connection).Options);
        _db.Database.EnsureCreated();
    }

    public void Dispose()
    {
        _db.Dispose();
        _connection.Dispose();
    }

    private async Task<CheckoutResult> SellAsync()
    {
        var order = new Order { TableNumber = "T1" };
        order.Items.Add(new OrderItem { ProductId = Guid.NewGuid(), ProductName = "Plat", Quantity = 1, UnitPrice = Money.FromCents(1000), TaxRatePercent = 10m });
        _db.Orders.Add(order);
        await _db.SaveChangesAsync();
        var checkout = new CheckoutPaymentService(_db, new NF525FiscalAuditService(_db));
        var result = await checkout.ProcessPaymentTendersAsync(order.Id, "T01", [new PaymentTenderRequest(PaymentMethod.Cash, 1000, 1000)]);
        result.IsSuccess.Should().BeTrue();
        return result;
    }

    private async Task CloseDayAsync() => await new NF525FiscalAuditService(_db).ExecuteDailyZClosureAsync("T01", Guid.NewGuid(), "Gérant");

    /// <summary>Deux ventes, une Z, une troisième vente non clôturée.</summary>
    private async Task SeedDayAsync()
    {
        await SellAsync();
        await SellAsync();
        await CloseDayAsync();
        await SellAsync();
    }

    private async Task<FiscalVerificationResultDto> VerifyAfterAsync(params string[] statements)
    {
        foreach (var sql in statements)
        {
#pragma warning disable EF1002 // SQL constant du test
            (await _db.Database.ExecuteSqlRawAsync(sql)).Should().BePositive(sql);
#pragma warning restore EF1002
        }

        _db.ChangeTracker.Clear();
        return await new FiscalChainVerificationService(_db).VerifyAllChainsAsync();
    }

    private static string? Kind(FiscalVerificationResultDto result, string chain) =>
        result.Chains.FirstOrDefault(c => c.Chain == chain && !c.IsValid)?.Break?.Kind;

    private const string DeleteLastReceipt = "DELETE FROM FiscalReceipts WHERE SequenceNumber = (SELECT MAX(SequenceNumber) FROM FiscalReceipts)";

    [Fact]
    public async Task EachReceipt_IsJournaled_AndUntouchedDayIsValid()
    {
        await SeedDayAsync();

        var result = await new FiscalChainVerificationService(_db).VerifyAllChainsAsync();

        result.IsValid.Should().BeTrue();
        (await _db.JournalEntries.CountAsync(j => j.EventType == JournalEventTypes.ReceiptIssued)).Should().Be(3);
    }

    // Un par vente : ils noieraient le journal du jour, réservé aux événements à surveiller.
    [Fact]
    public async Task DailyJournal_HidesReceiptEntries()
    {
        await SeedDayAsync();

        var journal = await new FinancialDashboardService(_db).GetJournalAsync(DateTimeOffset.UtcNow.AddDays(-1));

        journal.Select(e => e.EventType).Should().Equal(JournalEventTypes.ZClosure);
    }

    [Fact]
    public async Task DeletedLastReceipt_IsDetected()
    {
        await SeedDayAsync();

        Kind(await VerifyAfterAsync(DeleteLastReceipt), "receipts").Should().Be("missing_receipt");
    }

    [Fact]
    public async Task AllReceiptsDeleted_IsDetected()
    {
        await SellAsync();

        Kind(await VerifyAfterAsync("DELETE FROM FiscalReceipts"), "receipts").Should().Be("missing_receipt");
    }

    [Fact]
    public async Task AllZClosuresDeleted_IsDetected()
    {
        await SeedDayAsync();

        Kind(await VerifyAfterAsync("DELETE FROM DailyFiscalClosures"), "z_closures").Should().Be("missing_closure");
    }

    [Fact]
    public async Task DeletedLastJournalEntry_IsDetected()
    {
        await SeedDayAsync();

        Kind(await VerifyAfterAsync("DELETE FROM JournalEntries WHERE ChainSequence = (SELECT MAX(ChainSequence) FROM JournalEntries)"), "journal")
            .Should().Be("missing_journal_entry");
    }

    // Base antérieure à RECEIPT_ISSUED : seul le total de la Z trahit la suppression d'un reçu clôturé.
    [Fact]
    public async Task ClosedReceiptDeleted_WithoutItsJournalEntries_IsDetectedByZTotal()
    {
        await SeedDayAsync();

        var result = await VerifyAfterAsync(
            $"DELETE FROM JournalEntries WHERE EventType = '{JournalEventTypes.ReceiptIssued}'",
            "DELETE FROM FiscalReceipts WHERE SequenceNumber = 2");

        Kind(result, "z_closures").Should().Be("total_mismatch");
    }

    // Base mise à jour : les reçus écrits avant la mise à jour n'ont pas d'entrée et ne doivent rien déclencher.
    [Fact]
    public async Task ReceiptsOlderThanTheFirstJournaledOne_AreNotReported()
    {
        await SellAsync();
        await _db.Database.ExecuteSqlRawAsync("DELETE FROM JournalEntries");
        _db.ChangeTracker.Clear();
        await SellAsync();

        (await new FiscalChainVerificationService(_db).VerifyAllChainsAsync()).IsValid.Should().BeTrue();
    }

    [Fact]
    public async Task VoidReceipt_IsJournaled()
    {
        var sale = await SellAsync();
        var original = await _db.FiscalReceipts.SingleAsync(r => r.ReceiptNumber == sale.ReceiptNumber);
        var checkout = new CheckoutPaymentService(_db, new NF525FiscalAuditService(_db));

        (await checkout.VoidReceiptAsync(original.Id, "T01", Guid.NewGuid())).IsSuccess.Should().BeTrue();

        (await _db.JournalEntries.CountAsync(j => j.EventType == JournalEventTypes.ReceiptIssued)).Should().Be(2);
        Kind(await VerifyAfterAsync(DeleteLastReceipt), "receipts").Should().Be("missing_receipt");
    }
}
