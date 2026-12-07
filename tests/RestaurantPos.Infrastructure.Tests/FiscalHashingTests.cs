using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using FluentAssertions;
using RestaurantPos.Domain.Entities;
using RestaurantPos.Domain.ValueObjects;
using RestaurantPos.Infrastructure.Services;
using Xunit;

namespace RestaurantPos.Infrastructure.Tests;

public class FiscalHashingTests
{
    private static string LegacyCompute(
        string previousHash,
        string terminalId,
        long sequenceNumber,
        long amountCents,
        DateTimeOffset timestampUtc,
        string taxBreakdownJson)
    {
        string rawData = $"{previousHash}|{terminalId}|{sequenceNumber}|{amountCents}|{timestampUtc:O}|{taxBreakdownJson}";
        byte[] bytes = Encoding.UTF8.GetBytes(rawData);
        byte[] hashBytes = SHA256.HashData(bytes);
        return Convert.ToHexString(hashBytes);
    }

    [Fact]
    public void ComputeReceiptHash_MatchesLegacyImplementation_Exactly()
    {
        var timestamp = new DateTimeOffset(2026, 9, 30, 14, 30, 0, TimeSpan.Zero);
        string prevHash = NF525FiscalAuditService.GenesisHash;
        string terminalId = "POS_MAIN_TERM";
        long seq = 42;
        long amountCents = 12500;
        string taxJson = "{\"10\":1250,\"20\":2500}";

        string expected = LegacyCompute(prevHash, terminalId, seq, amountCents, timestamp, taxJson);
        string actual = FiscalHashing.ComputeReceiptHash(prevHash, terminalId, seq, amountCents, timestamp, taxJson);

        actual.Should().Be(expected);
    }

    [Fact]
    public void ComputeClosureHash_MatchesLegacyZCalculation()
    {
        var timestamp = new DateTimeOffset(2026, 9, 30, 23, 59, 59, TimeSpan.Zero);
        string prevHash = NF525FiscalAuditService.GenesisHash;
        string terminalId = "T01";
        long seq = 1;
        long totalSalesTtc = 450000;
        string taxJson = JsonSerializer.Serialize(new Dictionary<string, long> { ["10"] = 45000 });

        string expected = LegacyCompute(prevHash, terminalId, seq, totalSalesTtc, timestamp, taxJson);
        string actual = FiscalHashing.ComputeReceiptHash(prevHash, terminalId, seq, totalSalesTtc, timestamp, taxJson);

        actual.Should().Be(expected);
    }

    [Fact]
    public void ComputeSha256_WithLowercase_ReturnsValidLowercaseHex()
    {
        string raw = "hello|world";
        string hash = FiscalHashing.ComputeSha256(raw, lowerCase: true);

        hash.Should().MatchRegex("^[0-9a-f]{64}$");
        hash.Should().Be(FiscalHashing.ComputeSha256(raw, lowerCase: false).ToLowerInvariant());
    }

    private static FiscalReceipt V2Receipt()
    {
        var receipt = new FiscalReceipt
        {
            TerminalId = "T01", ReceiptNumber = "T01-000001", OrderId = Guid.Parse("11111111-2222-3333-4444-555555555555"), SequenceNumber = 1,
            TotalTtcAmount = Money.FromCents(1500), TotalHtAmount = Money.FromCents(1364), TaxBreakdownJson = "{\"10\":136}",
            HtBreakdownJson = "{\"10\":1364}", PreviousSignatureHash = NF525FiscalAuditService.GenesisHash,
            CreatedAtUtc = new DateTimeOffset(2026, 12, 5, 12, 0, 0, TimeSpan.Zero), HashVersion = 2, ContextJson = "{\"tableNumber\":\"T1\"}",
        };
        receipt.Tenders.Add(new PaymentTender { Method = PaymentMethod.Cash, Amount = Money.FromCents(1500), Tendered = Money.FromCents(2000), ChangeGiven = Money.FromCents(500) });
        receipt.Lines.Add(new FiscalReceiptLine
        {
            LineNumber = 1, OrderItemId = Guid.Parse("aaaaaaaa-0000-0000-0000-000000000001"), Label = "é:|\n", Quantity = 1, UnitPriceCents = 1500,
            TaxRatePercent = 10.0m, LineTtcCents = 1500, LineHtCents = 1364, CoveredTtcCents = 1500, CoveredHtCents = 1364,
        });
        return receipt;
    }

    [Fact]
    public void Canonical_PrefixesUtf8ByteLength()
    {
        string canonical = FiscalHashing.ReceiptCanonicalV2(V2Receipt());
        canonical.Should().StartWith("1:2");
        canonical.Should().Contain("3:T01").And.Contain("5:é:|\n").And.Contain("2:10");
    }

