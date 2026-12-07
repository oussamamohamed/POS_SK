import SwiftUI
import PosKit

// MARK: - Options d'un article

struct ModifierSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let product: Product
    @State var course: CourseType
    @State private var selection: ModifierSelection
    @State private var error: String?

    init(product: Product, course: CourseType) {
        self.product = product
        _course = State(initialValue: course)
        _selection = State(initialValue: ModifierSelection(product: product))
    }

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: product.name, subtitle: String(localized: "order.modifier_subtitle \(product.price.formatted) \(product.taxRatePercent.formatted())")) { dismiss() }
                .padding(24)
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    ForEach(product.modifierGroups) { group in
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text(group.groupName).font(.headline)
                                Spacer()
                                Badge(text: group.ruleLabel, color: group.isMandatory ? .orange : .secondary)
                            }
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) {
                                ForEach(group.options) { option in
                                    optionButton(option, in: group)
                                }
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("order.service_label").font(.headline)
                        Picker("order.service_label", selection: $course) {
                            ForEach([CourseType.direct, .suite, .dessert], id: \.self) { Text($0.label).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("modifiers.course")
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("order.kitchen_comment_label").font(.headline)
                        TextField("order.kitchen_comment_placeholder", text: $selection.kitchenComment, axis: .vertical)
                            .textFieldStyle(.roundedBorder)
                            .lineLimit(1...3)
                            .accessibilityIdentifier("modifiers.comment")
                    }
                }
                .padding(.horizontal, 24)
            }
            Divider()
            HStack(spacing: 16) {
                VStack(alignment: .leading) {
                    Text("order.options_total \(selection.extraTotal.cents > 0 ? "+" : "")\(selection.extraTotal.formatted)").font(.subheadline).foregroundStyle(Theme.inkMuted)
                    Text(selection.effectiveUnitPrice(base: product.price).formatted).font(.title2.weight(.bold)).monospacedDigit().environment(\.layoutDirection, .leftToRight)
                        .accessibilityIdentifier("modifiers.price")
                }
                if let error {
                    Text(error).font(.footnote.weight(.medium)).foregroundStyle(Theme.danger).accessibilityIdentifier("modifiers.error")
                }
                Spacer()
                ActionButton(title: String(localized: "order.add_to_ticket_button"), systemImage: "plus.circle.fill", kind: .primary) { confirm() }
                    .frame(maxWidth: 260)
                    .accessibilityIdentifier("modifiers.confirm")
            }
            .padding(24)
        }
        .presentationDetents([.large])
    }

    private func optionButton(_ option: ModifierOption, in group: ModifierGroup) -> some View {
        let selected = selection.isSelected(option)
        return Button {
            do throws(ModifierSelection.ToggleError) {
                try selection.toggle(option, in: group)
                error = nil
            } catch {
                if case let .maximumReached(name, max) = error { self.error = String(localized: "order.max_options_error \(max) \(name)") }
                Haptics.error()
            }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(option.name).font(.subheadline.weight(.semibold)).multilineTextAlignment(.leading)
                Text(option.extraPrice.cents > 0 ? "order.extra_price_prefix \(option.extraPrice.formatted)" : "order.included_label")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(option.extraPrice.cents > 0 ? .green : .secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
            .padding(.horizontal, 12)
            .background(
                RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous)
                    .fill(selected ? Theme.primary.opacity(0.15) : Theme.raised)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.smallRadius, style: .continuous)
                    .strokeBorder(selected ? Theme.primary : .clear, lineWidth: 2)
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("option.\(option.name)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func confirm() {
        do {
            try selection.validate()
            model.ticket.add(product, selection: selection, course: course)
            Haptics.success()
            dismiss()
        } catch {
            self.error = error.errorDescription
            Haptics.error()
        }
    }
}

// MARK: - Remise / gratuité

struct DiscountSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    /// `line` = offrir la ligne ; `lineDiscount` = remise sur la ligne (% ou €, € si le serveur le gère).
    enum Target: Hashable { case global, line(UUID), lineDiscount(UUID) }
    enum Unit: String, CaseIterable { case percent = "%", euro = "€" }

    // nf525-texte-fixe : motifs envoyés au serveur et stockés dans l'audit, toujours en français.
    static let reasons = ["Geste commercial", "Client fidèle", "Erreur de service", "Attente prolongée", "Repas du personnel", "Autre motif"]

    /// Clé de catalogue pour l'affichage localisé d'un motif ; la valeur envoyée au serveur (`reasons`)
    /// reste le littéral français fixe ci-dessus, jamais traduite (règle d'audit NF525).
    static func reasonLabelKey(for reason: String) -> String {
        switch reason {
        case "Geste commercial": "order.discount_reason_goodwill_gesture"
        case "Client fidèle": "order.discount_reason_loyal_customer"
        case "Erreur de service": "order.discount_reason_service_error"
        case "Attente prolongée": "order.discount_reason_long_wait"
        case "Repas du personnel": "order.discount_reason_staff_meal"
        default: "order.discount_reason_other_motif"
        }
    }

    @State private var target: Target = .global
    @State private var unit: Unit = .percent
    @State private var valueText = "10"
    @State private var reason = DiscountSheet.reasons[0]
    @State private var customReason = ""

    var body: some View {
        let ticket = model.ticket
        VStack(alignment: .leading, spacing: 20) {
            SheetHeader(title: String(localized: "order.discount_sheet_title"), subtitle: ticket.title) { dismiss() }

            Picker("order.discount_target_label", selection: $target) {
                Text("order.discount_global_option").tag(Target.global)
                ForEach(ticket.compEligibleLines) { line in
                    Text("order.discount_line_option \(line.quantity) \(line.name) \(OrderMath.lineTotal(line).formatted)").tag(Target.lineDiscount(line.id))
                    Text("order.discount_comp_option \(line.quantity) \(line.name) \(OrderMath.lineTotal(line).formatted)").tag(Target.line(line.id))
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("discount.target")
            .onChange(of: target) { if case .lineDiscount = target, !ticket.supportsLineAmountDiscount { unit = .percent } }

            if !isComp {
                HStack(spacing: 8) {
                    ForEach(presets, id: \.0) { preset in
                        ChipButton(title: preset.0, isSelected: valueText == preset.1 && unit == preset.2) {
                            valueText = preset.1
                            unit = preset.2
                        }
                    }
                }
                HStack {
                    TextField("order.discount_value_placeholder", text: $valueText)
                        .keyboardType(.decimalPad)
                        .textFieldStyle(.roundedBorder)
                        .font(.title3)
                        .accessibilityIdentifier("discount.value")
                    Picker("order.discount_unit_label", selection: $unit) {
                        ForEach(Unit.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 140)
                    .disabled(target != .global && !ticket.supportsLineAmountDiscount)
                }
            }

            Picker("order.discount_reason_label", selection: $reason) {
                ForEach(Self.reasons, id: \.self) { Text(LocalizedStringKey(Self.reasonLabelKey(for: $0))) }
            }
            .pickerStyle(.menu)
            if reason == "Autre motif" {
                TextField("order.custom_reason_placeholder", text: $customReason).textFieldStyle(.roundedBorder)
            }

            Spacer()
            HStack(spacing: 12) {
                if let removal = removal(ticket) {
                    ActionButton(title: String(localized: "order.remove_discount_button"), systemImage: "arrow.uturn.backward", kind: .danger) {
                        Task { await removal(); dismiss() }
                    }
                    .accessibilityIdentifier("discount.remove")
                }
                ActionButton(title: String(localized: isComp ? "order.comp_item_button" : "order.apply_discount_button"), systemImage: "checkmark", kind: .primary) {
                    Task { await apply() }
                }
                .accessibilityIdentifier("discount.apply")
            }
        }
        .padding(28)
        .presentationDetents([.medium, .large])
    }

    private var isComp: Bool { if case .line = target { true } else { false } }

    /// Préréglages : les montants en € valent pour la remise globale et, si le serveur le gère, pour une ligne.
    private var presets: [(String, String, Unit)] {
        let all: [(String, String, Unit)] = [("5 %", "5", .percent), ("10 %", "10", .percent), ("20 %", "20", .percent), ("5 €", "5", .euro), ("10 €", "10", .euro)]
        return target == .global || model.ticket.supportsLineAmountDiscount ? all : all.filter { $0.2 == .percent }
    }

    /// Action « Supprimer la remise » pour la cible choisie, `nil` s'il n'y a rien à retirer.
    private func removal(_ ticket: TicketStore) -> (() async -> Void)? {
        switch target {
        case .global:
            guard ticket.discount != nil else { return nil }
            return { await ticket.removeDiscount() }
        case .lineDiscount(let id):
            guard let line = ticket.lines.first(where: { $0.id == id }), line.discountPercent > 0 || line.discountAmount.cents > 0 else { return nil }
            return { _ = await ticket.discountLine(lineId: id, type: .percentage, value: 0, reason: "") }
        case .line:
            return nil
        }
    }

    private func apply() async {
        // Motif envoyé au serveur et stocké dans l'audit : toujours en français, jamais traduit.
        let finalReason = reason == "Autre motif" ? (customReason.isEmpty ? "Remise accordée" : customReason) : reason
        if case .line(let id) = target {
            if await model.ticket.comp(lineId: id, reason: finalReason) { dismiss() }
            return
        }
        guard let value = Decimal(string: valueText.replacingOccurrences(of: ",", with: "."), locale: Locale(identifier: "en_US_POSIX")) else {
            model.notifier.warning(String(localized: "order.invalid_discount_value"))
            return
        }
        // Même règle que le web (Math.round(x*100)/100) et LocalPosAPI : 2 décimales max, sinon le serveur répond 400.
        var raw = value, rounded = Decimal()
        NSDecimalRound(&rounded, &raw, 2, .plain)
        let ok: Bool
        if case .lineDiscount(let id) = target {
            ok = await model.ticket.discountLine(lineId: id, type: unit == .percent ? .percentage : .fixedAmount, value: rounded, reason: finalReason)
        } else {
            ok = await model.ticket.applyGlobalDiscount(type: unit == .percent ? .percentage : .fixedAmount, value: rounded, reason: finalReason)
        }
        if ok { dismiss() }
    }
}

// MARK: - Annulation d'un article envoyé

/// Annulation d'une ligne déjà envoyée en cuisine (manager ou admin) : quantité et motif obligatoire.
struct LineVoidSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let line: CartLine
    @State private var quantity = 1
    @State private var reason = ""
    /// Posé avant l'appel réseau : un second appui ne peut pas envoyer une deuxième annulation.
    @State private var isSending = false

    private var canConfirm: Bool { !isSending && !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            SheetHeader(title: String(localized: "order.line_void_title"), subtitle: line.name) { dismiss() }
            Stepper(value: $quantity, in: 1...max(1, line.quantity)) {
                Text("order.line_void_quantity \(quantity)")
            }
            .accessibilityIdentifier("linevoid.quantity")
            TextField("order.line_void_reason", text: $reason, prompt: Text("order.line_void_reason_placeholder"))
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("linevoid.reason")
                // Même borne que le serveur et `maxlength` du web : 256 unités UTF-16 (caractère entier retiré, jamais une moitié d'emoji).
                .onChange(of: reason) { while reason.utf16.count > OrderLineVoidRules.maxReasonLength { reason.removeLast() } }
            Spacer()
            ActionButton(title: String(localized: "order.line_void_confirm"), systemImage: "xmark.circle", kind: .danger) {
                guard canConfirm else { return }
                isSending = true
                Task {
                    let ok = await model.ticket.voidLine(lineId: line.id, quantity: quantity, reason: reason)
                    isSending = false
                    if ok { dismiss() }
                }
            }
            .disabled(!canConfirm)
            .accessibilityIdentifier("linevoid.confirm")
        }
        .padding(28)
        .presentationDetents([.medium])
    }
}

// MARK: - Transfert / fusion

struct TransferSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var merge = false
    @State private var target: String?

    var body: some View {
        let ticket = model.ticket
        let candidates = model.floor.diningTables.filter { $0.tableNumber != ticket.tableNumber }
        VStack(alignment: .leading, spacing: 20) {
            SheetHeader(title: String(localized: "order.transfer_sheet_title \(ticket.title)"), subtitle: String(localized: "order.transfer_sheet_subtitle")) { dismiss() }
            Picker("order.transfer_mode_label", selection: $merge) {
                Text("order.transfer_option_move").tag(false)
                Text("order.transfer_option_merge").tag(true)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("transfer.mode")
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 12)], spacing: 12) {
                    ForEach(candidates.filter { merge ? $0.status != .free : $0.status == .free }) { table in
                        Button {
                            target = table.tableNumber
                        } label: {
                            VStack(spacing: 4) {
                                Text(table.tableNumber).font(.title3.weight(.bold))
                                Text(table.status.label).font(.caption).foregroundStyle(Theme.color(for: table.status))
                            }
                            .frame(maxWidth: .infinity, minHeight: 72)
                            .background(RoundedRectangle(cornerRadius: Theme.smallRadius).fill(target == table.tableNumber ? Theme.primary.opacity(0.2) : Theme.raised))
                            .overlay(RoundedRectangle(cornerRadius: Theme.smallRadius).strokeBorder(target == table.tableNumber ? Theme.primary : .clear, lineWidth: 2))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("transfer.table.\(table.tableNumber)")
                    }
                }
            }
            ActionButton(title: String(localized: merge ? "order.transfer_merge_button" : "order.transfer_move_button"), systemImage: "arrow.left.arrow.right", kind: .primary) {
                guard let target else { return }
                Task { if await ticket.transfer(to: target, merge: merge) { dismiss() } }
            }
            .disabled(target == nil)
            .accessibilityIdentifier("transfer.confirm")
        }
        .padding(28)
        .onChange(of: merge) { target = nil }
    }
}

