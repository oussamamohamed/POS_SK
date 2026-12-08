import SwiftUI
import PosKit

/// Ticket en cours : lignes, totaux, actions.
struct TicketPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @State private var sheet: TicketSheet?
    @State private var counterOutcome: TicketStore.CheckoutOutcome?

    enum TicketSheet: String, Identifiable {
        case payment, split, discount, transfer, held, hold
        var id: String { rawValue }
    }

    var body: some View {
        let ticket = model.ticket
        VStack(spacing: 0) {
            header
            Theme.line.frame(height: 1)
            if ticket.isEmpty && !ticket.usesSeats {
                EmptyStateView(title: String(localized: "order.empty_ticket_title \(ticket.title)"), systemImage: "fork.knife", message: String(localized: "order.empty_ticket_message"))
                    .frame(maxHeight: .infinity)
            } else {
                List {
                    if ticket.usesSeats { seatSections } else { courseSections }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .environment(\.defaultMinListRowHeight, Theme.touchMin)
                .accessibilityIdentifier("ticket.lines")
            }
            Theme.line.frame(height: 1)
            totals
            actions
        }
        .background(Theme.surface)
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .payment, .split:
                PaymentSheet(splitGuests: sheet == .split ? PaymentPlan.splitRange.lowerBound : nil) { outcome in
                    if ticket.isCounter {
                        counterOutcome = outcome
                    } else if outcome.isComplete {
                        router.section = .floor
                    }
                }
            case .discount: DiscountSheet()
            case .transfer: TransferSheet()
            case .held: HeldOrdersSheet()
            case .hold: HoldSheet()
            }
        }
        .sheet(item: Binding(
            get: { ticket.voidCandidate.flatMap { id in ticket.lines.first { $0.id == id } } },
            set: { if $0 == nil { ticket.voidCandidate = nil } }
        )) { line in
            LineVoidSheet(line: line)
        }
        .fullScreenCover(item: $counterOutcome) { outcome in
            ChangeOverlay(outcome: outcome) {
                counterOutcome = nil
                Task { await ticket.openCounter(destination: .takeaway) }
            }
        }
    }

    /// Sans siège : les lignes restent triées par suite, sans en-tête (chaque ligne porte déjà sa pastille).
    @ViewBuilder private var courseSections: some View {
        let ticket = model.ticket
        ForEach(activeCourses, id: \.self) { course in
            ForEach(ticket.lines.filter { $0.course == course }) { lineRow($0) }
        }
    }

    /// Avec sièges : « Partagé » d'abord, puis un siège par section ; la suite reste visible sur chaque ligne.
    @ViewBuilder private var seatSections: some View {
        let ticket = model.ticket
        ForEach([nil] + ticket.seats.map { Optional($0) }, id: \.self) { seat in
            let lines = ticket.lines.filter { $0.seatNumber == seat }
            Section {
                ForEach(lines) { lineRow($0) }
            } header: {
                SeatHeader(seat: seat, isActive: ticket.activeSeat == seat)
            }
        }
    }

    private func lineRow(_ line: CartLine) -> some View {
        let ticket = model.ticket
        return TicketLineRow(line: line, destination: ticket.destination)
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                if !line.isDispatched {
                    Button(role: .destructive) { ticket.remove(line.id) } label: { Label("common.delete", systemImage: "trash") }
                } else if ticket.canVoid(line) {
                    Button(role: .destructive) { ticket.voidCandidate = line.id } label: { Label("order.line_void_action", systemImage: "xmark.circle") }
                }
            }
            .contextMenu {
                if ticket.usesSeats, !line.isDispatched {
                    Menu("order.change_seat", systemImage: "chair") {
                        Button("order.seat_shared") { Task { await ticket.setSeat(line.id, to: nil) } }
                        ForEach(ticket.seats, id: \.self) { seat in
                            Button("order.seat_n \(seat)") { Task { await ticket.setSeat(line.id, to: seat) } }
                        }
                    }
                }
            }
            .listRowInsets(EdgeInsets(top: Theme.Space.xs, leading: Theme.Space.l, bottom: Theme.Space.xs, trailing: Theme.Space.l))
            .listRowBackground(Theme.surface)
            .listRowSeparatorTint(Theme.line)
    }

    /// Suites présentes dans le ticket, dans l'ordre de service.
    private var activeCourses: [CourseType] {
        let used = Set(model.ticket.lines.map(\.course))
        return CourseType.allCases.filter { used.contains($0) }
    }

    // MARK: En-tête

    private var header: some View {
        let ticket = model.ticket
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(ticket.title).font(Font.pos(22, .bold)).foregroundStyle(Theme.ink).accessibilityIdentifier("ticket.title")
                    if !ticket.isCounter {
                        Text(ticket.covers > 0 ? "order.covers_count \(ticket.covers)" : "order.dine_in_label").font(.posLabel).foregroundStyle(Theme.inkMuted)
                    }
                }
                Spacer()
                if ticket.isCounter {
                    Button {
                        Task { await ticket.refreshHeldOrders(); sheet = .held }
                    } label: {
                        Label("\(ticket.heldOrders.count)", systemImage: "pause.circle")
                            .font(.posHeadline)
                            .padding(.horizontal, Theme.Space.m)
                            .frame(minHeight: Theme.touchMin)
                    }
                    .buttonStyle(ActionButtonStyle(kind: .neutral))
                    .accessibilityIdentifier("ticket.heldQueue")
                    .accessibilityLabel("order.held_queue_label \(ticket.heldOrders.count)")
                } else {
                    Button {
                        Task { await ticket.openCounter(destination: .takeaway) }
                    } label: {
                        Label("order.counter_label", systemImage: "bag")
                            .font(.posLabel)
                            .padding(.horizontal, Theme.Space.m)
                            .frame(minHeight: Theme.touchMin)
                    }
                    .buttonStyle(ActionButtonStyle(kind: .neutral))
                    .accessibilityIdentifier("ticket.toCounter")
                }
                Button {
                    router.section = .floor
                } label: {
                    Image(systemName: "square.grid.3x3.topleft.filled")
                        .font(Font.pos(17, .semibold))
                        .frame(width: Theme.touchMin, height: Theme.touchMin)
                }
                .buttonStyle(ActionButtonStyle(kind: .neutral))
                .accessibilityLabel("order.floor_plan_label")
                .accessibilityIdentifier("ticket.toFloor")
            }
            if !ticket.isCounter {
                Button { ticket.addSeat() } label: {
                    Text("order.add_seat")
                        .font(.posLabel)
                        .padding(.horizontal, Theme.Space.m)
                        .frame(minHeight: Theme.touchMin)
                }
                .buttonStyle(ActionButtonStyle(kind: .neutral))
                .accessibilityIdentifier("ticket.addSeat")
            }
            if ticket.isCounter {
                Picker("order.destination_label", selection: Binding(get: { ticket.destination }, set: { value in Task { await ticket.switchDestination(value) } })) {
                    Label("order.destination_takeaway", systemImage: "bag").tag(OrderDestination.takeaway)
                    Label("order.destination_eat_in", systemImage: "fork.knife").tag(OrderDestination.eatIn)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("ticket.destination")
            }
        }
        .padding(Theme.Space.l)
    }

    // MARK: Totaux

    private var totals: some View {
        let ticket = model.ticket
        let totals = ticket.totals
        return VStack(spacing: 6) {
            if let discount = ticket.discount {
                row(String(localized: "order.subtotal_label"), totals.subtotalTtc.formatted)
                row(String(localized: "order.discount_row_label \(discount.label)\(discount.reason.map { " · \($0)" } ?? "")"), "−\(totals.discountAmount.formatted)", color: Theme.success)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Theme.Space.l), count: 2), spacing: 4) {
                row(String(localized: "order.total_ht_label"), totals.totalHt.formatted)
                ForEach(totals.vatLines, id: \.ratePercent) { vat in
                    row(String(localized: "order.vat_row_label \(vat.ratePercent.formatted())"), vat.vat.formatted)
                }
            }
            if let remaining = ticket.remainingBalance, remaining != totals.totalTtc {
                row(String(localized: "order.already_paid_label"), (totals.totalTtc - remaining).formatted, color: Theme.success)
            }
            HStack(alignment: .firstTextBaseline) {
                Text(ticket.remainingBalance == nil ? "order.total_ttc_label" : "order.remaining_due_label").font(.posHeadline).foregroundStyle(Theme.ink)
                Spacer()
                Text(ticket.amountDue.formatted)
                    .font(.posAmountXL)
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .contentTransition(.numericText())
                    .environment(\.layoutDirection, .leftToRight)
                    .accessibilityIdentifier("ticket.total")
            }
        }
        .padding(.horizontal, Theme.Space.l)
        .padding(.top, Theme.Space.m)
        .padding(.bottom, Theme.Space.s)
        .animation(.snappy, value: totals.totalTtc)
    }

    private func row(_ label: String, _ value: String, color: Color = Theme.inkMuted) -> some View {
        HStack {
            Text(label).lineLimit(1).font(.posLabel)
            Spacer()
            Text(value).font(Font.posMono(13, .medium)).environment(\.layoutDirection, .leftToRight)
        }
        .foregroundStyle(color)
    }

    // MARK: Actions

    private var actions: some View {
        let ticket = model.ticket
        return VStack(spacing: Theme.Space.s) {
            HStack(spacing: Theme.Space.s) {
                smallAction(String(localized: "order.discount_action"), "percent", kind: .neutral, id: "ticket.discount", disabled: ticket.isEmpty) {
                    Task { if await ticket.prepareForDiscount() { sheet = .discount } }
                }
                if ticket.isCounter {
                    smallAction(String(localized: "order.hold_action"), "pause", kind: .neutral, id: "ticket.hold", disabled: ticket.isEmpty) { sheet = .hold }
                } else {
                    smallAction(String(localized: "order.transfer_action"), "arrow.left.arrow.right", kind: .neutral, id: "ticket.transfer", disabled: ticket.isEmpty) {
                        Task { await model.floor.load(); sheet = .transfer }
                    }
                    smallAction(String(localized: "order.split_action"), "divide", kind: .neutral, id: "ticket.split", disabled: ticket.amountDue.cents <= 0) {
                        sheet = .split
                    }
                    smallAction(String(localized: "order.fire_suite_action"), "bell", kind: .neutral, id: "ticket.fireSuite", disabled: ticket.isEmpty) {
                        Task { await ticket.fireSuite() }
                    }
                }
                smallAction(String(localized: "order.clear_action"), "trash", kind: .danger, id: "ticket.clear", disabled: !ticket.hasDrafts) { ticket.clearDrafts() }
            }

            if ticket.isCounter && !ticket.isEmpty {
                FastCashBar { counterOutcome = $0 }
            }

            // Deux lignes : « Envoyer – N articles » et « Payer – … » ne tiennent pas côte à côte dans 400 pt.
            VStack(spacing: Theme.Space.s) {
                ActionButton(title: sendTitle, systemImage: "paperplane.fill", isLoading: ticket.isBusy, kind: .tonal, height: Theme.touchTarget) {
                    Task {
                        if await ticket.sendToKitchen(), !ticket.isCounter {
                            Haptics.success()
                            router.section = .floor
                        }
                    }
                }
                .disabled(!ticket.hasUndispatched)
                .accessibilityIdentifier("ticket.send")

                ActionButton(title: String(localized: "order.pay_button \(ticket.amountDue.formatted)"), systemImage: "creditcard.fill", kind: .primary, height: Theme.touchTarget) {
                    sheet = .payment
                }
                .disabled(ticket.amountDue.cents <= 0)
                .accessibilityIdentifier("ticket.pay")
            }
        }
        .padding(.horizontal, Theme.Space.l)
        .padding(.top, Theme.Space.m)
        .padding(.bottom, Theme.Space.l)
        .background(Theme.sunken)
    }

    /// « Envoyer – N articles » ; « Envoyer » seul quand il n'y a rien à envoyer.
    private var sendTitle: String {
        let count = model.ticket.pendingSendCount
        return count > 0 ? String(localized: "order.send_kitchen_button_count \(count)") : String(localized: "order.send_kitchen_button")
    }

    private func smallAction(_ title: String, _ icon: String, kind: ActionButton.Kind, id: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: { Haptics.tap(); action() }) {
            VStack(spacing: 2) {
                Image(systemName: icon).font(.system(size: 17, weight: .semibold))
                Text(title).font(Font.pos(12, .semibold)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, minHeight: Theme.touchTarget)
        }
        .buttonStyle(ActionButtonStyle(kind: kind))
        .disabled(disabled)
        .accessibilityIdentifier(id)
    }
}

