using System.Text;
using System.Linq;
using System.Globalization;
using System;
using System.Collections.Generic;
using System.IO;
using System.IO.Compression;
using System.Security.Cryptography;
using System.Text.Json;
using System.Threading.Tasks;
using FluentAssertions;
using Microsoft.EntityFrameworkCore;
using RestaurantPos.Application.Common.Interfaces;
using RestaurantPos.Domain.Entities;
using RestaurantPos.Domain.ValueObjects;
using RestaurantPos.Infrastructure.Persistence;
using RestaurantPos.Infrastructure.Services;
using Xunit;

namespace RestaurantPos.Infrastructure.Tests;

public class FiscalArchiveServiceTests : IDisposable
{
    private readonly string _tempDirectory;

    public FiscalArchiveServiceTests()
    {
        _tempDirectory = Path.Combine(Path.GetTempPath(), "pos_test_archives_" + Guid.NewGuid());
        Directory.CreateDirectory(_tempDirectory);
    }

    public void Dispose()
    {
        try
        {
            if (Directory.Exists(_tempDirectory))
            {
                Directory.Delete(_tempDirectory, true);
            }
        }
        catch
        {
            // Ignore cleanup failure
        }
        GC.SuppressFinalize(this);
    }

    private static AppDbContext CreateInMemoryDbContext()
    {
        var options = new DbContextOptionsBuilder<AppDbContext>()
            .UseSqlite(TestDb.Connection(Guid.NewGuid().ToString()))
            .Options;
        return new AppDbContext(options);
    }

    private static FiscalPeriodClosure SeedPeriodClosure(
        AppDbContext db,
        string terminalId = "POS_MAIN_TERM",
        string periodKey = "2026-08",
        FiscalPeriodType periodType = FiscalPeriodType.Monthly)
    {
        var start = new DateTimeOffset(2026, 8, 1, 0, 0, 0, TimeSpan.Zero);
        var end = new DateTimeOffset(2026, 8, 31, 23, 59, 59, TimeSpan.Zero);

        var closure = new FiscalPeriodClosure
        {
            TerminalId = terminalId,
            PeriodType = periodType,
            PeriodKey = periodKey,
            ClosureSequence = 1,
            PeriodStartUtc = start,
            PeriodEndUtc = end,
            TotalTtcAmount = Money.FromCents(10000),
            TotalHtAmount = Money.FromCents(8500),
            TaxesSummaryJson = "{}",
            TenderTotalsJson = "{}",
            PerpetualGrandTotalCents = 10000,
            DailyClosureCount = 2,
            PreviousSignatureHash = NF525FiscalAuditService.GenesisHash,
            SignatureHash = "SIG_PERIOD_1",
            SealedByUserId = Guid.NewGuid(),
            SealedByUserName = "Manager"
        };

        db.PeriodClosures.Add(closure);

        db.FiscalReceipts.Add(new FiscalReceipt
        {
            TerminalId = terminalId,
            ReceiptNumber = "REC-001",
            OrderId = Guid.NewGuid(),
            SequenceNumber = 1,
            CreatedAtUtc = start.AddDays(5),
            TotalTtcAmount = Money.FromCents(5000),
            TotalHtAmount = Money.FromCents(4500),
            TaxBreakdownJson = "{}",
            SignatureHash = "SIG_REC_1",
            PreviousSignatureHash = NF525FiscalAuditService.GenesisHash
        });

        db.DailyFiscalClosures.Add(new DailyFiscalClosure
        {
            TerminalId = terminalId,
            ClosureSequence = 1,
            PeriodStartUtc = start.AddDays(5),
            PeriodEndUtc = start.AddDays(5).AddHours(12),
            TotalSalesTtc = Money.FromCents(5000),
            TotalSalesHt = Money.FromCents(4500),
            TaxesSummaryJson = "{}",
            TenderTotalsJson = "{}",
            PerpetualGrandTotalCents = 5000,
            SignatureHash = "SIG_Z_1"
        });

        db.SaveChanges();
        return closure;
    }

