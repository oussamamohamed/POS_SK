using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using FluentAssertions;
using RestaurantPos.Application.Common.Interfaces;
using RestaurantPos.Domain.Entities;
using RestaurantPos.Domain.Enums;
using RestaurantPos.Domain.ValueObjects;
using RestaurantPos.Infrastructure.Localization;
using RestaurantPos.Infrastructure.Printing;
using RestaurantPos.Infrastructure.Services;
using Xunit;

namespace RestaurantPos.Infrastructure.Tests;

public class TicketDocumentBuilderTests
{
    private static Order SampleOrder() => new()
    {
        Destination = OrderDestination.Takeaway,
        Items = { new OrderItem { ProductName = "Burger Rossini", Quantity = 2, UnitPrice = Money.FromCents(1250) } }
    };

    private static FiscalReceipt SampleReceipt() => new()
    {
        TerminalId = "T01",
        ReceiptNumber = "T01-000042",
        TotalTtcAmount = Money.FromCents(2500),
        TotalHtAmount = Money.FromCents(2273),
        TaxBreakdownJson = "{\"10\":227}",
        SignatureHash = "abc123"
    };

    private static string AllText(TicketDocument doc) => string.Join("\n", doc.Lines.Select(l => l switch
    {
        TicketText t => t.Text,
        TicketColumns c => c.Label + " | " + c.Value,
        _ => "---"
    }));

    [Theory]
    [InlineData("en", "TAKEAWAY", "PICKUP")]
    [InlineData("fr", "À EMPORTER", "RETRAIT")]
    [InlineData("ar", "سفري", "استلام")]
    public void PickupCoupon_UsesReceiptLanguage(string lang, string mode, string title)
    {
        var doc = TicketDocumentBuilder.PickupCoupon(SampleOrder(), "A12", "7", lang, DateTimeOffset.UnixEpoch);
        var text = AllText(doc);
        text.Should().Contain(mode).And.Contain(title).And.Contain("A12").And.Contain("2x Burger Rossini");
        doc.Language.Should().Be(lang);
    }

    [Fact]
    public void Arabic_IsRightToLeft_OthersNot()
    {
        TicketDocumentBuilder.PickupCoupon(SampleOrder(), "1", null, "ar", DateTimeOffset.UnixEpoch).RightToLeft.Should().BeTrue();
        TicketDocumentBuilder.PickupCoupon(SampleOrder(), "1", null, "fr", DateTimeOffset.UnixEpoch).RightToLeft.Should().BeFalse();
    }

    [Fact]
    public void FiscalReceipt_ContainsTotals_Signature_AndPickupCoupon()
    {
        var doc = TicketDocumentBuilder.FiscalReceipt(SampleReceipt(), SampleOrder(), "A12", null, "en");
        var text = AllText(doc);
        text.Should().Contain("TOTAL INCL. VAT | 25.00").And.Contain("abc123").And.Contain("T01-000042").And.Contain("PICKUP");
        doc.Lines.OfType<TicketSeparator>().Should().Contain(s => s.Cut);
    }

    [Fact]
    public void Amounts_UseWesternDigits_InArabic()
    {
        var text = AllText(TicketDocumentBuilder.FiscalReceipt(SampleReceipt(), SampleOrder(), "A12", null, "ar"));
        text.Should().Contain("25.00").And.NotContainAny("٠", "١", "٢", "٥");
    }

    [Fact]
    public void UnsupportedLanguage_FallsBackToEnglish() =>
        AllText(TicketDocumentBuilder.PickupCoupon(SampleOrder(), "1", null, "de", DateTimeOffset.UnixEpoch)).Should().Contain("TAKEAWAY");

    [Fact]
    public void Nf525Hash_IsIndependentOfCulture()
    {
        var service = new NF525FiscalAuditService(null!);
        string Hash() => service.ComputeReceiptHashSignature(NF525FiscalAuditService.GenesisHash, "T01", 1, 2500,
            new DateTimeOffset(2026, 9, 27, 12, 0, 0, TimeSpan.Zero), "{\"10\":227}");
        var original = (CultureInfo.CurrentCulture, CultureInfo.CurrentUICulture);
        try
        {
            CultureInfo.CurrentCulture = CultureInfo.CurrentUICulture = CultureInfo.GetCultureInfo("en");
            var en = Hash();
            CultureInfo.CurrentCulture = CultureInfo.CurrentUICulture = CultureInfo.GetCultureInfo("fr");
            var fr = Hash();
            CultureInfo.CurrentCulture = CultureInfo.CurrentUICulture = CultureInfo.GetCultureInfo("ar");
            Hash().Should().Be(en).And.Be(fr);
        }
        finally
        {
            (CultureInfo.CurrentCulture, CultureInfo.CurrentUICulture) = original;
        }
    }

