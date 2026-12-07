import Foundation
import Testing
@testable import PosKit

@MainActor
@Suite("Ticket : siège et suite actifs")
struct TicketStoreSeatTests {
    private func store(covers: Int = 0) async throws -> (AppModel, InMemoryPosAPI) {
        let (model, api) = await makeModel()
        if covers > 0 { try await api.openTable(number: "T1", covers: covers, operatorId: nil, waiterName: nil) }
        await model.ticket.load(table: "T1")
        return (model, api)
    }

    @Test func addUsesActiveSeatAndCourse_ExplicitCourseWins() async throws {
        let (model, _) = try await store()
        let burger = product(model, "Burger Gourmet Rossini")
        model.ticket.activeSeat = 2
        model.ticket.activeCourse = .dessert
        model.ticket.add(burger)
        model.ticket.add(burger, course: .suite)
        #expect(model.ticket.lines.map(\.seatNumber) == [2, 2])
        #expect(model.ticket.lines.map(\.course) == [.dessert, .suite])
    }

    @Test func newTicketResetsActives() async throws {
        let (model, _) = try await store()
        model.ticket.activeSeat = 3
        model.ticket.activeCourse = .suite
        model.ticket.addSeat()
        await model.ticket.load(table: "T2")
        #expect(model.ticket.activeSeat == nil && model.ticket.activeCourse == .direct)
        #expect(model.ticket.seats.isEmpty && !model.ticket.usesSeats)
    }

    @Test func addSeatExtendsCoversAndBecomesActive() async throws {
        let (model, _) = try await store(covers: 2)
        model.ticket.add(product(model, "Burger Gourmet Rossini"))
        _ = try await model.ticket.commitDrafts()
        await model.ticket.load(table: "T1")
        #expect(model.ticket.seats == [1, 2] && !model.ticket.usesSeats)
        model.ticket.addSeat()
        #expect(model.ticket.seats == [1, 2, 3] && model.ticket.activeSeat == 3 && model.ticket.usesSeats)
    }

    @Test func pendingSendCountSumsUnsentQuantities() async throws {
        let (model, _) = try await store()
        let burger = product(model, "Burger Gourmet Rossini")
        model.ticket.add(burger); model.ticket.add(burger)
        #expect(model.ticket.pendingSendCount == 2)
        _ = try await model.ticket.commitDrafts()
        #expect(model.ticket.pendingSendCount == 2) // enregistrées, pas encore envoyées en cuisine
    }

    @Test func setSeatOnDraftIsLocal_OnSavedLineCallsServer() async throws {
        let (model, api) = try await store()
        model.ticket.add(product(model, "Burger Gourmet Rossini"))
        let draft = try #require(model.ticket.lines.first)
        await model.ticket.setSeat(draft.id, to: 4)
        #expect(model.ticket.lines.first?.seatNumber == 4)
        _ = try await model.ticket.commitDrafts()
        await model.ticket.load(table: "T1")
        let saved = try #require(model.ticket.lines.first)
        #expect(saved.seatNumber == 4)
        await model.ticket.setSeat(saved.id, to: nil)
        #expect(model.ticket.lines.first?.seatNumber == nil)
        let order = try #require(await api.activeOrder(table: "T1"))
        #expect(order.lines.first?.seatNumber == nil)
    }

    @Test func toggleSeatForPayment_SkipsPaidLine_KeepsPartiallyPaid_ThenUnselects() async throws {
        let (model, _) = try await store()
        let burger = product(model, "Burger Gourmet Rossini")
        model.ticket.activeSeat = 1
        model.ticket.add(burger); model.ticket.add(burger) // quantité 2, siège 1
        model.ticket.activeSeat = 2
        model.ticket.add(product(model, "Café Gourmand"))
        _ = try await model.ticket.commitDrafts()
        await model.ticket.load(table: "T1")
        let burgerLine = try #require(model.ticket.lines.first { $0.seatNumber == 1 })
        model.ticket.selectItem(burgerLine.id, quantity: 1, sharedBy: 1)
        _ = try #require(await model.ticket.payByItem(method: .cash)) // siège 1 partiellement payé
        model.ticket.toggleSeatForPayment(1)
        #expect(model.ticket.itemSelection.map(\.orderItemId) == [burgerLine.id])
        #expect(model.ticket.itemSelection.first?.quantity == 2)
        model.ticket.toggleSeatForPayment(1)
        #expect(model.ticket.itemSelection.isEmpty)
        model.ticket.toggleSeatForPayment(9) // siège sans ligne
        #expect(model.ticket.itemSelection.isEmpty)
    }
}
