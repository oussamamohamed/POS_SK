using FluentAssertions;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;
using RestaurantPos.Infrastructure.Persistence;
using RestaurantPos.Infrastructure.Services;
using Xunit;

namespace RestaurantPos.Api.Tests.DaySimulation;

/// <summary>
/// Reçus figés de la journée simulée : une fois un reçu émis, remise, offert et changement de mode sont refusés (409 <c>order_locked_by_receipt</c>,
/// X inchangé) ; tous les reçus du jour portent leurs lignes, leur en-tête et une signature version 2 que l'on recalcule.
/// </summary>
public class DayFrozenReceiptTests(DayFixture day) : IClassFixture<DayFixture>
{
    [Fact]
    public void AfterTheFirstReceipt_DiscountCompAndDestinationAreRefusedWithoutChangingTheX()
    {
        var expected = day.Scenario.Operations.Where(o => o.LockAttempts is { Count: > 0 }).SelectMany(o => o.LockAttempts!.Select(a => (Ref: o.Ref!, Action: a))).ToList();
        expected.Should().HaveCount(9, "v29 : 3 tentatives, v30 : 2, p4 : 3, p6 : 1 (ligne épuisée)");
        day.Run.LockAttempts.Select(a => (a.Ref, a.Action)).Should().Equal(expected);
        foreach (var attempt in day.Run.LockAttempts)
        {
            string because = $"{attempt.Ref}, {attempt.Action}";
            attempt.Status.Should().Be(409, because);
            attempt.Code.Should().Be(attempt.Action == "exhausted" ? "line_exhausted" : "order_locked_by_receipt", because);
            Stable(attempt.XAfter).Should().Be(Stable(attempt.XBefore), $"{because} : le X ne bouge pas");
        }
    }

    /// <summary>Le X sans la fin de période (l'heure de la requête).</summary>
    private static string Stable(System.Text.Json.JsonElement x) =>
        string.Join("|", x.EnumerateObject().Where(p => p.Name != "periodEndUtc").Select(p => p.Value.GetRawText()));

    [Fact]
    public async Task EveryReceiptOfTheDay_IsVersion2WithItsLinesAndASignatureThatRecomputes()
    {
        using var scope = day.Factory.Services.CreateScope();
        var db = scope.ServiceProvider.GetRequiredService<AppDbContext>();
        var receipts = await db.FiscalReceipts.AsNoTracking().Include(r => r.Tenders).Include(r => r.Lines).AsSplitQuery().ToListAsync();
        receipts.Should().NotBeEmpty();
        foreach (var r in receipts)
        {
            string because = r.ReceiptNumber;
            r.HashVersion.Should().Be(4, because);
            r.ContextJson.Should().NotBeNullOrEmpty(because);
            FiscalHashing.ReceiptHash(r).Should().Be(r.SignatureHash, $"{because} : la signature se recalcule depuis le reçu, ses règlements et ses lignes");
            if (r.VoidedReceiptId is not null)
            {
                continue; // un reçu d'annulation est le miroir négatif de l'original
            }

            r.Lines.Sum(l => l.CoveredTtcCents).Should().Be(r.TotalTtcAmount.AmountInCents, $"{because} : Σ part payée TTC = total du reçu");
            r.Lines.Sum(l => l.CoveredHtCents).Should().Be(r.TotalHtAmount.AmountInCents, $"{because} : Σ part payée HT = HT du reçu");
            r.Lines.Select(l => l.LineNumber).Order().Should().Equal(Enumerable.Range(1, r.Lines.Count), $"{because} : lignes numérotées de 1");
        }

        receipts.Count(r => r.VoidedReceiptId is null && r.Lines.Count > 0).Should().BeGreaterThan(50, "la journée porte des dizaines de reçus avec lignes");
    }
}
