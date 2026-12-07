import Foundation
import Testing
@testable import PosKit

@Suite("LocalPosAPI : paiement par article")
struct LocalPayByItemTests {
    private func seat(_ api: LocalPosAPI, quantity: Int = 1) async throws -> ActiveOrder {
        let burger = try await localProduct(api, "Burger Gourmet Rossini")
        try await seatTable(api, "T1", items: [localInput(burger, quantity: quantity)])
        return try #require(try await api.activeOrder(table: "T1"))
    }

    private func byItem(_ order: ActiveOrder, _ amount: Int, quantity: Int = 1, sharedBy: Int, line: OrderLine? = nil) -> PaymentRequest {
        var request = localPayment(order, table: "T1", tenders: [localTender(.cash, amount)])
        request.lines = [LineSelection(orderItemId: (line ?? order.lines[0]).lineId, quantity: quantity, sharedBy: sharedBy)]
        return request
    }

    @Test func burgerSharedBy3_IssuesReceiptV3() async throws {
        let (api, db) = try await makeLocalAPIWithDatabase()
        let order = try await seat(api)
        let result = try await api.pay(byItem(order, 650, sharedBy: 3))
        #expect(result.totalPaid == Money(cents: 650) && result.remainingBalance == Money(cents: 1300))
        let receipt = try #require(try db.query("SELECT * FROM FiscalReceipts").first)
        #expect(receipt.int("HashVersion") == 4 && receipt.int("TotalTtcAmount") == 650)
        let line = try #require(try db.query("SELECT * FROM FiscalReceiptLines").first)
        #expect(line.int("CoveredTtcCents") == 650 && line.int("PaidQuantity") == 1 && line.int("SharedBy") == 3)
        #expect(try LocalFiscalRepository(db: db).verifyChains().isEmpty)
    }

    @Test func amountMismatch_WritesNothing() async throws {
        let (api, db) = try await makeLocalAPIWithDatabase()
        let order = try await seat(api)
        await #expect(throws: APIError.server(status: 400, message: "Les règlements ne correspondent pas aux articles choisis.")) {
            try await api.pay(byItem(order, 700, sharedBy: 3))
        }
        #expect(try db.query("SELECT COUNT(*) AS n FROM FiscalReceipts").first?.int("n") == 0)
    }

    @Test func exhaustedLine_Is409() async throws {
        let (api, db) = try await makeLocalAPIWithDatabase()
        let burger = try await localProduct(api, "Burger Gourmet Rossini")
        let other = try await localProduct(api, "Tiramisu Maison")
        try await seatTable(api, "T1", items: [localInput(burger), localInput(other)])
        let order = try #require(try await api.activeOrder(table: "T1"))
        let first = try #require(order.lines.first { $0.productId == burger.id })
        _ = try await api.pay(byItem(order, first.totalPrice?.cents ?? 0, sharedBy: 1, line: first))
        await #expect(throws: APIError.server(status: 409, message: "Un article de la sélection est déjà payé en totalité.")) {
            try await api.pay(byItem(order, 650, sharedBy: 3, line: first))
        }
        #expect(try db.query("SELECT COUNT(*) AS n FROM FiscalReceipts").first?.int("n") == 1)
    }

    @Test func mixedWithEqualPartsAndRest_SettlesExactly() async throws {
        let (api, db) = try await makeLocalAPIWithDatabase()
        let order = try await seat(api, quantity: 2)
        _ = try await api.pay(byItem(order, 650, quantity: 1, sharedBy: 3))
        _ = try await api.pay(localPayment(order, table: "T1", tenders: [localTender(.cash, 1000)]))
        let last = try await api.pay(localPayment(order, table: "T1", tenders: [localTender(.cash, 2250)]))
        #expect(last.remainingBalance == .zero)
        #expect(try db.query("SELECT COUNT(*) AS n FROM FiscalReceipts").first?.int("n") == 3)
        #expect(try LocalFiscalRepository(db: db).verifyChains().isEmpty)
    }

    @Test func voidThenRepay() async throws {
        let (api, db) = try await makeLocalAPIWithDatabase()
        let order = try await seat(api)
        _ = try await api.pay(byItem(order, 650, sharedBy: 3))
        let receiptId = try #require(try db.query("SELECT Id FROM FiscalReceipts").first?.uuid("Id"))
        _ = try await api.voidReceipt(receiptId: receiptId)
        let again = try await api.pay(byItem(order, 650, sharedBy: 3))
        #expect(again.totalPaid == Money(cents: 650))
    }
}

@Suite("Paiement par article : plan et contrat")
struct PayByItemPlanTests {
    @Test func nextSharedBy_IsPreviousMinusOne() {
        #expect(PaymentPlan.nextSharedBy(after: 3) == 2)
        #expect(PaymentPlan.nextSharedBy(after: 2) == 1)
        #expect(PaymentPlan.nextSharedBy(after: 1) == 1)
    }
}
