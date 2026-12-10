using System;
using System.Linq;
using System.Threading.Tasks;
using FluentAssertions;
using Microsoft.EntityFrameworkCore;
using RestaurantPos.Domain.Entities;
using RestaurantPos.Domain.ValueObjects;
using RestaurantPos.Infrastructure.Persistence;
using RestaurantPos.Infrastructure.Services;
using Xunit;

namespace RestaurantPos.Infrastructure.Tests;

/// <summary>Cumul de l'exercice sur le Z (BOFiP § 170), signé en version 3.</summary>
public class FiscalYearTotalTests
{
    private const string Terminal = "T01";

    [Theory]
    [InlineData(1, 1500)]   // exercice civil : le Z de décembre 2025 n'est pas compté
    [InlineData(7, 2200)]   // exercice au 1er juillet : les trois Z sont dans l'exercice 2025-2026
    public async Task Z_CarriesTheFiscalYearTotal_AndSignsIt(int startMonth, long expected)
    {
        var db = new AppDbContext(new DbContextOptionsBuilder<AppDbContext>().UseSqlite(TestDb.Connection(Guid.NewGuid().ToString())).Options);
        db.RestaurantSettings.Add(new RestaurantSettings { ReceiptLanguage = "fr", KitchenTicketLanguage = "fr", FiscalYearStartMonth = startMonth });
        AddZ(db, 1, new DateTimeOffset(2025, 12, 20, 12, 0, 0, TimeSpan.Zero), 700);
        AddZ(db, 2, new DateTimeOffset(2026, 1, 5, 12, 0, 0, TimeSpan.Zero), 1000);
        db.FiscalReceipts.Add(new FiscalReceipt
        {
            TerminalId = Terminal, ReceiptNumber = "T01-000001", SequenceNumber = 1, CreatedAtUtc = new DateTimeOffset(2026, 1, 7, 12, 0, 0, TimeSpan.Zero),
            TotalTtcAmount = Money.FromCents(500), TotalHtAmount = Money.FromCents(500), TaxBreakdownJson = "{}",
        });
        await db.SaveChangesAsync();

        var z = await new NF525FiscalAuditService(db, new FiscalJournalService(db)).ExecuteDailyZClosureAsync(Terminal, Guid.NewGuid(), "Gérant");

        z.FiscalYearTotalCents.Should().Be(expected);
        var stored = db.DailyFiscalClosures.AsNoTracking().Single(c => c.ClosureSequence == 3);
        stored.HashVersion.Should().Be(3);
        FiscalHashing.ClosureHash(stored).Should().Be(stored.SignatureHash);
        stored.FiscalYearTotalCents = expected + 1;
        FiscalHashing.ClosureHash(stored).Should().NotBe(stored.SignatureHash, "le cumul de l'exercice est signé");
    }

    private static void AddZ(AppDbContext db, long sequence, DateTimeOffset start, long ttc) => db.DailyFiscalClosures.Add(new DailyFiscalClosure
    {
        TerminalId = Terminal, ClosureSequence = sequence, PeriodStartUtc = start, PeriodEndUtc = start.AddHours(12),
        TotalSalesTtc = Money.FromCents(ttc), TotalSalesHt = Money.FromCents(ttc), HashVersion = 2,
    });
}