// MARK: - Commandes en attente (comptoir)

struct HoldSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var label = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            SheetHeader(title: String(localized: "order.hold_sheet_title"), subtitle: String(localized: "order.hold_sheet_subtitle")) { dismiss() }
            TextField("order.hold_label_placeholder", text: $label)
                .textFieldStyle(.roundedBorder)
                .font(.title3)
                .accessibilityIdentifier("hold.label")
            ActionButton(title: String(localized: "order.hold_sheet_title"), systemImage: "pause.circle.fill", kind: .primary) {
                Task { if await model.ticket.hold(label: label.isEmpty ? model.ticket.suggestedHoldLabel : label) { dismiss() } }
            }
            .accessibilityIdentifier("hold.confirm")
            Spacer()
        }
        .padding(28)
        .onAppear { if label.isEmpty { label = model.ticket.suggestedHoldLabel } }
        .presentationDetents([.height(260)])
    }
}

struct HeldOrdersSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var voiding: HeldOrder?
    @State private var supervisorPin = ""

    var body: some View {
        let ticket = model.ticket
        VStack(alignment: .leading, spacing: 16) {
            SheetHeader(title: String(localized: "order.held_orders_title"), subtitle: String(localized: "order.held_orders_count \(ticket.heldOrders.count)")) { dismiss() }
            if ticket.heldOrders.isEmpty {
                EmptyStateView(title: String(localized: "order.no_held_orders_title"), systemImage: "pause.circle", message: String(localized: "order.no_held_orders_message"))
            } else {
                List(ticket.heldOrders) { held in
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(held.customerLabel ?? String(localized: "order.default_customer_label")).font(.headline)
                            Text("order.held_order_summary \(held.itemCount) \(held.totalTtc.money.formatted) \(held.heldAtUtc.formatted(date: .omitted, time: .shortened))")
                                .font(.subheadline).foregroundStyle(Theme.inkMuted)
                        }
                        Spacer()
                        Button("order.recall_button") {
                            Task { if await ticket.recall(held) { dismiss() } }
                        }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("held.recall.\(held.customerLabel ?? "")")
                        Button("common.cancel", role: .destructive) {
                            supervisorPin = ""
                            voiding = held
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("held.void.\(held.customerLabel ?? "")")
                    }
                    .padding(.vertical, 6)
                }
                .listStyle(.plain)
            }
        }
        .padding(28)
        .sheet(item: $voiding) { held in
            VStack(spacing: 20) {
                SheetHeader(title: String(localized: "order.supervisor_auth_title"), subtitle: String(localized: "order.void_confirmation_subtitle \(held.customerLabel ?? String(localized: "order.default_customer_label"))")) { voiding = nil }
                SupervisorPinPad(pin: $supervisorPin, identifierPrefix: "void.pin")
                ActionButton(title: String(localized: "order.confirm_void_button"), systemImage: "trash", kind: .danger) {
                    Task { if await ticket.voidHeld(held, supervisorPin: supervisorPin) { voiding = nil } else { supervisorPin = "" } }
                }
                .accessibilityIdentifier("void.confirm")
            }
            .padding(28)
        }
    }
}