    [Theory]
    [InlineData("en", "PRINT TEST")]
    [InlineData("fr", "TEST D'IMPRESSION")]
    [InlineData("ar", "اختبار الطباعة")]
    public void TestPage_IsLocalized_AndShowsPrinter(string lang, string title)
    {
        var printer = new PrinterConfiguration { Name = "Cuisine", IpAddress = "10.0.0.5", Port = 9100, PaperWidthMm = 58 };
        var text = AllText(TicketDocumentBuilder.TestPage(printer, lang, DateTimeOffset.UnixEpoch));
        text.Should().Contain(title).And.Contain("Cuisine").And.Contain("10.0.0.5:9100").And.Contain("58 mm");
    }

    private static readonly DateTimeOffset Dispatched = new(2026, 9, 29, 12, 34, 0, TimeSpan.Zero);

    private static KitchenTicket SampleKitchenTicket(Guid productId) => new()
    {
        TableNumber = "stocké, ignoré",
        ServerName = "Julie",
        CoversCount = 4,
        StationId = "HOT_KITCHEN",
        DispatchedAtUtc = Dispatched,
        Items = { new KitchenTicketItem { ProductId = productId, ProductName = "Burger Rossini", Quantity = 2, ModifiersSummary = "Saignant", KitchenComment = "Sans oignon" } }
    };

    [Theory]
    [InlineData("en", "TABLE T05", "Next course", "Covers")]
    [InlineData("fr", "TABLE T05", "Suite", "Couverts")]
    [InlineData("ar", "طاولة T05", "الطبق التالي", "عدد الأشخاص")]
    public void KitchenTicket_EatIn_ShowsTableCourseAndDetails(string lang, string header, string course, string covers)
    {
        var productId = Guid.NewGuid();
        var order = new Order { TableNumber = "T05", Destination = OrderDestination.EatIn, Items = { new OrderItem { ProductId = productId, ProductName = "Burger Rossini", Course = CourseType.Suite } } };
        var doc = TicketDocumentBuilder.KitchenTicket(SampleKitchenTicket(productId), order, lang);
        var text = AllText(doc);

        doc.RightToLeft.Should().Be(lang == "ar");
        doc.Lines[0].Should().BeOfType<TicketText>().Which.Should().Match<TicketText>(t => t.Text == header && t.Large);
        text.Should().Contain("2x Burger Rossini").And.Contain("+ Saignant").And.Contain("Sans oignon")
            .And.Contain(course).And.Contain(covers).And.Contain("Julie")
            .And.Contain(Dispatched.ToLocalTime().ToString("HH:mm", CultureInfo.InvariantCulture))
            .And.NotContain("stocké, ignoré");
    }

    [Theory]
    [InlineData("en", "TAKEAWAY", "Buzzer 7")]
    [InlineData("fr", "À EMPORTER", "Bipeur 7")]
    [InlineData("ar", "سفري", "جهاز النداء 7")]
    public void KitchenTicket_Takeaway_ShowsPickupAndBuzzer(string lang, string header, string buzzer)
    {
        var order = new Order { TableNumber = "Comptoir", Destination = OrderDestination.Takeaway, PickupNumber = "A-12", PickupBuzzer = "7" };
        var text = AllText(TicketDocumentBuilder.KitchenTicket(SampleKitchenTicket(Guid.NewGuid()), order, lang));
        text.Should().StartWith(header).And.Contain("A-12").And.Contain(buzzer);
    }

