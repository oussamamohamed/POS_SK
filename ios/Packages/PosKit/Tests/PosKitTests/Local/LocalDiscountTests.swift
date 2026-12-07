import Foundation
import Testing
@testable import PosKit

@Suite("LocalPosAPI : remises et gratuités")
struct LocalDiscountTests {
    private static let discountFailed = APIError.server(status: 400, message: "Opération de remise échouée.")
    private static let compFailed = APIError.server(status: 400, message: "Opération de gratuité échouée.")

    private func seat(_ api: LocalPosAPI, _ table: String, _ items: [OrderItemInput]) async throws -> ActiveOrder {
        try await seatTable(api, table, items: items)
        return try #require(try await api.activeOrder(table: table))
    }

    @Test func percentageDiscountReducesTheTotal() async throws {
        let api = try await makeLocalAPI()
        let burger = try await localProduct(api, "Burger Gourmet Rossini")
        let order = try await seat(api, "T1", [localInput(burger)])
        try await api.applyDiscount(orderId: order.orderId, type: .percentage, value: 10, reason: "  Anniversaire  ", operatorId: nil)
        let discounted = try #require(try await api.activeOrder(table: "T1"))
        #expect(discounted.totalTtcAmount == Money(cents: 1755))
        #expect(discounted.globalDiscountType == .percentage && discounted.globalDiscountValue == 10 && discounted.globalDiscountReason == "Anniversaire")
    }

    @Test func fixedDiscountClampsAtZero() async throws {
        let api = try await makeLocalAPI()
        let burger = try await localProduct(api, "Burger Gourmet Rossini")
        let order = try await seat(api, "T1", [localInput(burger)])
        try await api.applyDiscount(orderId: order.orderId, type: .fixedAmount, value: 5, reason: "Geste", operatorId: nil)
        #expect(try await api.activeOrder(table: "T1")?.totalTtcAmount == Money(cents: 1450))
        try await api.applyDiscount(orderId: order.orderId, type: .fixedAmount, value: 100, reason: "Geste", operatorId: nil)
        #expect(try await api.activeOrder(table: "T1")?.totalTtcAmount == .zero)
    }

    @Test func discountValidationLeavesTheOrderUntouched() async throws {
        let api = try await makeLocalAPI()
        let burger = try await localProduct(api, "Burger Gourmet Rossini")
        let order = try await seat(api, "T1", [localInput(burger)])
        let invalid: [(DiscountType, Decimal, String)] = [(.percentage, 101, "Trop"), (.percentage, -5, "Négatif"), (.fixedAmount, -1, "Négatif"), (.percentage, 10, "   ")]
        for (type, value, reason) in invalid {
            await #expect(throws: Self.discountFailed) { try await api.applyDiscount(orderId: order.orderId, type: type, value: value, reason: reason, operatorId: nil) }
        }
        await #expect(throws: Self.discountFailed) { try await api.applyDiscount(orderId: UUID(), type: .percentage, value: 10, reason: "Inconnue", operatorId: nil) }
        let after = try #require(try await api.activeOrder(table: "T1"))
        #expect(after.totalTtcAmount == Money(cents: 1950) && after.globalDiscountType == nil && after.globalDiscountValue == 0)
    }

    @Test func discountWithMoreThanTwoDecimalsIsRefused() async throws {
        let api = try await makeLocalAPI()
        let burger = try await localProduct(api, "Burger Gourmet Rossini")
        let order = try await seat(api, "T1", [localInput(burger)])
        let tooPrecise = APIError.server(status: 400, message: "La valeur de la remise est limitée à 2 décimales.")
        for (type, value) in [(DiscountType.fixedAmount, Decimal(string: "1.005")!), (.percentage, Decimal(string: "12.345")!)] {
            await #expect(throws: tooPrecise) { try await api.applyDiscount(orderId: order.orderId, type: type, value: value, reason: "Geste", operatorId: nil) }
        }
        try await api.applyDiscount(orderId: order.orderId, type: .percentage, value: Decimal(string: "12.35")!, reason: "Geste", operatorId: nil)
    }