    [Theory]
    [InlineData("paidQuantity")]
    [InlineData("sharedBy")]
    public void ReceiptHash_Version3_ChangesWhenPaidQuantityOrSharedByChange(string field)
    {
        var v3 = V2Receipt();
        v3.HashVersion = 3;
        string before = FiscalHashing.ReceiptHash(v3);
        if (field == "paidQuantity") v3.Lines[0].PaidQuantity = 1; else v3.Lines[0].SharedBy = 3;
        FiscalHashing.ReceiptHash(v3).Should().NotBe(before);
        FiscalHashing.ReceiptCanonicalV3(V2Receipt()).Should().StartWith("1:3").And.EndWith("1:01:1");
    }

    [Fact]
    public void V4_SignsTheLineDiscountAmount()
    {
        var plain = V2Receipt();
        plain.HashVersion = 4;
        var discounted = V2Receipt();
        discounted.HashVersion = 4;
        discounted.Lines[0].DiscountAmountCents = 200;
        FiscalHashing.ReceiptHash(discounted).Should().NotBe(FiscalHashing.ReceiptHash(plain));
        string v3 = FiscalHashing.ReceiptCanonicalV3(discounted);
        FiscalHashing.ReceiptCanonicalV4(discounted).Should().Be("1:4" + v3[3..] + "3:200");
    }

    [Fact]
    public void V3_ReceiptStillVerifiesWithItsFormula()
    {
        var r = V2Receipt();
        r.HashVersion = 3;
        string before = FiscalHashing.ReceiptHash(r);
        r.Lines[0].DiscountAmountCents = 200;
        FiscalHashing.ReceiptHash(r).Should().Be(before).And.Be(FiscalHashing.ComputeSha256(FiscalHashing.ReceiptCanonicalV3(r)));
    }

    [Fact]
    public void ReceiptHash_Version2_IgnoresPaidQuantityAndSharedBy()
    {
        var r = V2Receipt();
        string before = FiscalHashing.ReceiptHash(r);
        r.Lines[0].PaidQuantity = 2;
        r.Lines[0].SharedBy = 5;
        FiscalHashing.ReceiptHash(r).Should().Be(before);
    }

    [Fact]
    public void ReceiptHash_Version1_Unchanged()
    {
        var r = V2Receipt();
        r.HashVersion = 1;
        FiscalHashing.ReceiptHash(r).Should().Be(FiscalHashing.ComputeReceiptHash(
            r.PreviousSignatureHash, r.TerminalId, r.SequenceNumber, 1500, r.CreatedAtUtc, r.TaxBreakdownJson));
    }

    [Theory]
    [InlineData("tenderMethod")]
    [InlineData("tenderAmount")]
    [InlineData("label")]
    [InlineData("quantity")]
    [InlineData("covered")]
    [InlineData("ht")]
    [InlineData("number")]
    [InlineData("order")]
    [InlineData("context")]
    public void EveryField_ChangesHash(string field)
    {
        string before = FiscalHashing.ReceiptHash(V2Receipt());
        var r = V2Receipt();
        switch (field)
        {
            case "tenderMethod": r.Tenders[0].Method = PaymentMethod.CreditCard; break;
            case "tenderAmount": r.Tenders[0].Amount = Money.FromCents(1499); break;
            case "label": r.Lines[0].Label = "autre"; break;
            case "quantity": r.Lines[0].Quantity = 2; break;
            case "covered": r.Lines[0].CoveredTtcCents = 1; break;
            case "ht": r.TotalHtAmount = Money.FromCents(1); break;
            case "number": r.ReceiptNumber += "-X"; break;
            case "order": r.OrderId = Guid.Empty; break;
            default: r.ContextJson = "{}"; break;
        }

        FiscalHashing.ReceiptHash(r).Should().NotBe(before);
    }

    [Fact]
    public void ClosureHash_CoversPerpetualTotalAndTenders()
    {
        static DailyFiscalClosure Z() => new() { TerminalId = "T01", ClosureSequence = 1, PerpetualGrandTotalCents = 100, TenderTotalsJson = "{\"Cash\":100}", HashVersion = 2 };
        string before = FiscalHashing.ClosureHash(Z());
        var total = Z();
        total.PerpetualGrandTotalCents = 1;
        var tenders = Z();
        tenders.TenderTotalsJson = "{}";
        FiscalHashing.ClosureHash(total).Should().NotBe(before);
        FiscalHashing.ClosureHash(tenders).Should().NotBe(before);
    }
}
