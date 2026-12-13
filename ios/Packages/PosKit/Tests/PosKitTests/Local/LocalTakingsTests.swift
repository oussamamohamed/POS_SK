import Foundation
import Testing
@testable import PosKit

@Suite("LocalPosAPI : encaissements")
struct LocalTakingsTests {
    private func today() -> (from: Date, to: Date, offset: Int) {
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: Date())
        return (start, calendar.date(byAdding: .day, value: 1, to: start)!, calendar.timeZone.secondsFromGMT(for: Date()) / 60)
    }

    @Test func reportsTheDaysReceiptsByLocalHourWithPaymentsAndServers() async throws {
        let api = try await makeLocalAPI()
        let burger = try await localProduct(api, "Burger Gourmet Rossini")
        try await seatTable(api, "T1", covers: 3, items: [localInput(burger, quantity: 2)])
        let order = try #require(try await api.activeOrder(table: "T1"))
        let totalCents = order.totalTtcAmount?.cents ?? 0
        _ = try await api.pay(localPayment(order, table: "T1", tenders: [localTender(.cash, totalCents)]))

        let day = today()
        let report = try await api.takings(from: day.from, to: day.to, tzOffsetMinutes: day.offset, compare: nil)

        #expect(report.totalTtc == Money(cents: totalCents))
        #expect(report.tablesTurned == 1 && report.covers >= 1)
        #expect(report.isHourly && report.compare == "lastWeek")
        #expect(report.series.count == 24 && report.series.reduce(0) { $0 + $1.current.cents } == totalCents)
        let hourNow = Calendar.current.component(.hour, from: Date())
        #expect(report.series[hourNow].current.cents == totalCents)
        #expect(report.paymentMethods.count == 1 && report.paymentMethods[0].percentageOfTotal == 100)
        #expect(report.staffPerformance.count == 1 && report.staffPerformance[0].totalSalesTtc == Money(cents: totalCents))
        #expect(report.compareTotalTtc == .zero && report.deltaPercent == nil)
        #expect(report.categories.reduce(0) { $0 + $1.quantity } == 2)
        #expect(report.topProducts.first?.productName == "Burger Gourmet Rossini")
        #expect(report.voidsCount == 0 && report.discountsTtc == .zero && report.compsTtc == .zero)
        #expect(!report.vat.isEmpty && report.vat.reduce(0) { $0 + $1.baseHt.cents + $1.vat.cents } == totalCents)
    }

    @Test func dashboardReportsTheDaysSalesInsteadOfFailing() async throws {
        let api = try await makeLocalAPI()
        let burger = try await localProduct(api, "Burger Gourmet Rossini")
        try await seatTable(api, "T1", covers: 2, items: [localInput(burger, quantity: 2)])
        let order = try #require(try await api.activeOrder(table: "T1"))
        let totalCents = order.totalTtcAmount?.cents ?? 0
        _ = try await api.pay(localPayment(order, table: "T1", tenders: [localTender(.cash, totalCents)]))

        let day = today()
        let dashboard = try await api.dashboard(from: day.from, to: day.to)
        #expect(dashboard.kpis.totalSalesTtc == Money(cents: totalCents) && dashboard.kpis.totalOrdersCount == 1)
        #expect(dashboard.kpis.totalSalesHt.cents > 0 && dashboard.kpis.totalSalesHt.cents < totalCents)
        #expect(dashboard.services.reduce(0) { $0 + $1.salesTtc.cents } == totalCents)
        #expect(dashboard.topProducts.first?.productName == "Burger Gourmet Rossini" && dashboard.topProducts.first?.quantitySold == 2)
        #expect(dashboard.paymentMethods.count == 1 && dashboard.staffPerformance.count == 1)
    }

    @Test func demoSalesFillTheDashboard() async throws {
        let api = try LocalPosAPI(path: ":memory:")
        try await api.seedDemoSales()
        let day = today()
        let dashboard = try await api.dashboard(from: day.from, to: day.to)
        #expect(dashboard.kpis.totalOrdersCount == 4 && dashboard.kpis.totalSalesTtc.cents > 0)
        #expect(dashboard.paymentMethods.count == 3 && dashboard.staffPerformance.count == 1)
        #expect(dashboard.topProducts.count == 10 || dashboard.topProducts.count > 5)
    }

    @Test func demoSalesCoverTwoWeeksOfClosedDays() async throws {
        let api = try LocalPosAPI(path: ":memory:", seed: .demoWithRecipes)
        try await api.seedDemoSales()
        let day = today()
        let from = Calendar.current.date(byAdding: .day, value: -14, to: day.from)!

        let past = try await api.takingsReceipts(from: from, to: day.from.addingTimeInterval(-1))
        #expect(Set(past.map { Calendar.current.startOfDay(for: $0.atUtc) }).count == 14)
        #expect(past.filter(\.isCredit).count >= 2)
        #expect(try await api.latestClosure(terminalId: "T01")?.closureSequence == 14)
        #expect(try await api.xReport(terminalId: "T01").receiptCount == 4) // le Z de la veille ne laisse que les ventes du jour
        #expect(try await api.stockMovements(ingredientId: nil, from: from, to: day.from.addingTimeInterval(-1)).isEmpty == false)
        #expect(try await api.verifyChains().chains.allSatisfy(\.isValid))

        // Pourboires, remises et offerts restent au jour de leur commande.
        let todayReport = try await api.takings(from: day.from, to: day.to, tzOffsetMinutes: day.offset, compare: nil)
        #expect(todayReport.tipsTotalTtc == Money(cents: 800) && todayReport.discountsTtc == .zero && todayReport.compsTtc == .zero)
        let pastReport = try await api.takings(from: from, to: day.from, tzOffsetMinutes: day.offset, compare: nil)
        #expect(pastReport.discountsTtc.cents > 0 && pastReport.compsTtc.cents > 0 && pastReport.voidsCount >= 2)

        // Toute la carte, articles ajoutés compris, se vend dans l'historique (un nom de panier mal écrit serait ignoré en silence).
        let catalog = try await api.products()
        let sold = try await api.menuAnalysis(from: from, to: day.to, categoryId: nil).items.filter { $0.quantity > 0 }
        #expect(catalog.count == 35 && Set(sold.map(\.name)) == Set(catalog.map(\.name)))

        // Une seconde fois : jamais de reçus antidatés après des reçus existants.
        try await api.seedDemoSales()
        #expect(try await api.latestClosure(terminalId: "T01")?.closureSequence == 14)
    }

    @Test func demoIncidentsRaiseTheVoidsAlertAndAMissingCost() async throws {
        let api = try LocalPosAPI(path: ":memory:", seed: .demoWithRecipes)
        try await api.seedDemoSales()
        try await api.seedDemoIncidents()
        let day = today()
        #expect(try await api.alerts(state: "open").contains { $0.ruleType == AlertRuleType.voidsCount })
        #expect(try await api.menuAnalysis(from: day.from, to: day.to, categoryId: nil).missingCostCount > 0)
        #expect(try await api.verifyChains().chains.allSatisfy(\.isValid))
    }

    @Test func aWeekIsReportedByDayAgainstThePreviousWeek() async throws {
        let api = try await makeLocalAPI()
        let day = today()
        let from = Calendar.current.date(byAdding: .day, value: -6, to: day.from)!
        let report = try await api.takings(from: from, to: day.to, tzOffsetMinutes: day.offset, compare: nil)
        #expect(!report.isHourly && report.compare == "previous" && report.series.count == 7)
    }

    @Test func listsTheDaysReceiptsAndTodaysJournal() async throws {
        let api = try await makeLocalAPI()
        let burger = try await localProduct(api, "Burger Gourmet Rossini")
        try await seatTable(api, "T1", covers: 2, items: [localInput(burger, quantity: 1)])
        let order = try #require(try await api.activeOrder(table: "T1"))
        let totalCents = order.totalTtcAmount?.cents ?? 0
        _ = try await api.pay(localPayment(order, table: "T1", tenders: [localTender(.cash, totalCents)]))

        let day = today()
        let receipts = try await api.takingsReceipts(from: day.from, to: day.to)
        #expect(receipts.count == 1 && receipts[0].totalTtc == Money(cents: totalCents) && !receipts[0].isCredit && !receipts[0].isCancelled)
        #expect(receipts[0].tableNumber == "T1" && !receipts[0].methods.isEmpty)
        let journal = try await api.journalToday(tzOffsetMinutes: day.offset)
        _ = journal  // le .NET ne journalise pas les ventes : seulement les événements fiscaux et de session
    }

    @Test func aWaiterCannotReadTakings() async throws {
        let api = try await makeLocalAPI(pin: "2468")
        let day = today()
        await #expect(throws: APIError.forbidden("Action réservée à un responsable.")) { try await api.takings(from: day.from, to: day.to, tzOffsetMinutes: day.offset, compare: nil) }
        await #expect(throws: APIError.forbidden("Action réservée à un responsable.")) { try await api.takingsReceipts(from: day.from, to: day.to) }
        await #expect(throws: APIError.forbidden("Action réservée à un responsable.")) { try await api.journalToday(tzOffsetMinutes: day.offset) }
    }

    @Test func deltaIsRelativeToTheReferenceByNow() {
        let report = TakingsReport(fromUtc: Date(), toUtc: Date(), totalTtc: Money(cents: 12_000), compareTotalTtc: Money(cents: 30_000), compareByNowTtc: Money(cents: 10_000), covers: 4, tablesTurned: 2, spendPerCover: Money(cents: 3_000), series: [])
        #expect(report.deltaPercent == 20)
    }
}

@Suite("JournalEntry : résumé")
struct JournalSummaryTests {
    @Test func translatesKnownFieldsAndSkipsOperatorAndTerminal() {
        let entry = JournalEntry(atUtc: Date(), eventType: "DUPLICATE_PRINTED", terminalId: "T01", operatorName: "Alex", payloadJson: #"{"receiptNumber":"T01-000003","duplicateNumber":1,"documentType":"receipt","OperatorName":"Alex"}"#)
        let labels = ["journal.field.receiptNumber": "Ticket", "journal.field.duplicateNumber": "N° de duplicata", "journal.field.documentType": "Document", "journal.doc.receipt": "Ticket"]
        #expect(entry.summary(translate: { labels[$0] }) == "Alex · T01 · Document : Ticket · N° de duplicata : 1 · Ticket : T01-000003")
        #expect(entry.summary().contains("duplicateNumber : 1"))
    }
}
