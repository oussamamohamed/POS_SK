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

public sealed class FiscalAppendOnlyTests
{
    [Fact]
    public async Task Update_AndDelete_OfFiscalRows_AreRefusedBySql_WhileSalesStillWork()
    {
        using var connection = new SqliteConnection("DataSource=:memory:");
        await connection.OpenAsync();
        using var db = new AppDbContext(new DbContextOptionsBuilder<AppDbContext>().UseSqlite(connection).Options);
        await db.Database.EnsureCreatedAsync();
        foreach (var statement in FiscalSchema.Statements) await db.Database.ExecuteSqlRawAsync(statement);

        var order = new Order { TableNumber = "T1" };
        order.Items.Add(new OrderItem { ProductId = Guid.NewGuid(), ProductName = "Plat", Quantity = 1, UnitPrice = Money.FromCents(1000), TaxRatePercent = 10m });
        db.Orders.Add(order);
        await db.SaveChangesAsync();

        // Vente, annulation et Z n'écrivent qu'en ajout : rien ne doit buter sur les triggers.
        var audit = new NF525FiscalAuditService(db);
        var checkout = new CheckoutPaymentService(db, audit);
        (await checkout.ProcessPaymentTendersAsync(order.Id, "T01", [new PaymentTenderRequest(PaymentMethod.Cash, 1000, 1000)])).IsSuccess.Should().BeTrue();
        var sale = await db.FiscalReceipts.AsNoTracking().SingleAsync();
        (await checkout.VoidReceiptAsync(sale.Id, "T01", Guid.NewGuid())).IsSuccess.Should().BeTrue();
        await audit.ExecuteDailyZClosureAsync("T01", Guid.NewGuid(), "Gérant");
        var period = new FiscalPeriodClosure { TerminalId = "T01", PeriodKey = "2026-12", PeriodType = FiscalPeriodType.Monthly, ClosureSequence = 1 };
        db.PeriodClosures.Add(period);
        db.FiscalArchives.Add(new FiscalArchive { PeriodClosureId = period.Id, ArchiveSequence = 1, PeriodKey = "2026-12", FileName = "a.zip", FileSha256 = "0" });
        await db.SaveChangesAsync();

        foreach (var table in new[] { "FiscalReceipts", "FiscalReceiptLines", "PaymentTenders", "DailyFiscalClosures", "PeriodClosures", "FiscalArchives", "JournalEntries" })
        {
            foreach (var sql in new[] { $"UPDATE {table} SET Id = Id", $"DELETE FROM {table}" })
            {
#pragma warning disable EF1002 // SQL constant du test
                var statement = () => db.Database.ExecuteSqlRawAsync(sql);
#pragma warning restore EF1002
                (await statement.Should().ThrowAsync<Exception>(sql)).Which.ToString().Should().Contain("fiscal_append_only");
            }
        }

        db.ChangeTracker.Clear();
        (await new FiscalChainVerificationService(db).VerifyAllChainsAsync()).Chains
            .Where(c => c.Chain is "receipts" or "journal").Should().OnlyContain(c => c.IsValid);
    }
}
