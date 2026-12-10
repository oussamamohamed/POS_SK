using System;
using System.Linq;
using System.Threading.Tasks;
using FluentAssertions;
using Microsoft.EntityFrameworkCore;
using RestaurantPos.Application.Common.Interfaces;
using RestaurantPos.Domain.Entities;
using RestaurantPos.Domain.ValueObjects;
using RestaurantPos.Infrastructure.Payments;
using RestaurantPos.Infrastructure.Persistence;
using RestaurantPos.Infrastructure.Printing;
using RestaurantPos.Infrastructure.Services;
using Xunit;

namespace RestaurantPos.Infrastructure.Tests;

/// <summary>BOFiP § 150 : un reçu dont le paiement est fictif doit le dire.</summary>
public class SimulationReceiptTests
{
    private const string Banner = "SIMULATION — TICKET FACTICE";

    private static async Task<(AppDbContext Db, Order Order, FiscalReceipt Receipt)> PayAsync(ICardTerminal? terminal, PaymentMethod method)
    {
        var db = new AppDbContext(new DbContextOptionsBuilder<AppDbContext>().UseSqlite(TestDb.Connection(Guid.NewGuid().ToString())).Options);
        var order = new Order { TableNumber = "T1" };
        order.Items.Add(new OrderItem { ProductId = Guid.NewGuid(), ProductName = "Plat", Quantity = 1, UnitPrice = Money.FromCents(1000), TaxRatePercent = 10m });
        db.Orders.Add(order);
        await db.SaveChangesAsync();
        var checkout = new CheckoutPaymentService(db, new NF525FiscalAuditService(db), cardTerminal: terminal);
        (await checkout.ProcessPaymentTendersAsync(order.Id, "T01", [new PaymentTenderRequest(method, 1000, 1000)])).IsSuccess.Should().BeTrue();
        var receipt = await db.FiscalReceipts.Include(r => r.Lines).Include(r => r.Tenders).SingleAsync();
        return (db, order, receipt);
    }

    private static bool HasBanner(FiscalReceipt receipt, Order order) =>
        TicketDocumentBuilder.Receipt(receipt, order, "fr").Lines.OfType<TicketText>().Any(l => l.Text == Banner);

    [Fact]
    public async Task CardOnSimulator_IsMarked_SignedAndPrinted_AndTheVoidKeepsTheMention()
    {
        var (db, order, receipt) = await PayAsync(new SimulatorCardTerminal(), PaymentMethod.CreditCard);

        receipt.ContextJson.Should().Contain("\"simulation\":true");
        receipt.SignatureHash.Should().Be(FiscalHashing.ReceiptHash(receipt));
        HasBanner(receipt, order).Should().BeTrue();

        var checkout = new CheckoutPaymentService(db, new NF525FiscalAuditService(db), cardTerminal: new SimulatorCardTerminal());
        (await checkout.VoidReceiptAsync(receipt.Id, "T01", Guid.NewGuid())).IsSuccess.Should().BeTrue();
        var voided = await db.FiscalReceipts.Include(r => r.Lines).Include(r => r.Tenders).SingleAsync(r => r.VoidedReceiptId == receipt.Id);
        HasBanner(voided, order).Should().BeTrue();
    }

    [Fact]
    public async Task SimulatedSale_IsOutOfTheFec_AndSetApartOnTheReport()
    {
        // SQLite réel : InMemory accepte des requêtes que SQLite refuse (comparaison de DateTimeOffset en SQL).
        using var connection = new Microsoft.Data.Sqlite.SqliteConnection("DataSource=:memory:");
        await connection.OpenAsync();
        using var db = new AppDbContext(new DbContextOptionsBuilder<AppDbContext>().UseSqlite(connection).Options);
        await db.Database.EnsureCreatedAsync();
        async Task PayAsync(string table, ICardTerminal? terminal, PaymentMethod method, long cents)
        {
            var order = new Order { TableNumber = table };
            order.Items.Add(new OrderItem { ProductId = Guid.NewGuid(), ProductName = "Plat", Quantity = 1, UnitPrice = Money.FromCents(cents), TaxRatePercent = 10m });
            db.Orders.Add(order);
            await db.SaveChangesAsync();
            var checkout = new CheckoutPaymentService(db, new NF525FiscalAuditService(db), cardTerminal: terminal);
            (await checkout.ProcessPaymentTendersAsync(order.Id, "T01", [new PaymentTenderRequest(method, cents, cents)])).IsSuccess.Should().BeTrue();
        }
        await PayAsync("T1", new SimulatorCardTerminal(), PaymentMethod.CreditCard, 1000);
        await PayAsync("T2", null, PaymentMethod.Cash, 2500);
        var start = DateTimeOffset.UtcNow.AddHours(-1);
        var end = DateTimeOffset.UtcNow.AddHours(1);

        var fec = System.Text.Encoding.UTF8.GetString((await new FecExportService(db).GenerateFecAsync(new RestaurantPos.Application.DTOs.FecExportRequest(start, end))).FileBytes);
        fec.Should().Contain("T01-000002").And.NotContain("T01-000001");

        var activity = (await new ReportPrintDataService(db).BuildAsync("POS_MAIN_TERM", start, end)).Activity!;
        activity.SimulationCount.Should().Be(1);
        activity.SimulationCents.Should().Be(1000);
    }

    [Theory]
    [InlineData("sk_test_abc", true)]
    [InlineData("rk_test_abc", true)]
    [InlineData("sk_live_abc", false)]
    [InlineData("rk_live_abc", false)]
    public async Task StripeTestKey_IsMarked_LiveKeyIsNot(string key, bool marked)
    {
        var stripe = new StripeCardTerminal(new System.Net.Http.HttpClient(), "tmr_1", StripeCardTerminal.IsTestKey(key));
        var (_, order, receipt) = await PayAsync(stripe, PaymentMethod.CreditCard);

        receipt.ContextJson!.Contains("\"simulation\":true", StringComparison.Ordinal).Should().Be(marked);
        HasBanner(receipt, order).Should().Be(marked);
    }

    [Theory]
    [InlineData(true, PaymentMethod.Cash)]
    [InlineData(false, PaymentMethod.CreditCard)]
    public async Task RealPayments_AreNotMarked(bool simulator, PaymentMethod method)
    {
        var (_, order, receipt) = await PayAsync(simulator ? new SimulatorCardTerminal() : null, method);

        // Le champ reste absent : le texte signé des reçus ordinaires ne change pas.
        receipt.ContextJson.Should().NotContain("simulation");
        HasBanner(receipt, order).Should().BeFalse();
    }
}
