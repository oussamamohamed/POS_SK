import Foundation
import Testing
@testable import PosKit

@Suite("LocalPosAPI : reçus fiscaux, annulation et duplicata")
struct LocalFiscalPaymentTests {
    private func seat(_ api: LocalPosAPI, _ table: String = "T1", quantity: Int = 1) async throws -> ActiveOrder {
        let burger = try await localProduct(api, "Burger Gourmet Rossini")
        try await seatTable(api, table, items: [localInput(burger, quantity: quantity)])
        return try #require(try await api.activeOrder(table: table))
    }

    @Test func payingWritesAChainedFiscalReceipt() async throws {
        let (api, db) = try await makeLocalAPIWithDatabase()
        let order = try await seat(api)
        let result = try await api.pay(localPayment(order, table: "T1", tenders: [localTender(.cash, 1950, tendered: 2000)]))
        #expect(result.receiptNumber == "T01-000001" && result.changeGiven == Money(cents: 50))
        let receipt = try #require(try db.query("SELECT * FROM FiscalReceipts").first)
        #expect(receipt.int("TotalTtcAmount") == 1950 && receipt.string("PreviousSignatureHash") == FiscalHashing.genesisHash)
        #expect(receipt.string("SignatureHash") == result.fiscalSignature && receipt.string("TerminalId") == "T01")
        let tender = try #require(try db.query("SELECT * FROM PaymentTenders").first)
        #expect(tender.int("Amount") == 1950 && tender.int("Tendered") == 2000 && tender.int("ChangeGiven") == 50)
        #expect(try LocalFiscalRepository(db: db).verifyChains().isEmpty)
        #expect(try db.query("SELECT 1 AS x FROM sqlite_master WHERE name = 'NonFiscalPayments'").isEmpty)
    }

    @Test func everyReceiptStoresItsHtPerRate_AndSumsToTheReceiptHt() async throws {
        let (api, db) = try await makeLocalAPIWithDatabase()
        let order = try await seat(api)
        _ = try await api.pay(localPayment(order, table: "T1", tenders: [localTender(.creditCard, 1000)]))
        _ = try await api.pay(localPayment(order, table: "T1", tenders: [localTender(.cash, 950)]))
        let rows = try db.query("SELECT * FROM FiscalReceipts ORDER BY SequenceNumber")
        #expect(rows.count == 2)
        for row in rows {
            let json = try #require(row.string("HtBreakdownJson"))
            #expect(FiscalReceiptMathTests.vatSum(json) == row.int("TotalHtAmount"))
        }
    }

    @Test func splitPaymentsProduceLinkedReceipts() async throws {
        let (api, db) = try await makeLocalAPIWithDatabase()
        let order = try await seat(api)
        let first = try await api.pay(localPayment(order, table: "T1", tenders: [localTender(.creditCard, 1000)]))
        let second = try await api.pay(localPayment(order, table: "T1", tenders: [localTender(.cash, 950)]))
        #expect(first.receiptNumber == "T01-000001" && second.receiptNumber == "T01-000002" && second.remainingBalance == .zero)
        let rows = try db.query("SELECT * FROM FiscalReceipts ORDER BY SequenceNumber")
        #expect(rows[1].string("PreviousSignatureHash") == first.fiscalSignature)
        #expect(rows.map { $0.int("TotalTtcAmount") ?? 0 }.reduce(0, +) == 1950)
    }

    @Test func aFreeOrderIsClosedWithAZeroReceipt() async throws {
        let (api, db) = try await makeLocalAPIWithDatabase()
        let order = try await seat(api)
        let line = try #require(order.lines.first)
        try await api.compItem(orderId: order.orderId, lineId: line.lineId, reason: "Geste commercial", operatorId: nil)
        let free = try #require(try await api.activeOrder(table: "T1"))
        let result = try await api.pay(localPayment(free, table: "T1", tenders: []))
        #expect(result.receiptNumber == "T01-000001" && result.totalPaid == .zero && result.remainingBalance == .zero)
        #expect(try db.query("SELECT TotalTtcAmount FROM FiscalReceipts").first?.int("TotalTtcAmount") == 0)
        #expect(try await api.tables().first { $0.tableNumber == "T1" }?.status == .free)
    }