    [Theory]
    [InlineData("en", "*** CANCELLATION ***", "Cancelled by", "Reason: Wrong dish")]
    [InlineData("fr", "*** ANNULATION ***", "Annulé par", "Motif : Plat erroné")]
    [InlineData("ar", "*** إلغاء ***", "ألغاه", "السبب: Plat erroné")]
    public void KitchenCancellation_RendersTitleTableOperatorQuantityAndReason(string lang, string title, string cancelledBy, string reason)
    {
        var line = new OrderLineVoid
        {
            OrderId = Guid.NewGuid(), ProductName = "Burger Rossini", Quantity = 2, ModifiersSummary = "Saignant", KitchenComment = "Sans oignon",
            Reason = lang == "en" ? "Wrong dish" : "Plat erroné", OperatorName = "Léa", ServerName = "Julie", TableNumber = "T05",
            VoidedAtUtc = Dispatched
        };
        var doc = TicketDocumentBuilder.KitchenCancellation(line, "Léa", lang);

        doc.RightToLeft.Should().Be(lang == "ar");
        doc.Lines[0].Should().BeOfType<TicketText>().Which.Should().Match<TicketText>(t => t.Text == title && t.Bold);
        var text = AllText(doc);
        text.Should().Contain("T05").And.Contain("Julie").And.Contain(cancelledBy).And.Contain("Léa")
            .And.Contain(Dispatched.ToLocalTime().ToString("HH:mm", CultureInfo.InvariantCulture))
            .And.Contain("-2  Burger Rossini").And.Contain("+ Saignant").And.Contain("Sans oignon").And.Contain(reason);
    }

    [Theory]
    [InlineData("en")]
    [InlineData("fr")]
    [InlineData("ar")]
    public void KitchenCancellation_UsesTheKitchenTicketHeader_TakeawayWithPickupAndEatInUnchanged(string lang)
    {
        var line = new OrderLineVoid { OrderId = Guid.NewGuid(), ProductName = "Burger", Quantity = 1, Reason = "Erreur", OperatorName = "Léa", TableNumber = "Comptoir", VoidedAtUtc = Dispatched };
        var takeaway = new Order { TableNumber = "Comptoir", Destination = OrderDestination.Takeaway, PickupNumber = "A-12", PickupBuzzer = "7" };
        // En-tête du bon cuisine = lignes avant « Serveur » ; le bon d'annulation le reprend tel quel sous son titre.
        static List<TicketLine> Header(TicketDocument d, int skip) => d.Lines.Skip(skip).TakeWhile(l => l is TicketText).ToList();
        var kitchen = TicketDocumentBuilder.KitchenTicket(SampleKitchenTicket(Guid.NewGuid()), takeaway, lang);

        var slip = TicketDocumentBuilder.KitchenCancellation(line, "Léa", lang, OrderDestination.Takeaway, "A-12", "7");

        Header(slip, 1).Should().Equal(Header(kitchen, 0));
        Header(slip, 1).Should().HaveCount(3);
        AllText(slip).Should().NotContain("Comptoir");
        // Sur place (valeurs par défaut) : sortie inchangée, « TABLE <n> » sans retrait.
        TicketDocumentBuilder.KitchenCancellation(line, "Léa", lang, OrderDestination.EatIn, null, null).Lines
            .Should().Equal(TicketDocumentBuilder.KitchenCancellation(line, "Léa", lang).Lines);
        AllText(TicketDocumentBuilder.KitchenCancellation(line, "Léa", lang)).Should().Contain("Comptoir").And.NotContain("A-12");
    }

    [Fact]
    public void Receipt_HasFiscalContent_WithoutPickupCoupon()
    {
        var doc = TicketDocumentBuilder.Receipt(SampleReceipt(), SampleOrder(), "fr");
        var text = AllText(doc);
        text.Should().Contain("T01-000042").And.Contain("abc123").And.NotContain("RETRAIT");
        doc.Lines.OfType<TicketSeparator>().Should().NotContain(s => s.Cut);
    }

    private static ReportPrintData SampleReportData(bool withTips = true) => new(
        [new ReportCategoryGroup("Desserts", [new ReportItemLine("Tiramisu", 3, 2100)], 2100), new ReportCategoryGroup(null, [new ReportItemLine("Vente Comptoir", 1, 500)], 500)],
        withTips ? [new ReportTipLine("Alex", 150), new ReportTipLine(null, 100)] : [],
        withTips ? 250 : 0,
        HasGlobalDiscount: false);

    private static FiscalSummaryDto SampleSummary() => new("POS_MAIN_TERM", DateTimeOffset.MinValue, new DateTimeOffset(2026, 9, 30, 20, 0, 0, TimeSpan.Zero),
        2600, 2364, 2, new Dictionary<decimal, long> { [10m] = 236 }, new Dictionary<PaymentMethod, long> { [PaymentMethod.Cash] = 2600 }, 99_000);