    @Test func removeDiscountRestoresTheTotal() async throws {
        let api = try await makeLocalAPI()
        let burger = try await localProduct(api, "Burger Gourmet Rossini")
        let order = try await seat(api, "T1", [localInput(burger)])
        try await api.applyDiscount(orderId: order.orderId, type: .percentage, value: 50, reason: "Test", operatorId: nil)
        try await api.removeDiscount(orderId: order.orderId)
        let restored = try #require(try await api.activeOrder(table: "T1"))
        #expect(restored.totalTtcAmount == Money(cents: 1950) && restored.globalDiscountType == nil && restored.globalDiscountReason == nil)
        await #expect(throws: APIError.notFound("Commande introuvable.")) { try await api.removeDiscount(orderId: UUID()) }
    }

    @Test func compItemZeroesTheLine() async throws {
        let api = try await makeLocalAPI()
        let burger = try await localProduct(api, "Burger Gourmet Rossini")
        let cafe = try await localProduct(api, "Café Gourmand")
        let order = try await seat(api, "T1", [localInput(burger), localInput(cafe)])
        let burgerLine = try #require(order.lines.first { $0.productName == burger.name })
        try await api.compItem(orderId: order.orderId, lineId: burgerLine.lineId, reason: "Erreur de cuisine", operatorId: nil)
        let after = try #require(try await api.activeOrder(table: "T1"))
        #expect(after.totalTtcAmount == Money(cents: 850))
        #expect(after.lines.first { $0.lineId == burgerLine.lineId }?.isComp == true)
        await #expect(throws: Self.compFailed) { try await api.compItem(orderId: order.orderId, lineId: burgerLine.lineId, reason: "  ", operatorId: nil) }
        await #expect(throws: Self.compFailed) { try await api.compItem(orderId: order.orderId, lineId: UUID(), reason: "Inconnue", operatorId: nil) }
        await #expect(throws: Self.compFailed) { try await api.compItem(orderId: UUID(), lineId: burgerLine.lineId, reason: "Inconnue", operatorId: nil) }
    }