    @Test func emptyTendersStayRefusedWhenSomethingIsDue() async throws {
        let (api, db) = try await makeLocalAPIWithDatabase()
        let order = try await seat(api)
        await #expect(throws: APIError.server(status: 400, message: "Échec de l'encaissement.")) {
            try await api.pay(localPayment(order, table: "T1", tenders: []))
        }
        #expect(try db.query("SELECT COUNT(*) AS n FROM FiscalReceipts").first?.int("n") == 0)
    }

    @Test func chargingARoomWritesAFiscalReceiptWithARoomTender() async throws {
        let (api, db) = try await makeLocalAPIWithDatabase()
        let order = try await seat(api, "T3")
        let request = RoomChargeRequest(
            orderId: order.orderId, tableNumber: "T3", roomNumber: "101", guestName: "Jean Dujardin", amount: Money(cents: 1950),
            tipAmount: Money(cents: 100), signatureDataUrl: nil, notes: nil
        )
        _ = try await api.chargeRoom(request)
        let receipt = try #require(try db.query("SELECT * FROM FiscalReceipts").first)
        #expect(receipt.string("ReceiptNumber") == "T01-000001" && receipt.int("TotalTtcAmount") == 1950)
        let tender = try #require(try db.query("SELECT * FROM PaymentTenders").first)
        #expect(tender.int("Method") == PaymentMethod.roomCharge.rawValue && tender.int("Amount") == 2050)
        #expect(try await api.activeOrder(table: "T3") == nil)
    }

    @Test func voidingAReceiptCancelsTheOrderAndIsJournaled() async throws {
        let (api, db) = try await makeLocalAPIWithDatabase()
        let order = try await seat(api)
        _ = try await api.pay(localPayment(order, table: "T1", tenders: [localTender(.cash, 1950)]))
        let id = try #require(try db.query("SELECT Id FROM FiscalReceipts").first?.uuid("Id"))
        let result = try await api.voidReceipt(receiptId: id)
        #expect(result.success == true && result.message?.contains("T01-VOID-000002") == true)
        #expect(try db.query("SELECT Status FROM Orders WHERE Id = ?", [.uuid(order.orderId)]).first?.int("Status") == LocalOrderStatus.cancelled.rawValue)
        #expect(try db.query("SELECT COUNT(*) AS n FROM JournalEntries WHERE EventType = 'RECEIPT_VOIDED'").first?.int("n") == 1)
        await #expect(throws: APIError.self) { try await api.voidReceipt(receiptId: id) }
        #expect(try LocalFiscalRepository(db: db).verifyChains().isEmpty)
    }

    @Test func aRoomChargeReceiptCannotBeVoided() async throws {
        let (api, db) = try await makeLocalAPIWithDatabase()
        let order = try await seat(api, "T3")
        _ = try await api.chargeRoom(RoomChargeRequest(
            orderId: order.orderId, tableNumber: "T3", roomNumber: "101", guestName: "Jean Dujardin", amount: Money(cents: 1950),
            tipAmount: .zero, signatureDataUrl: nil, notes: nil
        ))
        let id = try #require(try db.query("SELECT Id FROM FiscalReceipts").first?.uuid("Id"))
        let balance = try db.query("SELECT CurrentBalance FROM HotelRooms WHERE RoomNumber = '101'").first?.string("CurrentBalance")
        let status = try db.query("SELECT Status FROM Orders WHERE Id = ?", [.uuid(order.orderId)]).first?.int("Status")
        let refused = APIError.server(status: 409, message: "Annulation impossible : ce reçu comprend une facturation chambre (la note de chambre ne serait pas rétablie).")
        await #expect(throws: refused) { try await api.voidReceipt(receiptId: id) }
        #expect(try db.query("SELECT COUNT(*) AS n FROM FiscalReceipts").first?.int("n") == 1)
        #expect(try db.query("SELECT COUNT(*) AS n FROM JournalEntries WHERE EventType = 'RECEIPT_VOIDED'").first?.int("n") == 0)
        #expect(try db.query("SELECT Status FROM Orders WHERE Id = ?", [.uuid(order.orderId)]).first?.int("Status") == status)
        #expect(try db.query("SELECT CurrentBalance FROM HotelRooms WHERE RoomNumber = '101'").first?.string("CurrentBalance") == balance)
    }

    @Test func onlyAManagerCanVoidOrReprint() async throws {
        let (api, db) = try await makeLocalAPIWithDatabase()
        let order = try await seat(api)
        _ = try await api.pay(localPayment(order, table: "T1", tenders: [localTender(.cash, 1950)]))
        let id = try #require(try db.query("SELECT Id FROM FiscalReceipts").first?.uuid("Id"))
        _ = try await api.login(pin: "2468") // serveur
        await #expect(throws: APIError.forbidden("Action réservée à un responsable.")) { try await api.voidReceipt(receiptId: id) }
        await #expect(throws: APIError.forbidden("Action réservée à un responsable.")) { try await api.reprintReceipt(receiptIdentifier: id.uuidString) }
    }

    @Test func reprintingNumbersTheDuplicatesAndJournalsThemWithoutAPrinter() async throws {
        let (api, db) = try await makeLocalAPIWithDatabase()
        // Sans imprimante : les imprimantes de démonstration (dont celle du poste RECEIPT) sont désactivées.
        for printer in try await api.printers() { try await api.setTestPrinterActive(printer.id, false) }
        let order = try await seat(api)
        _ = try await api.pay(localPayment(order, table: "T1", tenders: [localTender(.cash, 1950)]))
        let first = try await api.reprintReceipt(receiptIdentifier: "T01-000001")
        let second = try await api.reprintReceipt(receiptIdentifier: "T01-000001")
        #expect(first == ReprintResult(printQueued: false, duplicateNumber: 1) && second.duplicateNumber == 2)
        #expect(try db.query("SELECT COUNT(*) AS n FROM JournalEntries WHERE EventType = 'DUPLICATE_PRINTED'").first?.int("n") == 2)
        await #expect(throws: APIError.self) { try await api.reprintReceipt(receiptIdentifier: "inconnu") }
    }

    @Test func concurrentPaymentsKeepAContiguousChain() async throws {
        let (api, db) = try await makeLocalAPIWithDatabase()
        let first = try await seat(api, "T1"), second = try await seat(api, "T2")
        async let a = api.pay(localPayment(first, table: "T1", tenders: [localTender(.cash, 1950)]))
        async let b = api.pay(localPayment(second, table: "T2", tenders: [localTender(.cash, 1950)]))
        _ = try await (a, b)
        #expect(try db.query("SELECT SequenceNumber FROM FiscalReceipts ORDER BY SequenceNumber").compactMap { $0.int("SequenceNumber") } == [1, 2])
        #expect(try LocalFiscalRepository(db: db).verifyChains().isEmpty)
    }

    // MARK: Version 2 (lignes figées)

    private func receipts(_ db: SQLiteDatabase) throws -> [SQLRow] {
        try db.query("SELECT * FROM FiscalReceipts ORDER BY SequenceNumber")
    }

    @Test func payingWritesAVersion2ReceiptWithLines() async throws {
        let (api, db) = try await makeLocalAPIWithDatabase()
        let order = try await seatTwoBurgers(api)
        _ = try await api.pay(localPayment(order, table: "T1", tenders: [localTender(.creditCard, 1000)]))
        let row = try #require(try receipts(db).first)
        let repo = LocalFiscalRepository(db: db)
        let lines = try repo.lines(receiptId: try #require(row.uuid("Id")))
        #expect(row.int("HashVersion") == 2 && row.string("ContextJson")?.contains("\"tableNumber\":\"T1\"") == true)
        #expect(lines.map(\.coveredTtcCents) == [500, 500] && lines.map(\.lineTtcCents) == [1950, 1950])
        #expect(lines.map(\.orderItemId) == order.lines.map(\.lineId))
        #expect(try repo.coveredByItem(orderId: order.orderId) == [order.lines[0].lineId: 500, order.lines[1].lineId: 500])
        #expect(try repo.hasActiveReceipt(orderId: order.orderId))
        #expect(try repo.verifyChains().isEmpty)
    }

    @Test func payVoidPayRestoresTheCoverage() async throws {
        let (api, db) = try await makeLocalAPIWithDatabase()
        let order = try await seatTwoBurgers(api)
        _ = try await api.pay(localPayment(order, table: "T1", tenders: [localTender(.creditCard, 1000)]))
        _ = try await api.pay(localPayment(order, table: "T1", tenders: [localTender(.creditCard, 500)]))
        _ = try await api.voidReceipt(receiptId: try #require(try receipts(db).first?.uuid("Id")))
        _ = try await api.pay(localPayment(order, table: "T1", tenders: [localTender(.creditCard, 3400)]))
        let repo = LocalFiscalRepository(db: db)
        #expect(try repo.coveredByItem(orderId: order.orderId) == [order.lines[0].lineId: 1950, order.lines[1].lineId: 1950])
        #expect(try repo.verifyChains().isEmpty)
    }

    @Test func linesNeverCoverTheTip() async throws {
        let (api, db) = try await makeLocalAPIWithDatabase()
        let order = try await seatTwoBurgers(api)
        _ = try await api.pay(localPayment(order, table: "T1", tenders: [localTender(.creditCard, 4100)], tip: 200))
        #expect(try LocalFiscalRepository(db: db).coveredByItem(orderId: order.orderId).values.reduce(0, +) == 3900)
    }

    @Test func voidingCopiesTheLinesNegated() async throws {
        let (api, db) = try await makeLocalAPIWithDatabase()
        let order = try await seatTwoBurgers(api)
        _ = try await api.pay(localPayment(order, table: "T1", tenders: [localTender(.creditCard, 1950)]))
        let originalId = try #require(try receipts(db).first?.uuid("Id"))
        _ = try await api.voidReceipt(receiptId: originalId)
        let rows = try receipts(db)
        let repo = LocalFiscalRepository(db: db)
        let original = try repo.lines(receiptId: originalId)
        let mirror = try repo.lines(receiptId: try #require(rows.last?.uuid("Id")))
        #expect(rows.count == 2 && rows[1].int("HashVersion") == 2 && rows[1].string("ContextJson") == rows[0].string("ContextJson"))
        #expect(mirror.map(\.quantity) == [-1, -1] && mirror.map(\.unitPriceCents) == original.map(\.unitPriceCents))
        #expect(mirror.map(\.lineTtcCents) == original.map { -$0.lineTtcCents } && mirror.map(\.lineHtCents) == original.map { -$0.lineHtCents })
        #expect(mirror.map(\.coveredTtcCents) == original.map { -$0.coveredTtcCents } && mirror.map(\.coveredHtCents) == original.map { -$0.coveredHtCents })
        #expect(try db.query("SELECT COUNT(DISTINCT Id) AS n FROM FiscalReceiptLines").first?.int("n") == 4)
        #expect(try repo.coveredByItem(orderId: order.orderId).isEmpty && !repo.hasActiveReceipt(orderId: order.orderId))
        #expect(try repo.verifyChains().isEmpty)
    }

    @Test func payingAnOrderWithAVersion1ReceiptSucceeds() async throws {
        let (api, db) = try await makeLocalAPIWithDatabase()
        let order = try await seatTwoBurgers(api)
        try insertVersion1Receipt(db, orderId: order.orderId, sequence: 1, previous: FiscalHashing.genesisHash)
        _ = try await api.pay(localPayment(order, table: "T1", tenders: [localTender(.creditCard, 3400)]))
        let repo = LocalFiscalRepository(db: db)
        #expect(try repo.coveredByItem(orderId: order.orderId).values.reduce(0, +) == 3400)
        #expect(try repo.verifyChains().isEmpty)
    }

    // MARK: Verrou après encaissement

    @Test func theLockCarriesTheServerText() {
        #expect(APIError.localOrderLockedByReceipt == APIError.server(
            status: 409, message: "Un reçu existe déjà sur cette commande : fusion, remise, gratuité et changement sur place / à emporter sont impossibles."
        ))
    }

    @Test(arguments: ["T1", "T2"])
    func mergingAPaidOrderIsRefused(paid: String) async throws {
        let api = try await makeLocalAPI()
        let source = try await seat(api, "T1"), target = try await seat(api, "T2")
        _ = try await api.pay(localPayment(paid == "T1" ? source : target, table: paid, tenders: [localTender(.creditCard, 500)]))
        await #expect(throws: APIError.localOrderLockedByReceipt) { _ = try await api.transfer(from: "T1", to: "T2", merge: true) }
        #expect(try await api.activeOrder(table: "T1")?.lines.count == 1)
        #expect(try await api.activeOrder(table: "T2")?.orderId == target.orderId)
    }

    @Test func changingTheDestinationIsRefusedAfterAReceipt() async throws {
        let api = try await makeLocalAPI()
        let order = try await seat(api)
        _ = try await api.pay(localPayment(order, table: "T1", tenders: [localTender(.creditCard, 500)]))
        await #expect(throws: APIError.localOrderLockedByReceipt) { try await api.setDestination(orderId: order.orderId, destination: .takeaway) }
        try await api.setDestination(orderId: order.orderId, destination: order.destination)
        #expect(try await api.activeOrder(table: "T1")?.destination == order.destination)
    }

    @Test func aCounterCheckoutThatChangesTheDestinationIsRefused() async throws {
        let api = try await makeLocalAPI()
        let burger = try await localProduct(api, "Burger Gourmet Rossini")
        _ = try await api.openCounterOrder(terminalId: "T01", destination: .takeaway)
        let order = try await api.addItems(table: "Comptoir", items: [localInput(burger)])
        func request(_ destination: OrderDestination, _ cents: Int) -> CounterCheckoutRequest {
            CounterCheckoutRequest(
                orderId: order.orderId, terminalId: "T01", destination: destination, pickupBuzzer: nil, tipAmount: .zero,
                requestFiscalReceiptPrint: false, mealVoucherPolicy: .capAtBalance,
                tenders: [CounterTender(method: .creditCard, amount: Money(cents: cents), tendered: Money(cents: cents))]
            )
        }
        _ = try await api.counterCheckout(request(.takeaway, 500), idempotencyKey: nil)
        await #expect(throws: APIError.localOrderLockedByReceipt) { _ = try await api.counterCheckout(request(.eatIn, 1450), idempotencyKey: nil) }
        #expect(try await api.counterCheckout(request(.takeaway, 1450), idempotencyKey: nil).remainingBalance == .zero)
    }

    @Test func linesCanStillBeAddedAfterAReceiptAndADiscountAfterItsVoid() async throws {
        let (api, db) = try await makeLocalAPIWithDatabase()
        let order = try await seat(api)
        _ = try await api.pay(localPayment(order, table: "T1", tenders: [localTender(.creditCard, 500)]))
        let cafe = try await localProduct(api, "Café Gourmand")
        #expect(try await api.addItems(table: "T1", items: [localInput(cafe)]).lines.count == 2)
        let receipt = try #require(try db.query("SELECT Id FROM FiscalReceipts").first?.uuid("Id"))
        _ = try await api.voidReceipt(receiptId: receipt)
        try await api.applyDiscount(orderId: order.orderId, type: .percentage, value: 10, reason: "Geste", operatorId: nil)
        #expect(try await api.activeOrder(table: "T1")?.globalDiscountType == .percentage)
    }
}