    [Theory]
    [InlineData("en", "X REPORT", "ITEMS SOLD", "Other", "Unknown")]
    [InlineData("fr", "RAPPORT X", "ARTICLES VENDUS", "Autres", "Inconnu")]
    [InlineData("ar", "تقرير X", "الأصناف المباعة", "أخرى", "غير معروف")]
    public void XReport_ContainsTotalsItemsAndTips_Localized(string lang, string title, string items, string other, string unknown)
    {
        var doc = TicketDocumentBuilder.XReport(SampleSummary(), SampleReportData(), lang, DateTimeOffset.UnixEpoch);
        var text = AllText(doc);
        doc.Lines[0].Should().BeOfType<TicketText>().Which.Text.Should().Be(title);
        text.Should().Contain(items).And.Contain("3x Tiramisu | 21.00").And.Contain(other).And.Contain(unknown)
            .And.Contain(Texts.Get(CultureInfo.GetCultureInfo(lang), "admin.payment_method_cash"))
            .And.Contain("26.00").And.Contain("990.00").And.Contain(" | -\n").And.NotContain("—");
    }

    [Fact]
    public void XReport_NoTips_OmitsTipsSection() =>
        AllText(TicketDocumentBuilder.XReport(SampleSummary(), SampleReportData(withTips: false), "fr", DateTimeOffset.UnixEpoch))
            .Should().NotContain("POURBOIRES");

    [Fact]
    public void ZClosure_HasSequenceManagerAndSignature()
    {
        var closure = new DailyFiscalClosureDto(Guid.NewGuid(), "POS_MAIN_TERM", 12, 2600, 2364, 2, new Dictionary<decimal, long> { [10m] = 236 },
            new Dictionary<PaymentMethod, long> { [PaymentMethod.CreditCard] = 2600 }, 99_000, "abc123", DateTimeOffset.UnixEpoch, DateTimeOffset.UnixEpoch.AddHours(-10), "Alexandre");
        var text = AllText(TicketDocumentBuilder.ZClosure(closure, SampleReportData(), "fr"));
        text.Should().StartWith("CLÔTURE Z n° 12").And.Contain("Alexandre").And.Contain("abc123").And.Contain("ARTICLES VENDUS");
    }

    [Fact]
    public void Receipt_WithoutCertificate_ShowsSettingsAndVersionOnly()
    {
        var settings = new RestaurantSettingsDto(
            ReceiptLanguage: "fr",
            KitchenTicketLanguage: "fr",
            CompanyName: "Bistro Parisien",
            AddressLines: "1 rue de la Paix\n75002 Paris",
            Siret: "12345678901234",
            VatNumber: "FR99123456789",
            CertificateNumber: null,
            FiscalYearStartMonth: 1,
            FiscalYearStartDay: 1);

        var doc = TicketDocumentBuilder.Receipt(SampleReceipt(), SampleOrder(), "fr", settings);
        var text = AllText(doc);

        text.Should().Contain("Bistro Parisien")
            .And.Contain("1 rue de la Paix")
            .And.Contain("75002 Paris")
            .And.Contain("SIRET: 12345678901234")
            .And.Contain("TVA: FR99123456789")
            .And.Contain("Logiciel: RestaurantPOS v")
            .And.NotContain("Certificat:");
    }

    [Fact]
    public void Receipt_WithCertificate_PrintsCertificateInHeader()
    {
        var settings = new RestaurantSettingsDto(
            ReceiptLanguage: "fr",
            KitchenTicketLanguage: "fr",
            CompanyName: "Bistro Parisien",
            AddressLines: "1 rue de la Paix\n75002 Paris",
            Siret: "12345678901234",
            VatNumber: "FR99123456789",
            CertificateNumber: "INFOCERT-2026-9999",
            FiscalYearStartMonth: 1,
            FiscalYearStartDay: 1);

        var doc = TicketDocumentBuilder.Receipt(SampleReceipt(), SampleOrder(), "fr", settings);
        var text = AllText(doc);

        text.Should().Contain("Certificat: INFOCERT-2026-9999")
            .And.Contain("Logiciel: RestaurantPOS v");
    }

