import SwiftUI
import PosKit

/// Paiement par article : l'opérateur coche les lignes d'une personne, choisit les unités et le nombre de convives qui les partagent.
/// Une ligne déjà payée est grisée ; une ligne entamée affiche ce qu'il en reste.
struct ItemSelectionView: View {
    @Environment(AppModel.self) private var model

    private var payable: [CartLine] { model.ticket.lines.filter { $0.serverLineId != nil && !$0.isComp } }

    var body: some View {
        let ticket = model.ticket
        VStack(alignment: .leading, spacing: 8) {
            Text("payment.item_hint").font(.subheadline).foregroundStyle(Theme.inkMuted)
            if payable.isEmpty {
                Text("payment.item_empty").foregroundStyle(Theme.inkMuted)
            }
            seatButtons(ticket)
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(payable) { line in row(line, ticket) }
                }
            }
            .accessibilityIdentifier("item.list")
        }
    }

    /// Un bouton par siège ayant encore un reste à payer : coche (ou décoche) tout son reste.
    @ViewBuilder private func seatButtons(_ ticket: TicketStore) -> some View {
        let seats = ticket.seats.filter { seat in
            payable.contains { $0.seatNumber == seat && (ticket.lineRemaining($0.serverLineId!) ?? .zero).cents > 0 }
        }
        if !seats.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(seats, id: \.self) { seat in
                        Button("payment.by_item.seat_n \(seat)") {
                            ticket.toggleSeatForPayment(seat)
                            refresh()
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("item.seat.\(seat)")
                    }
                }
            }
        }
    }

    private func row(_ line: CartLine, _ ticket: TicketStore) -> some View {
        let id = line.serverLineId!
        let remaining = ticket.lineRemaining(id)
        let isPaid = remaining?.cents == 0
        let choice = ticket.itemSelection.first { $0.orderItemId == id }
        let isPartial = !isPaid && (ticket.linePaid[id]?.cents ?? 0) > 0
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                if choice == nil { ticket.selectItem(id, quantity: 1, sharedBy: ticket.suggestedSharedBy(for: id)) } else { ticket.selectItem(id, quantity: 0, sharedBy: 1) }
                refresh()
            } label: {
                HStack {
                    Image(systemName: isPaid ? "checkmark.circle.fill" : choice != nil ? "checkmark.square.fill" : "square")
                        .foregroundStyle(isPaid ? Theme.success : Theme.primary)
                    Text("\(line.quantity) × \(line.name)").font(.headline).strikethrough(isPaid)
                    Spacer()
                    if isPaid {
                        Text("payment.item_paid").font(.subheadline).foregroundStyle(Theme.success)
                    } else if isPartial, let remaining {
                        Text("payment.item_remaining \(remaining.formatted)").font(.subheadline).foregroundStyle(Theme.inkMuted)
                    }
                }
                .frame(minHeight: 44)
            }
            .buttonStyle(.plain)
            .disabled(isPaid)
            .opacity(isPaid ? 0.45 : 1)
            .accessibilityIdentifier("item.line.\(line.name)")
            .accessibilityLabel(Text("\(line.quantity) × \(line.name)"))
            .accessibilityValue(isPaid ? Text("payment.item_paid") : choice != nil ? Text("common.selected") : Text(remaining.map { "payment.item_remaining \($0.formatted)" } ?? ""))
            .accessibilityAddTraits(choice != nil ? .isSelected : [])

            if let choice {
                HStack(spacing: 16) {
                    stepper(title: Text("payment.item_quantity \(choice.quantity)"), id: "qty.\(line.name)", minus: choice.quantity <= 1, plus: choice.quantity >= line.quantity) { delta in
                        ticket.selectItem(id, quantity: choice.quantity + delta, sharedBy: choice.sharedBy); refresh()
                    }
                    stepper(title: Text("payment.item_shared_by \(choice.sharedBy)"), id: "shared.\(line.name)", minus: choice.sharedBy <= 1, plus: choice.sharedBy >= LineSelection.maxSharedBy) { delta in
                        ticket.selectItem(id, quantity: choice.quantity, sharedBy: choice.sharedBy + delta); refresh()
                    }
                    Spacer()
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: Theme.smallRadius).fill(choice != nil ? Theme.primary.opacity(0.12) : Theme.raised))
    }

    private func stepper(title: Text, id: String, minus: Bool, plus: Bool, change: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 8) {
            Button { change(-1) } label: { Image(systemName: "minus").frame(width: 44, height: 44) }
                .buttonStyle(.bordered).disabled(minus).accessibilityIdentifier("item.\(id).minus").accessibilityLabel("common.decrease")
            title.font(.subheadline.weight(.semibold)).monospacedDigit().accessibilityIdentifier("item.\(id)")
            Button { change(1) } label: { Image(systemName: "plus").frame(width: 44, height: 44) }
                .buttonStyle(.bordered).disabled(plus).accessibilityIdentifier("item.\(id).plus").accessibilityLabel("common.increase")
        }
    }

    private func refresh() { Task { await model.ticket.refreshItemQuote() } }
}