    [Fact]
    public async Task CreateArchive_GeneratesZipWith6FilesAndValidManifest()
    {
        using var db = CreateInMemoryDbContext();
        var journal = new FiscalJournalService(db);
        var archiveService = new FiscalArchiveService(db, journal, archivesDirectory: _tempDirectory);

        var closure = SeedPeriodClosure(db);
        var userId = Guid.NewGuid();

        var result = await archiveService.CreateArchiveAsync(closure.Id, userId);

        result.Should().NotBeNull();
        result.PeriodClosureId.Should().Be(closure.Id);
        result.PeriodKey.Should().Be("2026-08");
        result.PeriodType.Should().Be(FiscalPeriodType.Monthly);
        result.ArchiveSequence.Should().Be(1);
        result.PreviousSignatureHash.Should().Be(NF525FiscalAuditService.GenesisHash);
        result.SignatureHash.Should().NotBeNullOrWhiteSpace();
        result.FileSha256.Should().HaveLength(64);
        result.FileSizeBytes.Should().BeGreaterThan(0);

        var filePath = Path.Combine(_tempDirectory, result.FileName);
        File.Exists(filePath).Should().BeTrue();

        // Verify ZIP contents: exactly 6 files
        using (var zip = ZipFile.OpenRead(filePath))
        {
            zip.Entries.Should().HaveCount(6);
            zip.GetEntry("receipts.json").Should().NotBeNull();
            zip.GetEntry("closures.json").Should().NotBeNull();
            zip.GetEntry("period-closures.json").Should().NotBeNull();
            zip.GetEntry("journal.json").Should().NotBeNull();
            var manifestEntry = zip.GetEntry("manifest.json");
            manifestEntry.Should().NotBeNull();

            using var s = manifestEntry!.Open();
            using var doc = JsonDocument.Parse(s);
            var root = doc.RootElement;
            root.GetProperty("archiveId").GetGuid().Should().Be(result.Id);
            root.GetProperty("periodClosureId").GetGuid().Should().Be(closure.Id);
            root.GetProperty("periodKey").GetString().Should().Be("2026-08");
            root.GetProperty("counts").GetProperty("receipts").GetInt32().Should().Be(1);
            root.GetProperty("counts").GetProperty("closures").GetInt32().Should().Be(1);

            var files = root.GetProperty("files");
            files.GetProperty("receipts.json").GetString().Should().HaveLength(64);
            files.GetProperty("closures.json").GetString().Should().HaveLength(64);
            files.GetProperty("period-closures.json").GetString().Should().HaveLength(64);
            files.GetProperty("journal.json").GetString().Should().HaveLength(64);
        }

        // JET entry created in same transaction
        var jet = await db.JournalEntries.FirstOrDefaultAsync(j => j.EventType == JournalEventTypes.ArchiveCreated);
        jet.Should().NotBeNull();
        jet!.PayloadJson.Should().Contain(result.Id.ToString());
    }

    [Fact]
    public async Task CreateArchive_ThrowsArchiveExistsException_WhenCalledTwiceForSameClosure()
    {
        using var db = CreateInMemoryDbContext();
        var journal = new FiscalJournalService(db);
        var archiveService = new FiscalArchiveService(db, journal, archivesDirectory: _tempDirectory);

        var closure = SeedPeriodClosure(db);
        var userId = Guid.NewGuid();

        await archiveService.CreateArchiveAsync(closure.Id, userId);

        var act = () => archiveService.CreateArchiveAsync(closure.Id, userId);
        var ex = await Assert.ThrowsAsync<ArchiveExistsException>(act);
        ex.Code.Should().Be("archive_exists");
    }