    private static FiscalReceipt FrozenReceipt(long coveredBurger = 2500, long coveredCafe = 200)
    {
        var receipt = SampleReceipt();
        receipt.HashVersion = 2;
        receipt.ContextJson = new ReceiptContext("T7", (int)OrderDestination.EatIn, "Léa", "Maison Figée", "3 rue Fixe\n69000 Lyon",
            "11122233300044", "FR00111222333", "9.9.9", "CERT-FIGE").ToJson();
        receipt.Lines.Add(new FiscalReceiptLine { LineNumber = 2, Label = "Café figé", Quantity = 1, UnitPriceCents = 200, TaxRatePercent = 10m, LineTtcCents = 200, LineHtCents = 182, CoveredTtcCents = coveredCafe });
        receipt.Lines.Add(new FiscalReceiptLine { LineNumber = 1, Label = "Burger figé", Details = "Bleu", Quantity = 2, UnitPriceCents = 1250, TaxRatePercent = 5.5m, LineTtcCents = 2500, LineHtCents = 2370, CoveredTtcCents = coveredBurger });
        return receipt;
    }

    private static FiscalReceipt ByItemReceipt(int sign = 1)
    {
        var receipt = FrozenReceipt(sign * 800, 0);
        receipt.HashVersion = 3;
        receipt.Lines[0].Label = "Café figé";
        receipt.Lines[1].Label = "Bordeaux";
        receipt.Lines[1].Details = "";
        (receipt.Lines[1].PaidQuantity, receipt.Lines[1].SharedBy) = (sign, 3);
        receipt.Lines[0].CoveredTtcCents = sign * 200;
        (receipt.Lines[0].PaidQuantity, receipt.Lines[0].SharedBy) = (sign, 1);
        receipt.Lines.Add(new FiscalReceiptLine { LineNumber = 3, Label = "Salade", Quantity = 1, UnitPriceCents = 1100, TaxRatePercent = 10m, LineTtcCents = 1100, LineHtCents = 1000 });
        return receipt;
    }

    [Fact]
    public void PartialByItemTicket_ListsOnlyChosenLines_WithShareFraction()
    {
        var text = AllText(TicketDocumentBuilder.Receipt(ByItemReceipt(), SampleOrder(), "fr"));
        text.Should().Contain("1/3 Bordeaux | 8.00").And.Contain("1 x Café figé | 2.00")
            .And.NotContain("Salade").And.NotContain("12.50 x 2").And.Contain("PAIEMENT PARTIEL\nMontant couvert par ce reçu | 10.00");
    }

    [Fact]
    public void Duplicate_IsIdenticalExceptTheDuplicateMention()
    {
        var original = AllText(TicketDocumentBuilder.Receipt(ByItemReceipt(), SampleOrder(), "fr"));
        var duplicate = AllText(TicketDocumentBuilder.Receipt(ByItemReceipt(), SampleOrder(), "fr", null, 2));
        duplicate.Should().StartWith("DUPLICATA n°2");
        duplicate.Should().EndWith(original.Substring(original.IndexOf("Maison Figée", StringComparison.Ordinal)).TrimStart());
    }

    [Fact]
    public void ClassicReceipt_PrintsAsBefore()
    {
        var receipt = FrozenReceipt();
        receipt.HashVersion = 3;
        AllText(TicketDocumentBuilder.Receipt(receipt, SampleOrder(), "fr")).Should().Contain("2x Burger figé | 25.00 A\nBleu\n  12.50 x 2\n");
    }

