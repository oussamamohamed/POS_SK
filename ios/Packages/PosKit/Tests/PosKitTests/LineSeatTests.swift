import Foundation
import Testing
@testable import PosKit

@Suite(.serialized) struct LineSeatTests {
    private func input(seat: Int?) -> OrderItemInput {
        OrderItemInput(productId: UUID(), productName: "Burger", quantity: 1, unitPrice: Money(cents: 1000), taxRatePercent: 10, preparationStationId: nil, modifiers: [], course: .direct, modifiersPriceExtra: .zero, taxRateTakeawayPercent: nil, isHappyHourApplied: false, originalUnitPrice: nil, appliedHappyHourScheduleId: nil, seatNumber: seat)
    }

    @Test func orderLineWithoutSeatDecodesAsNil() throws {
        let json = #"{"lineId":"01a0d513-ceb4-7446-9db4-0c988b752c39","productId":"01a0d511-8766-75f3-9dc4-3af07a527350","productName":"Burger"}"#
        #expect(try JSONDecoder().decode(OrderLine.self, from: Data(json.utf8)).seatNumber == nil)
    }

    @Test func canMergeRequiresSameSeat() {
        let a = CartLine(productId: UUID(), name: "Burger", unitPrice: Money(cents: 1000), taxRatePercent: 10, seatNumber: 1)
        var b = a; b.id = UUID()
        #expect(a.canMerge(with: b))
        b.seatNumber = 2
        #expect(!a.canMerge(with: b))
        b.seatNumber = nil
        #expect(!a.canMerge(with: b))
    }

    @Test func inMemorySetSeatThenRefusedOnceSent() async throws {
        let api = InMemoryPosAPI()
        _ = try await api.login(pin: "1234")
        var order = try await api.addItems(table: "T1", items: [input(seat: nil)], idempotencyKey: nil)
        let line = try #require(order.lines.first)
        try await api.setLineSeat(orderId: order.orderId, lineId: line.lineId, seatNumber: 3)
        order = try #require(try await api.activeOrder(table: "T1"))
        #expect(order.lines.first?.seatNumber == 3)
        await #expect(throws: APIError.server(status: 400, message: "Numéro de siège invalide.")) {
            try await api.setLineSeat(orderId: order.orderId, lineId: line.lineId, seatNumber: 100)
        }
        try await api.dispatch(table: "T1")
        await #expect(throws: APIError.lineAlreadySent) {
            try await api.setLineSeat(orderId: order.orderId, lineId: line.lineId, seatNumber: 4)
        }
    }
}