    [Fact]
    public async Task CreateArchive_ChainsSequentially_AndVerifyAllChainsPasses()
    {
        using var db = CreateInMemoryDbContext();
        var journal = new FiscalJournalService(db);
        var archiveService = new FiscalArchiveService(db, journal, archivesDirectory: _tempDirectory);
        var verificationService = new FiscalChainVerificationService(db, journal);

        var closure1 = SeedPeriodClosure(db, "POS_MAIN_TERM", "2026-08");

        var closure2 = new FiscalPeriodClosure
        {
            TerminalId = "POS_MAIN_TERM",
            PeriodType = FiscalPeriodType.Monthly,
            PeriodKey = "2026-09",
            ClosureSequence = 2,
            PeriodStartUtc = new DateTimeOffset(2026, 9, 1, 0, 0, 0, TimeSpan.Zero),
            PeriodEndUtc = new DateTimeOffset(2026, 9, 30, 23, 59, 59, TimeSpan.Zero),
            TotalTtcAmount = Money.FromCents(20000),
            TotalHtAmount = Money.FromCents(17000),
            TaxesSummaryJson = "{}",
            TenderTotalsJson = "{}",
            PerpetualGrandTotalCents = 30000,
            DailyClosureCount = 5,
            PreviousSignatureHash = closure1.SignatureHash,
            SignatureHash = "SIG_PERIOD_2",
            SealedByUserId = Guid.NewGuid(),
            SealedByUserName = "Manager"
        };
        db.PeriodClosures.Add(closure2);
        await db.SaveChangesAsync();

        var userId = Guid.NewGuid();
        var a1 = await archiveService.CreateArchiveAsync(closure1.Id, userId);
        var a2 = await archiveService.CreateArchiveAsync(closure2.Id, userId);

        a1.ArchiveSequence.Should().Be(1);
        a1.PreviousSignatureHash.Should().Be(NF525FiscalAuditService.GenesisHash);

        a2.ArchiveSequence.Should().Be(2);
        a2.PreviousSignatureHash.Should().Be(a1.SignatureHash);

        var check = await verificationService.VerifyAllChainsAsync();
        var archiveChain = check.Chains.FirstOrDefault(c => c.Chain == "archives");
        archiveChain.Should().NotBeNull();
        archiveChain!.IsValid.Should().BeTrue();
        archiveChain.CheckedCount.Should().Be(2);
        archiveChain.Break.Should().BeNull();
    }

    [Fact]
    public async Task VerifyArchive_ReturnsValid_WhenArchiveIsUntampered()
    {
        using var db = CreateInMemoryDbContext();
        var journal = new FiscalJournalService(db);
        var archiveService = new FiscalArchiveService(db, journal, archivesDirectory: _tempDirectory);

        var closure = SeedPeriodClosure(db);
        var created = await archiveService.CreateArchiveAsync(closure.Id, Guid.NewGuid());

        var fileResult = await archiveService.GetArchiveFileAsync(created.Id);
        fileResult.Should().NotBeNull();

        using var stream = fileResult!.Value.Stream;
        var verifyResult = await archiveService.VerifyArchiveAsync(stream, created.FileName);

        verifyResult.IsValid.Should().BeTrue();
        verifyResult.ArchiveId.Should().Be(created.Id);
        verifyResult.Reason.Should().BeNull();

        // Check that GetArchiveFileAsync logged JET ArchiveExported
        var jet = await db.JournalEntries.FirstOrDefaultAsync(j => j.EventType == JournalEventTypes.ArchiveExported);
        jet.Should().NotBeNull();
        jet!.PayloadJson.Should().Contain(created.Id.ToString());
    }