    [Fact]
    public void FrozenLines_ShowTheLineDiscount()
    {
        var receipt = FrozenReceipt();
        receipt.HashVersion = 4;
        receipt.Lines.Clear();
        receipt.Lines.Add(new FiscalReceiptLine { LineNumber = 1, Label = "Pizza", Quantity = 3, UnitPriceCents = 250, DiscountPercent = 10m, TaxRatePercent = 10m, LineTtcCents = 675, LineHtCents = 614, CoveredTtcCents = 675 });
        receipt.Lines.Add(new FiscalReceiptLine { LineNumber = 2, Label = "Vin", Quantity = 1, UnitPriceCents = 1000, DiscountAmountCents = 200, TaxRatePercent = 20m, LineTtcCents = 800, LineHtCents = 667, CoveredTtcCents = 800 });
        receipt.Lines.Add(new FiscalReceiptLine { LineNumber = 3, Label = "Dessert", Quantity = 1, UnitPriceCents = 500, DiscountPercent = 100m, IsComp = true, TaxRatePercent = 10m, LineTtcCents = 0, CoveredTtcCents = 0 });
        var text = AllText(TicketDocumentBuilder.Receipt(receipt, SampleOrder(), "fr"));
        text.Should().Contain("3x Pizza | 6.75 A\n  2.50 x 3\n  Remise -10 % | -0.75")
            .And.Contain("1x Vin | 8.00 B\n  Remise | -2.00")
            .And.NotContain("Remise -100");
        text.Split("Remise").Length.Should().Be(3, "une seule ligne Remise par ligne remisée, aucune pour l'offert");

        foreach (var line in receipt.Lines) (line.Quantity, line.LineTtcCents, line.CoveredTtcCents) = (-line.Quantity, -line.LineTtcCents, -line.CoveredTtcCents);
        AllText(TicketDocumentBuilder.Receipt(receipt, SampleOrder(), "fr")).Should().Contain("  Remise | 2.00");

        var byItem = ByItemReceipt();
        byItem.Lines[1].DiscountAmountCents = 100;
        AllText(TicketDocumentBuilder.Receipt(byItem, SampleOrder(), "fr")).Should().NotContain("Remise");
    }

    [Fact]
    public void LineDiscount_ExcludesTheShareOfTheOrderDiscount()
    {
        // A 10 € −2 € et B 10 €, −10 % sur la commande : LineTtc de A = 7,20 (net de la remise répartie), la ligne Remise reste −2,00.
        var receipt = FrozenReceipt();
        receipt.HashVersion = 4;
        receipt.Lines.Clear();
        receipt.Lines.Add(new FiscalReceiptLine { LineNumber = 1, Label = "A", Quantity = 1, UnitPriceCents = 1000, DiscountAmountCents = 200, TaxRatePercent = 10m, LineTtcCents = 720, LineHtCents = 655, CoveredTtcCents = 720 });
        receipt.Lines.Add(new FiscalReceiptLine { LineNumber = 2, Label = "B", Quantity = 2, UnitPriceCents = 333, DiscountPercent = 10m, TaxRatePercent = 10m, LineTtcCents = 540, LineHtCents = 491, CoveredTtcCents = 540 });
        var text = AllText(TicketDocumentBuilder.Receipt(receipt, SampleOrder(), "fr"));
        text.Should().Contain("1x A | 7.20").And.Contain("  Remise | -2.00").And.Contain("  Remise -10 % | -0.67");

        foreach (var line in receipt.Lines) (line.Quantity, line.LineTtcCents, line.CoveredTtcCents) = (-line.Quantity, -line.LineTtcCents, -line.CoveredTtcCents);
        AllText(TicketDocumentBuilder.Receipt(receipt, SampleOrder(), "fr")).Should().Contain("  Remise | 2.00").And.Contain("  Remise -10 % | 0.67");
    }

    [Fact]
    public void FrozenReceipt_PrintsService_Payments_ReadableVat_AndShortSignature()
    {
        var receipt = FrozenReceipt();
        receipt.ContextJson = new ReceiptContext("T7", (int)OrderDestination.EatIn, "Léa", "Maison Figée", "", "", "", "9.9.9", "", Covers: 3).ToJson();
        receipt.TaxBreakdownJson = "{\"10\":18,\"5.5\":130}";
        receipt.HtBreakdownJson = "{\"10\":182,\"5.5\":2370}";
        receipt.SignatureHash = "a1b2c3d4e5f6";
        receipt.Tenders.Add(new PaymentTender { Method = PaymentMethod.Cash, Amount = Money.FromCents(2000), Tendered = Money.FromCents(2500), ChangeGiven = Money.FromCents(500) });
        receipt.Tenders.Add(new PaymentTender { Method = PaymentMethod.CreditCard, Amount = Money.FromCents(700) });
        var text = AllText(TicketDocumentBuilder.Receipt(receipt, SampleOrder(), "fr"));
        text.Should().Contain("Mode | SUR PLACE\nTable | T7\nCouverts | 3\nServeur | Léa\n---")
            .And.Contain("RÈGLEMENT\nEspèces | 20.00\nRendu monnaie | 5.00\nCarte Bancaire (CB) | 7.00\n---")
            .And.Contain("A TVA 5.5 % sur 23.70 | 1.30\nB TVA 10 % sur 1.82 | 0.18\nSIGNATURE FISCALE NF525 | a1b2c3")
            .And.NotContain("{").And.NotContain("d4e5f6");

        receipt.HtBreakdownJson = null;
        receipt.ContextJson = new ReceiptContext("Comptoir", (int)OrderDestination.Takeaway, "", "", "", "", "", "9.9.9", "").ToJson();
        var takeaway = AllText(TicketDocumentBuilder.Receipt(receipt, SampleOrder(), "fr"));
        takeaway.Should().Contain("A TVA 5.5 % | 1.30").And.NotContain("Table |").And.NotContain("Couverts").And.NotContain("Serveur");
    }