extension TicketStore.CheckoutOutcome: @retroactive Identifiable {
    public var id: String { (receiptNumber ?? "") + (pickupNumber ?? "") }
}

/// Encaissement espèces express au comptoir (montant exact ou billet), sans écran de paiement.
struct FastCashBar: View {
    @Environment(AppModel.self) private var model
    let onPaid: (TicketStore.CheckoutOutcome) -> Void

    var body: some View {
        let due = model.ticket.amountDue
        HStack(spacing: 6) {
            Image(systemName: "banknote").foregroundStyle(Theme.success)
            ForEach(OrderMath.suggestedCashAmounts(for: due).prefix(4), id: \.self) { amount in
                Button(amount == due ? String(localized: "order.exact_amount") : amount.formatted) {
                    Task {
                        let outcome = await model.ticket.counterCheckout(method: .cash, amount: due, tendered: amount, tip: .zero, buzzer: nil, printReceipt: false, policy: model.settings.mealVoucherPolicy)
                        if let outcome {
                            Haptics.success()
                            onPaid(outcome)
                        }
                    }
                }
                .font(Font.posMono(13, .bold))
                .buttonStyle(.bordered)
                .tint(Theme.success)
                .environment(\.layoutDirection, .leftToRight)
                .accessibilityIdentifier(amount == due ? "fastcash.exact" : "fastcash.\(amount.cents / 100)")
            }
        }
    }
}