    [Fact]
    public async Task VerifyArchive_ReturnsHashMismatch_WhenAByteIsModified()
    {
        using var db = CreateInMemoryDbContext();
        var journal = new FiscalJournalService(db);
        var archiveService = new FiscalArchiveService(db, journal, archivesDirectory: _tempDirectory);

        var closure = SeedPeriodClosure(db);
        var created = await archiveService.CreateArchiveAsync(closure.Id, Guid.NewGuid());

        var filePath = Path.Combine(_tempDirectory, created.FileName);
        byte[] bytes = await File.ReadAllBytesAsync(filePath);

        // Tamper with byte at offset 100 as in quickstart.md
        bytes[100] = (byte)(bytes[100] ^ 0xFF);

        using var tamperedStream = new MemoryStream(bytes);
        var verifyResult = await archiveService.VerifyArchiveAsync(tamperedStream, created.FileName);

        verifyResult.IsValid.Should().BeFalse();
        verifyResult.ArchiveId.Should().Be(created.Id);
        verifyResult.Reason.Should().Be("hash_mismatch");
    }

    [Fact]
    public async Task VerifyArchive_ReturnsUnknownArchive_WhenZipIsUnrecognized()
    {
        using var db = CreateInMemoryDbContext();
        var journal = new FiscalJournalService(db);
        var archiveService = new FiscalArchiveService(db, journal, archivesDirectory: _tempDirectory);

        using var ms = new MemoryStream();
        using (var zip = new ZipArchive(ms, ZipArchiveMode.Create, leaveOpen: true))
        {
            var entry = zip.CreateEntry("random.txt");
            using var s = entry.Open();
            using var w = new StreamWriter(s);
            w.Write("hello world");
        }
        ms.Position = 0;

        var verifyResult = await archiveService.VerifyArchiveAsync(ms, "random.zip");

        verifyResult.IsValid.Should().BeFalse();
        verifyResult.ArchiveId.Should().BeNull();
        verifyResult.Reason.Should().Be("unknown_archive");
    }

    [Fact]
    public async Task VerifyArchive_ReturnsChainBreak_WhenSignatureHashInDbIsCorrupted()
    {
        using var db = CreateInMemoryDbContext();
        var journal = new FiscalJournalService(db);
        var archiveService = new FiscalArchiveService(db, journal, archivesDirectory: _tempDirectory);

        var closure = SeedPeriodClosure(db);
        var created = await archiveService.CreateArchiveAsync(closure.Id, Guid.NewGuid());

        // Corrupt signature hash in DB directly
        var archiveInDb = await db.FiscalArchives.FirstAsync(a => a.Id == created.Id);
        archiveInDb.SignatureHash = "CORRUPTED_SIGNATURE_HASH";
        TestDb.DropAppendOnlyTriggers(db);
        await db.SaveChangesAsync();

        var filePath = Path.Combine(_tempDirectory, created.FileName);
        using var stream = File.OpenRead(filePath);
        var verifyResult = await archiveService.VerifyArchiveAsync(stream, created.FileName);

        verifyResult.IsValid.Should().BeFalse();
        verifyResult.ArchiveId.Should().Be(created.Id);
        verifyResult.Reason.Should().Be("chain_break");
    }