    [Fact]
    public void VoidOfByItemReceipt_ShowsNegativeShare()
    {
        AllText(TicketDocumentBuilder.Receipt(ByItemReceipt(-1), SampleOrder(), "fr")).Should().Contain("-1/3 Bordeaux | -8.00");
    }

    [Theory]
    [InlineData("en", "PARTIAL PAYMENT")]
    [InlineData("ar", "دفع جزئي")]
    public void Arabic_And_English_Labels(string language, string mention)
    {
        AllText(TicketDocumentBuilder.Receipt(ByItemReceipt(), SampleOrder(), language)).Should().Contain(mention).And.Contain("1/3 Bordeaux");
    }

    [Fact]
    public void Receipt_Full_NoPartialMention()
    {
        var text = AllText(TicketDocumentBuilder.Receipt(FrozenReceipt(), SampleOrder(), "fr"));
        text.Should().Contain("Maison Figée\n3 rue Fixe\n69000 Lyon\nSIRET: 11122233300044\nTVA: FR00111222333\nLogiciel: RestaurantPOS v9.9.9\nCertificat: CERT-FIGE")
            .And.Contain("Mode | SUR PLACE")
            .And.Contain("2x Burger figé | 25.00 A\nBleu\n  12.50 x 2\n1x Café figé | 2.00 B\n---")
            .And.NotContain("Burger Rossini").And.NotContain("PARTIEL");
    }

    [Theory]
    [InlineData(1000, "10.00")]
    [InlineData(0, "0.00")]
    public void Receipt_Partial_ShowsCoveredAmount(long coveredBurger, string covered)
    {
        var text = AllText(TicketDocumentBuilder.Receipt(FrozenReceipt(coveredBurger, 0), SampleOrder(), "fr"));
        text.Should().Contain("PAIEMENT PARTIEL\nMontant couvert par ce reçu | " + covered);
    }

    [Fact]
    public void Receipt_VoidOfPartial_ShowsCoveredAmount()
    {
        var receipt = FrozenReceipt(1000, 0);
        foreach (var line in receipt.Lines)
        {
            (line.Quantity, line.LineTtcCents, line.CoveredTtcCents) = (-line.Quantity, -line.LineTtcCents, -line.CoveredTtcCents);
        }

        AllText(TicketDocumentBuilder.Receipt(receipt, SampleOrder(), "fr")).Should().Contain("Montant couvert par ce reçu | -10.00");
    }

    [Fact]
    public void Receipt_FrozenEmptyHeader_UsesTodaysFallbacks()
    {
        var receipt = FrozenReceipt();
        receipt.ContextJson = new ReceiptContext("T7", 1, "", "", "", "", "", "9.9.9", "").ToJson();
        AllText(TicketDocumentBuilder.Receipt(receipt, SampleOrder(), "fr"))
            .Should().Contain("RESTAURANT L'ANTIGRAVITE").And.Contain("SIRET: 88877766600012").And.Contain("TVA: FR12888777666").And.NotContain("Certificat:");
    }

    [Fact]
    public void Receipt_Version1_Unchanged()
    {
        var receipt = SampleReceipt();
        var text = AllText(TicketDocumentBuilder.Receipt(receipt, SampleOrder(), "fr"));
        text.Should().Contain("Mode | À EMPORTER\n---\n2x Burger Rossini | 25.00\n---").And.NotContain("PARTIEL").And.NotContain(" x 2,");
    }

    [Fact]
    public void Reprint_OrderMissing_StillListsLines()
    {
        var text = AllText(TicketDocumentBuilder.ReceiptFallback(FrozenReceipt(), "fr", null, 2));
        text.Should().StartWith("DUPLICATA n°2").And.Contain("Maison Figée").And.Contain("2x Burger figé | 25.00").And.Contain("abc123");
    }
}
