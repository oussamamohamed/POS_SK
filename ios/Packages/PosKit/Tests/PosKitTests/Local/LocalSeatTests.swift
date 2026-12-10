import Foundation
import Testing
@testable import PosKit

@Suite("LocalPosAPI : siège par ligne")
struct LocalSeatTests {
    private static let burger = "Burger Gourmet Rossini"

    private func seated(_ api: LocalPosAPI, seat: Int?) async throws -> (order: ActiveOrder, line: OrderLine) {
        let burger = try await localProduct(api, Self.burger)
        try await seatTable(api, "T1", items: [localInput(burger, seat: seat)])
        let order = try #require(try await api.activeOrder(table: "T1"))
        return (order, try #require(order.lines.first))
    }

    @Test func seatIsStoredAndReadBack() async throws {
        let api = try await makeLocalAPI()
        let (_, line) = try await seated(api, seat: 3)
        #expect(line.seatNumber == 3)
    }

    @Test func sameProductAtTwoSeatsMakesTwoLinesAndSameSeatMerges() async throws {
        let api = try await makeLocalAPI()
        let burger = try await localProduct(api, Self.burger)
        try await seatTable(api, "T1")
        _ = try await api.addItems(table: "T1", items: [localInput(burger, seat: 1), localInput(burger, seat: 2), localInput(burger, seat: 1)])
        let lines = try #require(try await api.activeOrder(table: "T1")?.lines)
        #expect(lines.map(\.seatNumber) == [1, 2] && lines.map(\.quantity) == [2, 1])
    }

    @Test func setSeatOnUnsentLineThenClear() async throws {
        let api = try await makeLocalAPI(pin: "2468") // tout opérateur
        let (order, line) = try await seated(api, seat: nil)
        try await api.setLineSeat(orderId: order.orderId, lineId: line.lineId, seatNumber: 4)
        #expect(try await api.activeOrder(table: "T1")?.lines.first?.seatNumber == 4)
        try await api.setLineSeat(orderId: order.orderId, lineId: line.lineId, seatNumber: nil)
        #expect(try await api.activeOrder(table: "T1")?.lines.first?.seatNumber == nil)
    }

    @Test func setSeatRefusedOnSentLineOutOfRangeOrUnknown() async throws {
        let api = try await makeLocalAPI()
        let (order, line) = try await seated(api, seat: 1)
        await #expect(throws: APIError.self) { try await api.setLineSeat(orderId: order.orderId, lineId: line.lineId, seatNumber: 100) }
        await #expect(throws: APIError.self) { try await api.setLineSeat(orderId: order.orderId, lineId: line.lineId, seatNumber: 0) }
        await #expect(throws: APIError.notFound(nil)) { try await api.setLineSeat(orderId: order.orderId, lineId: UUID(), seatNumber: 2) }
        try await api.dispatch(table: "T1")
        await #expect(throws: APIError.lineAlreadySent) { try await api.setLineSeat(orderId: order.orderId, lineId: line.lineId, seatNumber: 2) }
        #expect(try await api.activeOrder(table: "T1")?.lines.first?.seatNumber == 1)
    }

    @Test func changedSeatReachesKitchenTicketAndFireSuiteTicket() async throws {
        let api = try await makeLocalAPI()
        let burger = try await localProduct(api, Self.burger)
        try await seatTable(api, "T1", items: [localInput(burger, seat: 1), localInput(burger, course: .suite, seat: 3)])
        let order = try #require(try await api.activeOrder(table: "T1"))
        let first = try #require(order.lines.first { $0.course == .direct })
        try await api.setLineSeat(orderId: order.orderId, lineId: first.lineId, seatNumber: 2)
        try await api.dispatch(table: "T1")
        let sent = try await api.kitchenTickets().flatMap(\.items).map(\.seatNumber)
        #expect(Set(sent.compactMap { $0 }) == [2, 3])
        try await api.fireSuite(table: "T1")
        let fired = try #require(try await api.kitchenTickets().first { $0.items.first?.productName.hasPrefix("[RÉCLAME SUITE]") == true })
        #expect(fired.items.first?.seatNumber == 3)
    }

    @Test func seatSurvivesHoldAndRecall() async throws {
        let api = try await makeLocalAPI()
        let burger = try await localProduct(api, Self.burger)
        _ = try await api.openCounterOrder(terminalId: "T01", destination: .takeaway)
        let cart = try await api.addItems(table: "Comptoir", items: [localInput(burger, seat: 6)])
        try await api.holdOrder(orderId: cart.orderId, terminalId: "T01", label: "Dupont")
        let hold = try #require(try await api.heldOrders(terminalId: "T01").first)
        let recalled = try await api.recallHeldOrder(holdId: hold.holdId)
        #expect(recalled.lines.first?.seatNumber == 6)
    }

    @Test func migrationV21AddsSeatColumnsToV20Database() throws {
        let db = try SQLiteDatabase(path: ":memory:")
        for i in 0..<20 {
            try db.exec(LocalMigrator.steps[i])
            try db.exec("PRAGMA user_version = \(i + 1)")
        }
        try LocalMigrator.migrate(db)
        #expect(try db.userVersion() == LocalMigrator.steps.count)
        for table in ["OrderItems", "KitchenTicketItems"] {
            #expect(try db.query("PRAGMA table_info(\(table))").contains { $0.string("name") == "SeatNumber" })
        }
    }
}
