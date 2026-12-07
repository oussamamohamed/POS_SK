import Foundation
import Testing
@testable import PosKit

/// Tests de contrat : les fixtures sont de vraies réponses capturées sur `RestaurantPos.Api`.
/// Si le backend change un format, ces tests cassent avant l'iPad.
@Suite("Contrats JSON de l'API")
struct ContractDecodingTests {
    static func fixture(_ name: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    func decode<T: Decodable>(_ type: T.Type, _ name: String) throws -> T {
        try PosJSON.makeDecoder().decode(T.self, from: Self.fixture(name))
    }

    @Test func decodesReservationsAndHidesThePhoneFromWaiters() throws {
        let manager = try decode([Reservation].self, "reservations_manager")
        let waiter = try decode([Reservation].self, "reservations_waiter")
        #expect(manager.count == waiter.count && !manager.isEmpty)
        #expect(manager.contains { $0.phone != nil && $0.hasPhone })
        #expect(waiter.allSatisfy { $0.phone == nil })
        #expect(waiter.contains { $0.hasPhone })
        #expect(manager.contains { $0.isWaitlist } && manager.contains { $0.status == .booked })
    }

    @Test func decodesMenuAnalysis() throws {
        let report = try decode(MenuAnalysisReport.self, "menu_analysis")
        #expect(!report.items.isEmpty)
        #expect(report.missingCostCount == report.items.filter(\.missingCost).count)
        #expect(report.items.contains { $0.class != nil } && report.items.contains { $0.missingCost && $0.class == nil })
        let classified = try #require(report.items.first { $0.class != nil })
        #expect(classified.unitCost != nil && classified.unitMarginHt != nil && classified.profitable != nil)
    }

    @Test func decodesTakings() throws {
        let report = try decode(TakingsReport.self, "takings")
        #expect(report.isHourly && report.series.count == 24 && report.compare == "lastWeek")
        #expect(report.series.contains { $0.current.cents > 0 })
        #expect(report.totalTtc.cents == report.series.reduce(0) { $0 + $1.current.cents })
        #expect(!report.paymentMethods.isEmpty && !report.staffPerformance.isEmpty)
        #expect(!report.categories.isEmpty && !report.topProducts.isEmpty && !report.vat.isEmpty)
        #expect(report.tipsTotalTtc.cents == report.tipsByServer.reduce(0) { $0 + $1.tipsTtc.cents })
    }

    @Test func decodesTakingsReceiptsAndJournal() throws {
        let receipts = try decode([TakingsReceipt].self, "takings_receipts")
        #expect(!receipts.isEmpty && receipts.allSatisfy { !$0.receiptNumber.isEmpty })
        let journal = try decode([JournalEntry].self, "takings_journal")
        #expect(!journal.isEmpty && journal.allSatisfy { !$0.eventType.isEmpty })
    }

    @Test func decodesProductCostForManagers() throws {
        let products = try decode([Product].self, "products_with_cost")
        #expect(products.contains { $0.cost != nil })
    }

    @Test func decodesProductAllergensAndAvailability() throws {
        let products = try decode([Product].self, "products_with_allergens")
        let flagged = try #require(products.first { $0.allergensDeclared })
        #expect(flagged.declaredAllergens == ["gluten", "milk"] && flagged.allergensOverridden && flagged.isOutOfStock)
        // Produit jamais renseigné : « non renseigné » (≠ « aucun »), disponible.
        let untouched = try #require(products.first { !$0.allergensDeclared })
        #expect(untouched.allergenMask == 0 && !untouched.isOutOfStock)
    }

    @Test func decodesIngredientsAndRecipe() throws {
        let ingredients = try decode([Ingredient].self, "ingredients")
        #expect(ingredients.count == 3 && ingredients.allSatisfy { !$0.isPreparation && $0.yieldMilli == nil })
        let recipe = try decode(Recipe.self, "recipe")
        #expect(recipe.lines.count == 3 && recipe.costCents == 443 && recipe.allergenMask == 65)
    }

    @Test func decodesStockAlerts() throws {
        let alerts = try decode(StockAlerts.self, "stock_alerts")
        #expect(!alerts.lowStock.isEmpty && alerts.lowStock.allSatisfy { $0.stockMilli <= $0.lowStockMilli })
    }

    @Test func decodesCashSessionAndAlerts() throws {
        let session = try decode(CashSession.self, "cash_session")
        #expect(session.openingFloatCents == 10_000 && session.movements.count == 1 && session.count?.varianceCents == -200 && session.expectedCents == 13_800)
        let alerts = try decode([PilotAlert].self, "alerts")
        #expect(alerts.count == 1 && alerts[0].ruleType == AlertRuleType.voidsCount && alerts[0].state == "resolved" && alerts[0].resolutionNote != nil)
        #expect(alerts[0].detailInt("count") == 4)
    }

    @Test func decodesInsightsAndDailySummary() throws {
        let insights = try decode(Insights.self, "insights")
        #expect(insights.cards.map(\.metric) == ["cumulativeTtc", "avgTicket", "perCover"] && insights.cards[1].deltaPercent == -20 && !insights.insufficientData && insights.cards[0].titleKey == "insights.cumulative_ttc")
        let summary = try decode(DailySummary.self, "daily_summary")
        #expect(summary.totalSalesTtcCents == 6_450 && summary.paymentTotalsCents["Cash"] == 3_450 && summary.tipsByServer.first?.tipsCents == 250 && summary.cash?.varianceCents == -50 && summary.closureSequence == 1)
    }

    @Test func decodesPrinterTextMode() throws {
        let printers = try decode([Printer].self, "printers")
        #expect(printers.contains { $0.textMode })
    }

    @Test func printerWithoutTextModeDecodesFalse() throws {
        let json = #"{"id":"3f2504e0-4f89-11d3-9a0c-0305e82c3301","name":"P","ipAddress":"1.2.3.4","port":9100,"paperWidthMm":80,"openCashDrawerOnReceipt":false,"assignedStationIds":[],"isActive":true}"#
        #expect(try JSONDecoder().decode(Printer.self, from: Data(json.utf8)).textMode == false)
    }

    @Test func decodesZClosurePrintQueued() throws {
        #expect(try decode(FiscalReport.self, "z_closure").printQueued != nil)
    }

    @Test func decodesFiscalVerification() throws {
        let verify = try decode(FiscalVerificationResult.self, "verify")
        #expect(verify.isValid)
        #expect(verify.chains.count == 5)
        #expect(verify.chains.contains { $0.chain == "receipts" && $0.checkedCount == 812 })
    }

    @Test func decodesPeriodClosures() throws {
        let closures = try decode([FiscalPeriodClosure].self, "period_closures")
        #expect(closures.count == 1)
        let first = closures[0]
        #expect(first.periodType == .monthly)
        #expect(first.periodKey == "2026-08")
        #expect(first.closureSequence == 1)
        #expect(first.totalTtc == Money(cents: 154550))
        #expect(first.dailyClosureCount == 31)
    }

    @Test func login() throws {
        let login = try decode(LoginResponse.self, "login")
        #expect(login.success)
        #expect(login.role == .floorManager)
        #expect(login.operatorName == "Alexandre Dupont (Manager)")
    }

    @Test func catalog() throws {
        let categories = try decode([MenuCategory].self, "categories")
        let products = try decode([Product].self, "products")
        #expect(categories.count == 5)
        #expect(categories.first?.symbolName == "leaf")
        let burger = try #require(products.first { $0.name == "Burger Gourmet Rossini" })
        #expect(burger.price == Money(cents: 1950))
        #expect(burger.modifierGroups.count == 2)
        #expect(burger.modifierGroups[0].isMandatory)
        #expect(burger.modifierGroups[0].options.contains { $0.isDefault })
        #expect(products.contains { $0.isQuickKey })
    }

    @Test func gridLayout() throws {
        let layout = try decode(TouchGridLayout.self, "grid_layout")
        #expect(layout.columnsCount * layout.rowsCount == layout.positions.count)
        #expect(layout.slots.contains { $0.productId != nil })
    }

    @Test func linesQuoteAndOrderAmounts() throws {
        let quote = try decode(LinesQuote.self, "lines_quote")
        #expect(quote.amount == Money(cents: 800) && quote.vatByRate["20"] == Money(cents: 133) && quote.lines.first?.amount == Money(cents: 800))
        let order = try decode(ActiveOrder.self, "active_order_by_item")
        #expect(order.lines.first?.netAmount == Money(cents: 2200) && order.lines.first?.paidAmount == Money(cents: 800))
        #expect(try decode(ActiveOrder.self, "table_order").lines.first?.netAmount == nil)
    }

    @Test func tablesAndOrders() throws {
        let tables = try decode([DiningTable].self, "tables")
        #expect(tables.count >= 8)
        let order = try decode(ActiveOrder.self, "table_order")
        #expect(order.lines.first?.course == .suite)
        #expect(order.lines.first?.seatNumber == 2)
        #expect(order.lines.first?.modifiersPriceExtra == Money(cents: 250))
        #expect(order.destination == .takeaway)
        // Capture d'un serveur antérieur au reste dû : champs absents, le ticket garde le TTC.
        #expect(order.amountPaidTtc == nil && order.amountDueTtc == nil)
        let discounted = try decode(ActiveOrder.self, "table_order_discounted")
        #expect(discounted.amountPaidTtc == .zero)
        #expect(discounted.amountDueTtc == discounted.totalTtcAmount)
        #expect(discounted.globalDiscount == GlobalDiscount(type: .fixedAmount, value: 2, reason: "Geste"))
        // Même calcul que le serveur : 22,00 € − 2,00 € = 20,00 €
        let totals = OrderMath.totals(lines: discounted.lines.map(CartLine.init(serverLine:)), destination: discounted.destination, discount: discounted.globalDiscount)
        #expect(totals.totalTtc == discounted.totalTtcAmount)
    }

    @Test func payment() throws {
        let result = try decode(PaymentResult.self, "pay_partial")
        #expect(result.totalPaid == Money(cents: 500))
        #expect(result.remainingBalance == Money(cents: 700))
    }

    @Test func kitchen() throws {
        let tickets = try decode([KitchenTicket].self, "kds_tickets")
        let ticket = try #require(tickets.first)
        #expect(ticket.stationId == "HOT_KITCHEN")
        #expect(ticket.items.first?.modifiersSummary == "À Point")
        #expect(ticket.dispatchedAtUtc != nil)
    }

    @Test func ticketItemDecodesCancelledStatusAndQuantity() throws {
        let items = try #require(try decode([KitchenTicket].self, "kds_tickets").first?.items)
        #expect(items.map(\.seatNumber) == [2, nil, nil])
        #expect(items[0].status == .pending)
        #expect(items[0].cancelledQuantity == 0)
        #expect(items[1].status == .cancelled)
        #expect(items[1].cancelledQuantity == 3)
        #expect(items[2].status == .pending)
        #expect(items[2].cancelledQuantity == 1)
    }

    /// Serveur antérieur à l'annulation de ligne : ni `cancelledQuantity` ni statut 3 ; l'article reste actif, rien d'annulé.
    @Test func ticketItemFromAnOlderServerDecodesWithNothingCancelled() throws {
        let old = #"[{"id":"01a0d512-7507-787a-a14d-41d91888944d","tableNumber":"T1","stationId":"HOT_KITCHEN","status":1,"items":[{"id":"01a0d512-7507-7a58-9c9c-1011de681c54","productName":"Burger","quantity":2,"modifiersSummary":"À Point","kitchenComment":null,"status":0}]}]"#
        let item = try #require(try PosJSON.makeDecoder().decode([KitchenTicket].self, from: Data(old.utf8)).first?.items.first)
        #expect(item.status == .pending && item.cancelledQuantity == 0 && item.quantity == 2)
    }

    @Test func fiscal() throws {
        let x = try decode(FiscalReport.self, "x_report")
        #expect(x.receiptCount == 3)
        #expect(x.sortedVat.map(\.rate) == ["10.0", "20.0"])
        #expect(x.sortedPayments.contains { $0.method == PaymentMethod.creditCard.label })
        let z = try decode(FiscalReport.self, "z_closure")
        #expect(z.closureSequence == 1)
        #expect(z.signatureHash?.count == 64)
        #expect(z.closedAtUtc != nil)
    }

    @Test func dashboard() throws {
        let dashboard = try decode(FinancialDashboard.self, "dashboard")
        #expect(dashboard.kpis.totalOrdersCount == 3)
        #expect(!dashboard.topProducts.isEmpty)
    }

    @Test func staffPrintersRooms() throws {
        let staff = try decode([StaffMember].self, "staff")
        #expect(staff.contains { $0.role == .kitchenStaff })
        let printers = try decode([Printer].self, "printers")
        #expect(printers.contains { $0.openCashDrawerOnReceipt })
        let rooms = try decode([HotelRoom].self, "rooms")
        #expect(rooms.first?.availableCredit == Money(cents: 30000))
    }

    @Test func happyHour() throws {
        let status = try decode(HappyHourStatus.self, "hh_status_active")
        #expect(status.isActive && status.isOverride)
        #expect(status.currentWindow?.remainingMinutes == 30)
        let pricing = try decode(HappyHourPricingTable.self, "hh_pricing")
        #expect(pricing.items.allSatisfy { $0.happyHourPrice < $0.standardPrice })
        let schedules = try decode([HappyHourSchedule].self, "hh_schedules")
        #expect(schedules.first?.daysLabel == "Lun, Mar, Mer, Jeu, Ven")
        #expect(schedules.first?.priceRules.contains { $0.fixedPrice == Money(cents: 500) } == true)
    }

    @Test func networkAndSync() throws {
        let info = try decode(NetworkInfo.self, "network_info")
        #expect(info.port == 5000)
        let sync = try decode(SyncStatus.self, "sync_status")
        #expect(sync.pendingMessages == 0)
        #expect(try decode([HeldOrder].self, "held_empty").isEmpty)
    }

    @Test func devicePairing() throws {
        let paired = try decode(PairResponse.self, "pair_response")
        #expect(paired.terminalId == "T01")
        #expect(paired.role == "Caisse")
        #expect(!paired.token.isEmpty)
        #expect(DeviceCredentials(paired).serverName == paired.serverName)
    }

    @Test func heldOrderMoneyObject() throws {
        let json = #"[{"holdId":"01a0d512-eff4-7686-bb06-f2f24d8f144a","terminalId":"POS_A","orderId":"01a0d512-efbe-7616-9e70-f1bd90dd8f51","customerLabel":"Client 1","destination":0,"itemCount":1,"totalTtc":{"amountInCents":600,"currency":"EUR"},"heldAtUtc":"2026-09-24T20:19:43.220348+00:00","heldByStaffId":"01a0d511-8720-7f5d-81ce-0844b9372ef1"}]"#
        let held = try PosJSON.makeDecoder().decode([HeldOrder].self, from: Data(json.utf8))
        #expect(held.first?.totalTtc.money == Money(cents: 600))
    }

    @Test(arguments: [
        "2026-09-24T20:18:10.894089+00:00",
        "2026-09-24T00:00:00+02:00",
        "0001-01-01T00:00:00+00:00",
        "2026-09-24T20:19:43.3598547Z",
    ])
    func parsesDotNetDates(_ value: String) {
        #expect(PosJSON.parseDate(value) != nil)
    }

    @Test func unknownEnumValuesDoNotBreakDecoding() throws {
        let statuses = try JSONDecoder().decode([TableStatus].self, from: Data("[0, 3, 42]".utf8))
        #expect(statuses == [.free, .paid, .free])
        #expect(try JSONDecoder().decode(UserRole.self, from: Data(#""admin""#.utf8)) == .admin)
    }

    @Test func settings() throws {
        let settings = try decode(RestaurantSettings.self, "settings")
        #expect(["en", "fr", "ar"].contains(settings.receiptLanguage))
        #expect(settings.companyName == "La Brasserie du Port")
        #expect(settings.addressLines?.contains("Quai de la Douane") == true)
        #expect(settings.siret == "12345678901234")
        #expect(settings.vatNumber == "FR12345678901")
        #expect(settings.certificateNumber == "NF525-2026-001")
        #expect(settings.fiscalYearStartMonth == 1)
        #expect(settings.fiscalYearStartDay == 1)
    }

    @Test func decodesSettingsWithKitchenLanguage() throws {
        let s = try decode(RestaurantSettings.self, "settings")
        #expect(["en", "fr", "ar"].contains(s.kitchenTicketLanguage))
    }

    @Test func settingsWithoutKitchenLanguageFallsBackToReceipt() throws {
        let s = try JSONDecoder().decode(RestaurantSettings.self, from: Data(#"{"receiptLanguage":"ar"}"#.utf8))
        #expect(s.kitchenTicketLanguage == "ar")
    }

    @Test func decodesCategoryStation() throws {
        let cats = try decode([MenuCategory].self, "categories")
        #expect(cats.contains { $0.preparationStationId == "BAR" })
        #expect(cats.contains { $0.preparationStationId == nil })
    }

    @Test func decodesPrinterStatusAndJobs() throws {
        let statuses = try decode([PrinterStatus].self, "printer_status")
        #expect(!statuses.isEmpty)
        #expect(statuses.contains { $0.isOnline == nil })
        #expect(statuses.contains { $0.isOnline == false && $0.pendingCount > 0 && $0.sinceUtc != nil })
        let jobs = try decode([PrintJobInfo].self, "print_jobs")
        #expect(!jobs.isEmpty)
        #expect(jobs.allSatisfy { ["Pending", "Failed", "Sent", "Cancelled"].contains($0.status) })
        #expect(jobs.contains { $0.duplicateNumber == 1 && $0.duplicateOfDocumentId != nil })
    }

    @Test func decodesPrintQueuedOnPayment() throws {
        #expect(try decode(PaymentResult.self, "pay_partial").printQueued == false)
    }
}