/// En-tête de section d'un siège (nil = Partagé) : le toucher en fait le siège actif ; surligné quand il l'est.
struct SeatHeader: View {
    @Environment(AppModel.self) private var model
    let seat: Int?
    let isActive: Bool

    var body: some View {
        Button { model.ticket.activeSeat = seat } label: {
            HStack {
                Text(seat.map { String(localized: "order.seat_n \($0)") } ?? String(localized: "order.seat_shared"))
                    .font(Font.pos(13, .bold))
                    .foregroundStyle(isActive ? Theme.primary : Theme.inkMuted)
                Spacer()
                if isActive { Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.primary) }
            }
            .padding(.horizontal, Theme.Space.s)
            .frame(minHeight: Theme.touchMin)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous).fill(isActive ? Theme.primary.opacity(0.12) : Theme.raised))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("seat.header.\(seat.map(String.init) ?? "shared")")
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

struct TicketLineRow: View {
    @Environment(AppModel.self) private var model
    let line: CartLine
    let destination: OrderDestination

    var body: some View {
        let ticket = model.ticket
        HStack(alignment: .center, spacing: Theme.Space.m) {
            HStack(spacing: 0) {
                Button { ticket.decrement(line.id) } label: {
                    Image(systemName: "minus").frame(width: 36, height: 40)
                }
                .accessibilityIdentifier("line.minus.\(line.name)")
                Text("\(line.quantity)")
                    .font(Font.posMono(18, .semibold))
                    .frame(minWidth: 22)
                    .accessibilityIdentifier("line.qty.\(line.name)")
                Button { ticket.increment(line.id) } label: {
                    Image(systemName: "plus").frame(width: 36, height: 40)
                }
                .accessibilityIdentifier("line.plus.\(line.name)")
            }
            .font(Font.pos(15, .bold))
            .foregroundStyle(Theme.ink)
            .buttonStyle(.borderless)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous).fill(Theme.raised))

