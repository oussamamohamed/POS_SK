import Foundation
import Testing
@testable import PosKit

@MainActor
@Suite("Ticket : paiement par article")
struct TicketStorePayByItemTests {
    private func seated() async throws -> (AppModel, UUID) {
        let (model, _) = await makeModel()
        await model.ticket.load(table: "T1")
        model.ticket.add(product(model, "Burger Gourmet Rossini"))
        _ = try await model.ticket.commitDrafts()
        await model.ticket.load(table: "T1")
        return (model, try #require(model.ticket.lines.first?.serverLineId))
    }

    @Test func quotesThenPaysWithSelection_AndClearsSelection() async throws {
        let (model, line) = try await seated()
        #expect(model.ticket.lineRemaining(line) == Money(cents: 1950))
        model.ticket.selectItem(line, quantity: 1, sharedBy: 3)
        #expect(await model.ticket.refreshItemQuote()?.amount == Money(cents: 650))
        let outcome = try #require(await model.ticket.payByItem(method: .cash))
        #expect(outcome.remaining == Money(cents: 1300) && !outcome.isComplete)
        #expect(model.ticket.itemSelection.isEmpty && model.ticket.itemQuote == nil)
        #expect(model.ticket.lineRemaining(line) == Money(cents: 1300))
    }

    @Test func retryAfterLostResponse_ReplaysSameRequestAndKey_NoDoublePayment() async throws {
        let (model, api) = await makeModel()
        await model.ticket.load(table: "T1")
        model.ticket.add(product(model, "Burger Gourmet Rossini"))
        _ = try await model.ticket.commitDrafts()
        await model.ticket.load(table: "T1")
        let line = try #require(model.ticket.lines.first?.serverLineId)
        model.ticket.selectItem(line, quantity: 1, sharedBy: 3)
        await api.setLoseNextPaymentResponse(true)
        #expect(await model.ticket.payByItem(method: .cash) == nil)
        let outcome = try #require(await model.ticket.payByItem(method: .cash))
        #expect(outcome.remaining == Money(cents: 1300))
        let keys = await api.payKeys
        #expect(keys.count == 2 && keys[0] == keys[1])
    }

    @Test func nextSharedBy_IsPreviousMinusOne() async throws {
        let (model, line) = try await seated()
        #expect(model.ticket.suggestedSharedBy(for: line) == 1)
        model.ticket.selectItem(line, quantity: 1, sharedBy: 3)
        _ = try #require(await model.ticket.payByItem(method: .cash))
        #expect(model.ticket.suggestedSharedBy(for: line) == 2)
        model.ticket.selectItem(line, quantity: 1, sharedBy: 2)
        _ = try #require(await model.ticket.payByItem(method: .cash))
        #expect(model.ticket.suggestedSharedBy(for: line) == 1)
        model.ticket.selectItem(line, quantity: 1, sharedBy: 1)
        let last = try #require(await model.ticket.payByItem(method: .cash))
        #expect(last.isComplete)
    }
}