    /// Miroir de `LineDiscount_AppliesPercentToOneLineValidatesAndClears` (.NET).
    @Test func lineDiscountAppliesToOneLineIsAuditedAndClears() async throws {
        let path = temporaryDatabasePath()
        defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) } }
        let api = try LocalPosAPI(path: path)
        _ = try await api.login(pin: "1234")
        let burger = try await localProduct(api, "Burger Gourmet Rossini")
        let cafe = try await localProduct(api, "Café Gourmand")
        let order = try await seat(api, "T1", [localInput(burger), localInput(cafe)])
        let burgerLine = try #require(order.lines.first { $0.productName == burger.name })
        let cafeLine = try #require(order.lines.first { $0.productName == cafe.name })

        await #expect(throws: Self.discountFailed) { try await api.discountItem(orderId: order.orderId, lineId: burgerLine.lineId, type: .percentage, value: 10, reason: " ", operatorId: nil) }
        await #expect(throws: Self.discountFailed) { try await api.discountItem(orderId: order.orderId, lineId: burgerLine.lineId, type: .percentage, value: 101, reason: "Fidélité", operatorId: nil) }
        await #expect(throws: APIError.server(status: 400, message: "La valeur de la remise est limitée à 2 décimales.")) {
            try await api.discountItem(orderId: order.orderId, lineId: burgerLine.lineId, type: .percentage, value: Decimal(string: "10.555")!, reason: "Fidélité", operatorId: nil)
        }

        try await api.discountItem(orderId: order.orderId, lineId: burgerLine.lineId, type: .percentage, value: 10, reason: " Fidélité ", operatorId: nil)
        let after = try #require(try await api.activeOrder(table: "T1"))
        #expect(after.totalTtcAmount == Money(cents: 2605))
        #expect(after.lines.first { $0.lineId == burgerLine.lineId }?.discountPercent == 10)
        let audits = try SQLiteDatabase(path: path).query("SELECT * FROM OrderDiscountAudits")
        #expect(audits.count == 1 && audits[0].int("DiscountType") == 0 && audits[0].int("AmountSaved") == 195)
        #expect(audits[0].uuid("OrderItemId") == burgerLine.lineId && audits[0].string("Reason") == "Fidélité")

        try await api.discountItem(orderId: order.orderId, lineId: burgerLine.lineId, type: .percentage, value: 0, reason: "", operatorId: nil)
        #expect(try #require(try await api.activeOrder(table: "T1")).totalTtcAmount == Money(cents: 2800))

        try await api.compItem(orderId: order.orderId, lineId: cafeLine.lineId, reason: "Geste", operatorId: nil)
        await #expect(throws: Self.discountFailed) { try await api.discountItem(orderId: order.orderId, lineId: cafeLine.lineId, type: .percentage, value: 10, reason: "Fidélité", operatorId: nil) }
    }

    /// Miroir de `DiscountOrderItemAsync` (.NET) en montant : économie journalisée, exclusivité avec le %, 0 retire la remise.
    @Test func lineAmountDiscountAppliesIsAuditedAndExcludesPercent() async throws {
        let (api, db) = try await makeLocalAPIWithDatabase()
        let burger = try await localProduct(api, "Burger Gourmet Rossini")
        let cafe = try await localProduct(api, "Café Gourmand")
        let order = try await seat(api, "T1", [localInput(burger), localInput(cafe)])
        let burgerLine = try #require(order.lines.first { $0.productName == burger.name })
        func line() async throws -> OrderLine { try #require(try await api.activeOrder(table: "T1")?.lines.first { $0.lineId == burgerLine.lineId }) }

        await #expect(throws: Self.discountFailed) { try await api.discountItem(orderId: order.orderId, lineId: burgerLine.lineId, type: .fixedAmount, value: Decimal(string: "2.5")!, reason: " ", operatorId: nil) }
        await #expect(throws: Self.discountFailed) { try await api.discountItem(orderId: order.orderId, lineId: burgerLine.lineId, type: .fixedAmount, value: -1, reason: "Fidélité", operatorId: nil) }
        await #expect(throws: Self.discountFailed) { try await api.discountItem(orderId: order.orderId, lineId: burgerLine.lineId, type: .comp, value: 1, reason: "Fidélité", operatorId: nil) }
        await #expect(throws: APIError.server(status: 400, message: "La valeur de la remise est limitée à 2 décimales.")) {
            try await api.discountItem(orderId: order.orderId, lineId: burgerLine.lineId, type: .fixedAmount, value: Decimal(string: "2.505")!, reason: "Fidélité", operatorId: nil)
        }

        try await api.discountItem(orderId: order.orderId, lineId: burgerLine.lineId, type: .fixedAmount, value: Decimal(string: "2.5")!, reason: " Fidélité ", operatorId: nil)
        #expect(try await api.activeOrder(table: "T1")?.totalTtcAmount == Money(cents: 2550))
        var current = try await line()
        #expect(current.discountAmount == Money(cents: 250) && current.discountPercent == 0)
        let audits = try db.query("SELECT * FROM OrderDiscountAudits ORDER BY rowid")
        #expect(audits.count == 1 && audits[0].int("DiscountType") == 1 && audits[0].decimal("Value") == Decimal(string: "2.5"))
        #expect(audits[0].int("AmountSaved") == 250 && audits[0].uuid("OrderItemId") == burgerLine.lineId && audits[0].string("Reason") == "Fidélité")

        // Montant au-delà du prix : la ligne tombe à 0 ; économie = TTC avant (déjà remisé de 2,50 €) − 0.
        try await api.discountItem(orderId: order.orderId, lineId: burgerLine.lineId, type: .fixedAmount, value: 50, reason: "Geste", operatorId: nil)
        #expect(try await api.activeOrder(table: "T1")?.totalTtcAmount == Money(cents: 850))
        #expect(try db.query("SELECT AmountSaved FROM OrderDiscountAudits ORDER BY rowid").last?.int("AmountSaved") == 1700)

        // Exclusivité : le % remet le montant à 0.
        try await api.discountItem(orderId: order.orderId, lineId: burgerLine.lineId, type: .percentage, value: 10, reason: "Fidélité", operatorId: nil)
        current = try await line()
        #expect(current.discountPercent == 10 && current.discountAmount == .zero)
        #expect(try await api.activeOrder(table: "T1")?.totalTtcAmount == Money(cents: 2605))

        try await api.discountItem(orderId: order.orderId, lineId: burgerLine.lineId, type: .fixedAmount, value: 0, reason: "", operatorId: nil)
        current = try await line()
        #expect(current.discountPercent == 0 && current.discountAmount == .zero)
        #expect(try await api.activeOrder(table: "T1")?.totalTtcAmount == Money(cents: 2800))
        #expect(try db.query("SELECT * FROM OrderDiscountAudits").count == 3)
    }

    /// Reçu version 4 : la remise en montant est figée et signée ; l'annulation la reprend positive.
    @Test func amountDiscountIsFrozenInTheVersion4ReceiptAndItsVoid() async throws {
        let (api, db) = try await makeLocalAPIWithDatabase()
        let burger = try await localProduct(api, "Burger Gourmet Rossini")
        let cafe = try await localProduct(api, "Café Gourmand")
        let order = try await seat(api, "T1", [localInput(burger), localInput(cafe)])
        let burgerLine = try #require(order.lines.first { $0.productName == burger.name })
        try await api.discountItem(orderId: order.orderId, lineId: burgerLine.lineId, type: .fixedAmount, value: Decimal(string: "2.5")!, reason: "Fidélité", operatorId: nil)
        let discounted = try #require(try await api.activeOrder(table: "T1"))
        _ = try await api.pay(localPayment(discounted, table: "T1", tenders: [localTender(.creditCard, 2550)]))
        let original = try #require(try db.query("SELECT Id FROM FiscalReceipts").first?.uuid("Id"))
        _ = try await api.voidReceipt(receiptId: original)
        let rows = try db.query(
            "SELECT r.HashVersion AS V, l.DiscountAmountCents AS D, l.LineTtcCents AS T FROM FiscalReceiptLines l JOIN FiscalReceipts r ON r.Id = l.ReceiptId WHERE l.OrderItemId = ? ORDER BY r.SequenceNumber",
            [.uuid(burgerLine.lineId)]
        )
        #expect(rows.map { $0.int("V") } == [4, 4] && rows.map { $0.int("D") } == [250, 250] && rows.map { $0.int("T") } == [1700, -1700])
        #expect(try LocalFiscalRepository(db: db).verifyChains().isEmpty)
    }

    @Test func discountsAreAudited() async throws {
        let path = temporaryDatabasePath()
        defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) } }
        let api = try LocalPosAPI(path: path)
        _ = try await api.login(pin: "1234")
        let burger = try await localProduct(api, "Burger Gourmet Rossini")
        let order = try await seat(api, "T1", [localInput(burger, quantity: 2)])
        let operatorId = UUID()
        try await api.applyDiscount(orderId: order.orderId, type: .percentage, value: 10, reason: "  Geste commercial  ", operatorId: operatorId)
        let lineId = try #require(order.lines.first?.lineId)
        try await api.compItem(orderId: order.orderId, lineId: lineId, reason: "Erreur de cuisine", operatorId: operatorId)

        let reader = try SQLiteDatabase(path: path)
        let audits = try reader.query("SELECT * FROM OrderDiscountAudits ORDER BY rowid")
        #expect(audits.count == 2)
        #expect(audits[0].int("DiscountType") == 0 && audits[0].decimal("Value") == 10 && audits[0].int("AmountSaved") == 390)
        #expect(audits[0].string("Reason") == "Geste commercial" && audits[0].uuid("AuthorizedByOperatorId") == operatorId && audits[0].uuid("OrderItemId") == nil)
        #expect(audits[1].int("DiscountType") == 2 && audits[1].int("AmountSaved") == 3900 && audits[1].uuid("OrderItemId") == lineId)
        #expect(audits[1].string("Reason") == "Erreur de cuisine")
    }

    @Test func discountCallsNeedLogin() async throws {
        let api = try LocalPosAPI(path: ":memory:")
        await #expect(throws: APIError.unauthorized) { try await api.applyDiscount(orderId: UUID(), type: .percentage, value: 10, reason: "x", operatorId: nil) }
        await #expect(throws: APIError.unauthorized) { try await api.removeDiscount(orderId: UUID()) }
        await #expect(throws: APIError.unauthorized) { try await api.compItem(orderId: UUID(), lineId: UUID(), reason: "x", operatorId: nil) }
    }

    @Test func compingTwiceIsRefusedWithoutASecondAudit() async throws {
        let path = temporaryDatabasePath()
        defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) } }
        let api = try LocalPosAPI(path: path)
        _ = try await api.login(pin: "1234")
        let burger = try await localProduct(api, "Burger Gourmet Rossini")
        let order = try await seat(api, "T1", [localInput(burger)])
        let lineId = try #require(order.lines.first?.lineId)
        try await api.compItem(orderId: order.orderId, lineId: lineId, reason: "Erreur", operatorId: nil)
        await #expect(throws: Self.compFailed) { try await api.compItem(orderId: order.orderId, lineId: lineId, reason: "Encore", operatorId: nil) }
        let reader = try SQLiteDatabase(path: path)
        #expect(try reader.query("SELECT * FROM OrderDiscountAudits").count == 1)
    }
}