            VStack(alignment: .leading, spacing: 2) {
                Text(line.name).font(Font.pos(18, .semibold)).foregroundStyle(Theme.ink).strikethrough(line.isComp)
                if !line.modifiers.isEmpty {
                    Text(line.modifiers.joined(separator: " · ")).font(Font.pos(15, .medium)).foregroundStyle(Theme.inkMuted)
                }
                if let comment = line.kitchenComment {
                    Label(comment, systemImage: "text.bubble").font(Font.pos(15, .medium)).foregroundStyle(Theme.inkMuted)
                }
                HStack(spacing: Theme.Space.xs) {
                    Button {
                        ticket.cycleCourse(line.id)
                    } label: {
                        CourseTag(course: line.course)
                    }
                    .buttonStyle(.plain)
                    .disabled(!line.isDraft)
                    .accessibilityLabel(line.course.label)
                    .accessibilityIdentifier("line.course.\(line.name)")
                    if line.isHappyHourApplied { Badge(text: "HH", color: Theme.happyInk, systemImage: "wineglass") }
                    if line.isComp { Badge(text: String(localized: "order.comp_badge"), color: Theme.success, systemImage: "gift") }
                    else if line.discountPercent > 0 { Badge(text: GlobalDiscount(type: .percentage, value: line.discountPercent).label, color: Theme.success, systemImage: "tag") }
                    else if line.discountAmount.cents > 0 { Badge(text: GlobalDiscount(type: .fixedAmount, value: line.discountAmount.euros).label, color: Theme.success, systemImage: "tag") }
                    // Icône seule (formes distinctes, libellé lu par VoiceOver) : la ligne garde sa place pour le prix unitaire.
                    Image(systemName: line.isDispatched ? "checkmark" : "paperplane")
                        .font(Font.pos(14, .semibold))
                        .foregroundStyle(line.isDispatched ? Theme.inkSubtle : Theme.warning)
                        .accessibilityLabel(line.isDispatched ? "order.in_kitchen_label" : "order.not_sent_label")
                    Text(unitDescription).font(Font.pos(14, .medium)).foregroundStyle(Theme.inkSubtle)
                        .lineLimit(2).minimumScaleFactor(0.8)
                }
            }
            Spacer(minLength: 4)
            Text(OrderMath.lineTotal(line).formatted)
                .font(Font.posMono(18, .medium))
                .foregroundStyle(Theme.ink)
                .environment(\.layoutDirection, .leftToRight)
        }
        .opacity(line.isDispatched ? 0.85 : 1)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("line.\(line.name)")
    }

    private var unitDescription: String {
        let vat = String(localized: "order.vat_rate_suffix \(OrderMath.effectiveTaxRate(line, destination: destination).formatted())")
        // Le prix unitaire n'est répété que s'il diffère du total de la ligne, sinon la TVA se retrouve tronquée.
        if line.quantity == 1, line.originalUnitPrice == nil, OrderMath.lineTotal(line) == line.effectiveUnitPrice {
            return vat.trimmingCharacters(in: CharacterSet(charactersIn: " ·"))
        }
        var text = String(localized: "order.unit_price_times_qty \(line.effectiveUnitPrice.formatted) \(line.quantity)")
        if let original = line.originalUnitPrice { text += String(localized: "order.instead_of_price \(original.formatted)") }
        return text + vat
    }
}