    private static FiscalReceipt SeedFrozenReceipt(AppDbContext db, string terminalId = "POS_MAIN_TERM")
    {
        var receipt = new FiscalReceipt
        {
            TerminalId = terminalId,
            ReceiptNumber = "REC-002",
            OrderId = Guid.NewGuid(),
            SequenceNumber = 2,
            CreatedAtUtc = new DateTimeOffset(2026, 8, 10, 12, 30, 0, 120, TimeSpan.Zero),
            TotalTtcAmount = Money.FromCents(1500),
            TotalHtAmount = Money.FromCents(1364),
            TaxBreakdownJson = "{\"10\":136}",
            HtBreakdownJson = "{\"10\":1364}",
            PreviousSignatureHash = "SIG_REC_1",
            HashVersion = 2,
            ContextJson = "{\"tableNumber\":\"12\",\"companyName\":\"Café | مطعم\"}",
        };
        receipt.Tenders.Add(new PaymentTender { FiscalReceiptId = receipt.Id, Method = PaymentMethod.CreditCard, Amount = Money.FromCents(500), Tendered = Money.FromCents(500) });
        receipt.Tenders.Add(new PaymentTender { FiscalReceiptId = receipt.Id, Method = PaymentMethod.Cash, Amount = Money.FromCents(1000), Tendered = Money.FromCents(2000), ChangeGiven = Money.FromCents(1000) });

        // Ajoutées dans le désordre : l'archive les trie par LineNumber.
        foreach (var number in new[] { 2, 1 })
        {
            receipt.Lines.Add(new FiscalReceiptLine
            {
                ReceiptId = receipt.Id,
                LineNumber = number,
                OrderItemId = Guid.NewGuid(),
                Label = number == 1 ? "Plat: du jour" : "شاي",
                Details = number == 1 ? "Sans sel | bien cuit" : "",
                Quantity = number,
                UnitPriceCents = 750,
                DiscountPercent = 0.00m,
                IsComp = number == 2,
                TaxRatePercent = 10.00m,
                LineTtcCents = 750,
                LineHtCents = 682,
                CoveredTtcCents = 750,
                CoveredHtCents = 682,
            });
        }

        receipt.SignatureHash = FiscalHashing.ReceiptHash(receipt);
        db.FiscalReceipts.Add(receipt);
        db.SaveChanges();
        return receipt;
    }

    private static byte[] EntryBytes(ZipArchive zip, string name)
    {
        using var stream = zip.GetEntry(name)!.Open();
        using var memory = new MemoryStream();
        stream.CopyTo(memory);
        return memory.ToArray();
    }

    private async Task<(Dictionary<string, byte[]> Files, FiscalReceipt Receipt)> ArchiveWithFrozenReceiptAsync()
    {
        using var db = CreateInMemoryDbContext();
        var closure = SeedPeriodClosure(db);
        var receipt = SeedFrozenReceipt(db);
        var service = new FiscalArchiveService(db, new FiscalJournalService(db), archivesDirectory: _tempDirectory);
        var created = await service.CreateArchiveAsync(closure.Id, Guid.NewGuid());
        using var zip = ZipFile.OpenRead(Path.Combine(_tempDirectory, created.FileName));
        return (zip.Entries.ToDictionary(e => e.FullName, e => EntryBytes(zip, e.FullName)), receipt);
    }

    private static JsonElement FrozenReceipt(Dictionary<string, byte[]> files)
    {
        using var doc = JsonDocument.Parse(files["receipts.json"]);
        return doc.RootElement.EnumerateArray().Single(r => r.GetProperty("ReceiptNumber").GetString() == "REC-002").Clone();
    }

    [Fact]
    public async Task Archive_ReceiptsContainLinesContextVersion()
    {
        var (files, receipt) = await ArchiveWithFrozenReceiptAsync();

        var json = FrozenReceipt(files);
        json.GetProperty("HashVersion").GetInt32().Should().Be(2);
        json.GetProperty("ContextJson").GetString().Should().Be(receipt.ContextJson);
        var lines = json.GetProperty("Lines").EnumerateArray().ToList();
        lines.Select(l => l.GetProperty("LineNumber").GetInt32()).Should().Equal(1, 2);
        lines[0].GetProperty("Label").GetString().Should().Be("Plat: du jour");
        lines[0].GetProperty("CoveredTtcCents").GetInt64().Should().Be(750);
    }

    [Fact]
    public async Task Archive_ContainsFrenchNoticeListedInManifest()
    {
        var (files, _) = await ArchiveWithFrozenReceiptAsync();

        files.Keys.Should().Equal("receipts.json", "closures.json", "period-closures.json", "journal.json", "LISEZMOI.txt", "manifest.json");
        var notice = files["LISEZMOI.txt"];
        notice.Should().Equal(new UTF8Encoding(false).GetBytes(ArchiveNotice.Text));
        ArchiveNotice.Text.Should().NotContain("\r").And.EndWith("\n").And.Contain("centimes").And.Contain("longueur:valeur");
        using var manifest = JsonDocument.Parse(files["manifest.json"]);
        manifest.RootElement.GetProperty("files").GetProperty("LISEZMOI.txt").GetString()
            .Should().Be(Convert.ToHexStringLower(SHA256.HashData(notice)));
    }

    [Fact]
    public async Task Archive_AllowsRecomputingReceiptHash()
    {
        var (files, receipt) = await ArchiveWithFrozenReceiptAsync();
        var r = FrozenReceipt(files);

        // Recalcul écrit d'après la seule notice, sans le code de signature du logiciel.
        var text = new StringBuilder();
        void Add(params string[] fields)
        {
            foreach (var f in fields)
            {
                text.Append(CultureInfo.InvariantCulture, $"{Encoding.UTF8.GetByteCount(f)}:{f}");
            }
        }

        string Text(JsonElement e, string name) => e.GetProperty(name) switch
        {
            { ValueKind: JsonValueKind.Null } => "",
            { ValueKind: JsonValueKind.True } => "1",
            { ValueKind: JsonValueKind.False } => "0",
            { ValueKind: JsonValueKind.String } v => v.GetString()!,
            var v => v.GetRawText(),
        };
        string Cents(JsonElement e, string name) => e.GetProperty(name).GetProperty("AmountInCents").GetRawText();
        string Rate(JsonElement e, string name) => e.GetProperty(name).GetDecimal().ToString("0.############################", CultureInfo.InvariantCulture);
        var date = DateTimeOffset.Parse(Text(r, "CreatedAtUtc"), CultureInfo.InvariantCulture).ToString("yyyy-MM-dd'T'HH:mm:ss.fffffffzzz", CultureInfo.InvariantCulture);

        Add("2", Text(r, "PreviousSignatureHash"), Text(r, "TerminalId"), Text(r, "SequenceNumber"), Text(r, "ReceiptNumber"), Text(r, "OrderId"),
            Text(r, "VoidedReceiptId"), Cents(r, "TotalTtcAmount"), Cents(r, "TotalHtAmount"), date, Text(r, "TaxBreakdownJson"),
            Text(r, "HtBreakdownJson"), Text(r, "ContextJson"));
        var tenders = r.GetProperty("Tenders").EnumerateArray()
            .OrderBy(t => t.GetProperty("Method").GetInt32())
            .ThenBy(t => long.Parse(Cents(t, "Amount"), CultureInfo.InvariantCulture))
            .ThenBy(t => long.Parse(Cents(t, "Tendered"), CultureInfo.InvariantCulture))
            .ThenBy(t => long.Parse(Cents(t, "ChangeGiven"), CultureInfo.InvariantCulture)).ToList();
        Add(tenders.Count.ToString(CultureInfo.InvariantCulture));
        foreach (var t in tenders)
        {
            Add(Text(t, "Method"), Cents(t, "Amount"), Cents(t, "Tendered"), Cents(t, "ChangeGiven"));
        }

        var lines = r.GetProperty("Lines").EnumerateArray().ToList();
        Add(lines.Count.ToString(CultureInfo.InvariantCulture));
        foreach (var l in lines)
        {
            Add(Text(l, "LineNumber"), Text(l, "OrderItemId"), Text(l, "Label"), Text(l, "Details"), Text(l, "Quantity"), Text(l, "UnitPriceCents"),
                Rate(l, "DiscountPercent"), Text(l, "IsComp"), Rate(l, "TaxRatePercent"), Text(l, "LineTtcCents"), Text(l, "LineHtCents"),
                Text(l, "CoveredTtcCents"), Text(l, "CoveredHtCents"));
        }

        Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(text.ToString()))).Should().Be(receipt.SignatureHash);
        Text(r, "SignatureHash").Should().Be(receipt.SignatureHash);
    }
}
