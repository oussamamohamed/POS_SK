import Foundation
import Observation

/// Ticket en cours (table ou comptoir) : lignes, remises, envoi cuisine et encaissement.
@MainActor @Observable
public final class TicketStore {
    public private(set) var tableNumber: String = DiningTable.counterNumber
    public private(set) var orderId: UUID?
    public private(set) var covers: Int = 0
    public private(set) var destination: OrderDestination = .takeaway
    public private(set) var lines: [CartLine] = []
    public private(set) var discount: GlobalDiscount?
    /// Vrai si le serveur renvoie `discountAmount` (remise en montant par ligne) ; faux pour un serveur antérieur.
    public private(set) var supportsLineAmountDiscount = false
    /// Reste dû communiqué par le serveur après un paiement partiel (split).
    public private(set) var remainingBalance: Money?
    /// Le ticket du dernier encaissement a-t-il été mis en file d'impression ? nil = non demandé / inconnu.
    public private(set) var lastPrintQueued: Bool?
    public private(set) var isBusy = false
    public private(set) var heldOrders: [HeldOrder] = []

    // Paiement par article : net et part déjà couverte de chaque ligne du serveur, sélection en cours et son devis.
    public private(set) var lineNet: [UUID: Money] = [:]
    public private(set) var linePaid: [UUID: Money] = [:]
    public private(set) var itemSelection: [LineSelection] = []
    public private(set) var itemQuote: LinesQuote?
    private var lastSharedBy: [UUID: Int] = [:]

    /// Siège (nil = Partagé) et suite appliqués aux prochains articles ajoutés ; remis à zéro à chaque nouveau ticket.
    public var activeSeat: Int?
    public var activeCourse: CourseType = .direct
    /// Plus grand siège ajouté à la main (`addSeat`) : la liste des sièges ne redescend pas.
    private var addedSeat = 0

    private let api: PosAPI
    private let notifier: Notifier
    private let happyHour: HappyHourStore
    private let session: SessionStore
    private let terminalId: @MainActor () -> String
    private let onDeviceUnpaired: @MainActor () -> Void

    public init(api: PosAPI, notifier: Notifier, happyHour: HappyHourStore, session: SessionStore, terminalId: @escaping @MainActor () -> String, onDeviceUnpaired: @escaping @MainActor () -> Void = {}) {
        self.api = api
        self.notifier = notifier
        self.happyHour = happyHour
        self.session = session
        self.terminalId = terminalId
        self.onDeviceUnpaired = onDeviceUnpaired
    }

    // MARK: - Lecture

    public var isCounter: Bool { tableNumber == DiningTable.counterNumber }
    public var isEmpty: Bool { lines.isEmpty }
    public var draftLines: [CartLine] { lines.filter(\.isDraft) }
    public var hasDrafts: Bool { lines.contains(where: \.isDraft) }
    public var hasUndispatched: Bool { lines.contains { !$0.isDispatched } }
    public var itemCount: Int { lines.reduce(0) { $0 + $1.quantity } }
    /// Quantité encore à envoyer en cuisine (brouillons et lignes enregistrées non envoyées).
    public var pendingSendCount: Int { lines.filter { !$0.isDispatched }.reduce(0) { $0 + $1.quantity } }

    /// 1…max(couverts, plus grand siège des lignes, sièges ajoutés) ; vide sans couverts ni siège.
    public var seats: [Int] {
        let top = max(covers, addedSeat, lines.compactMap(\.seatNumber).max() ?? 0)
        return top >= 1 ? Array(1...top) : []
    }
    public var usesSeats: Bool { addedSeat > 0 || lines.contains { $0.seatNumber != nil } }

    public var totals: OrderTotals { OrderMath.totals(lines: lines, destination: destination, discount: discount) }

    /// Montant restant à encaisser (tient compte des paiements partiels déjà passés).
    public var amountDue: Money {
        if let remainingBalance { return min(remainingBalance, totals.totalTtc) }
        return totals.totalTtc
    }

    public var title: String { isCounter ? L10n.string("order.counter_title") : String(format: L10n.string("order.table_title"), tableNumber) }

    // MARK: - Chargement

    /// Rappelle la commande d'une table (les brouillons de la table précédente sont d'abord enregistrés).
    public func load(table: String) async {
        if table != tableNumber { await commitDraftsSilently(); resetActiveSeatAndCourse() }
        tableNumber = table
        remainingBalance = nil
        do {
            if let order = try await api.activeOrder(table: table) {
                hydrate(order)
            } else {
                reset(keepingTable: true)
                covers = 0
                destination = table == DiningTable.counterNumber ? .takeaway : .eatIn
            }
        } catch APIError.unauthorized {
            session.handleUnauthorized()
        } catch {
            notifier.error(String(format: L10n.string("order.load_error"), title))
        }
    }

    /// Ouvre (ou reprend) la vente directe au comptoir.
    public func openCounter(destination: OrderDestination = .takeaway) async {
        if tableNumber != DiningTable.counterNumber { await commitDraftsSilently(); resetActiveSeatAndCourse() }
        tableNumber = DiningTable.counterNumber
        remainingBalance = nil
        do {
            let order = try await api.openCounterOrder(terminalId: terminalId(), destination: destination)
            hydrate(order)
            if order.lines.isEmpty { self.destination = destination }
        } catch APIError.unauthorized {
            session.handleUnauthorized()
        } catch {
            reset(keepingTable: true)
            self.destination = destination
            notifier.error(error)
        }
        await refreshHeldOrders()
    }

    func hydrate(_ order: ActiveOrder) {
        let drafts = order.tableNumber == tableNumber ? draftLines : []
        orderId = order.orderId
        covers = order.coversCount
        destination = order.destination
        discount = order.globalDiscount
        lines = order.lines.map(CartLine.init(serverLine:)) + drafts
        supportsLineAmountDiscount = order.lines.contains { $0.discountAmount != nil }
        lineNet = Dictionary(order.lines.compactMap { l in l.netAmount.map { (l.lineId, $0) } }, uniquingKeysWith: { $1 })
        linePaid = Dictionary(order.lines.compactMap { l in l.paidAmount.map { (l.lineId, $0) } }, uniquingKeysWith: { $1 })
        itemSelection.removeAll { choice in !order.lines.contains { $0.lineId == choice.orderItemId } }
        // Commande en partie réglée (note partagée, part annulée) : le serveur fait foi pour le reste dû.
        if let paid = order.amountPaidTtc, let due = order.amountDueTtc { remainingBalance = paid.cents > 0 ? due : nil }
    }

    private func reset(keepingTable: Bool) {
        orderId = nil
        lines = []
        lineNet = [:]; linePaid = [:]; itemSelection = []; itemQuote = nil; lastSharedBy = [:]
        discount = nil
        remainingBalance = nil
        resetActiveSeatAndCourse()
        if !keepingTable { tableNumber = DiningTable.counterNumber }
    }

    private func resetActiveSeatAndCourse() { activeSeat = nil; activeCourse = .direct; addedSeat = 0 }

    // MARK: - Édition locale (brouillons)

    public func add(_ product: Product, selection: ModifierSelection? = nil, course: CourseType? = nil) {
        var unitPrice = product.price
        var original: Money?
        var scheduleId: UUID?
        let hh = happyHour.discountedPrice(for: product, destination: destination)
        if let hh {
            unitPrice = hh.happyHourPrice
            original = hh.standardPrice
            scheduleId = happyHour.status.activeScheduleId
        }
        let comment = selection?.kitchenComment.trimmingCharacters(in: .whitespacesAndNewlines)
        let line = CartLine(
            productId: product.id, name: product.name, unitPrice: unitPrice,
            taxRatePercent: product.taxRatePercent, taxRateTakeawayPercent: product.taxRateTakeawayPercent,
            station: product.station, modifiers: selection?.modifierLabels ?? [],
            modifiersExtra: selection?.extraTotal ?? .zero,
            kitchenComment: (comment?.isEmpty ?? true) ? nil : comment,
            course: course ?? activeCourse, quantity: 1, isHappyHourApplied: hh != nil,
            originalUnitPrice: original, happyHourScheduleId: scheduleId, seatNumber: activeSeat
        )
        if let index = lines.firstIndex(where: { $0.canMerge(with: line) }) {
            lines[index].quantity += 1
        } else {
            lines.append(line)
        }
    }

    public func increment(_ lineId: UUID) {
        guard let index = lines.firstIndex(where: { $0.id == lineId }) else { return }
        if lines[index].isDraft {
            lines[index].quantity += 1
            return
        }
        // Ligne déjà enregistrée : on ajoute un brouillon identique (fusionné côté serveur).
        var copy = lines[index]
        copy.id = UUID()
        copy.serverLineId = nil
        copy.quantity = 1
        copy.isDispatched = false
        copy.isComp = false
        copy.discountPercent = 0
        copy.discountAmount = .zero
        if let draftIndex = lines.firstIndex(where: { $0.canMerge(with: copy) }) {
            lines[draftIndex].quantity += 1
        } else {
            lines.append(copy)
        }
    }

    /// Ligne envoyée en cuisine que le manager veut annuler : la vue ouvre la feuille d'annulation.
    public var voidCandidate: UUID?
    /// Demande d'annulation / correction pas encore réussie et sa clé d'idempotence.
    @ObservationIgnored private var pendingLineVoid: (request: String, key: UUID)?
    /// Encaissement pas encore réussi et sa clé d'idempotence : la même tant que la même demande échoue (réponse perdue, refus),
    /// renouvelée après un succès (deux parts identiques d'un partage sont deux encaissements) ou quand la demande change.
    @ObservationIgnored private var pendingPayment: (request: String, key: UUID)?
    /// Paiement par article pas encore réussi : sélection, moyen, pourboire et montant du devis, rejoués à l'identique à la relance.
    @ObservationIgnored private var pendingByItem: (selection: [LineSelection], method: PaymentMethod, tip: Money, base: Money)?
    /// Idem pour l'envoi des brouillons au serveur (`commitDrafts`) : oubliée dès que le serveur a répondu par un succès.
    @ObservationIgnored private var pendingItems: (request: String, key: UUID)?

    private func paymentKey(for request: Any) -> UUID {
        let fingerprint = String(describing: request)
        if pendingPayment?.request != fingerprint { pendingPayment = (fingerprint, UUID()) }
        return pendingPayment!.key
    }

    /// Seul un manager ou un admin peut annuler une ligne déjà envoyée en cuisine.
    public func canVoid(_ line: CartLine) -> Bool { line.isDispatched && session.isManager }

    /// Retire une unité. Brouillon : local. Ligne enregistrée non envoyée : correction par l'API (la tâche renvoyée permet d'attendre).
    /// Ligne envoyée : feuille d'annulation pour un manager, refus sinon.
    @discardableResult
    public func decrement(_ lineId: UUID) -> Task<Void, Never>? {
        guard let index = lines.firstIndex(where: { $0.id == lineId }) else { return nil }
        guard lines[index].isDraft else { return correctOrAskVoid(lines[index], quantity: 1) }
        lines[index].quantity -= 1
        if lines[index].quantity <= 0 { lines.remove(at: index) }
        return nil
    }

    @discardableResult
    public func remove(_ lineId: UUID) -> Task<Void, Never>? {
        guard let index = lines.firstIndex(where: { $0.id == lineId }) else { return nil }
        guard lines[index].isDraft else { return correctOrAskVoid(lines[index], quantity: lines[index].quantity) }
        lines.remove(at: index)
        return nil
    }

    private func correctOrAskVoid(_ line: CartLine, quantity: Int) -> Task<Void, Never>? {
        if line.isDispatched {
            if canVoid(line) { voidCandidate = line.id } else { notifier.warning(L10n.string("order.line_already_sent")) }
            return nil
        }
        return Task { _ = await voidLine(lineId: line.id, quantity: quantity, reason: nil) }
    }

    /// Annule (ligne envoyée, motif obligatoire) ou corrige (non envoyée) `quantity` unités, puis relit la commande.
    /// Une clé d'idempotence par intention : gardée tant que la même demande échoue (réponse perdue, refus), renouvelée après un succès
    /// ou quand la ligne, la quantité ou le motif changent. Une nouvelle tentative ne peut donc pas annuler deux fois.
    public func voidLine(lineId: UUID, quantity: Int, reason: String?) async -> Bool {
        guard let line = lines.first(where: { $0.id == lineId }), let serverLineId = line.serverLineId else { return false }
        let trimmed = reason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if line.isDispatched, trimmed.isEmpty { return false }
        guard !isBusy else { return false } // double tap : ne pas toucher à la clé de la demande en vol
        let request = "\(serverLineId)|\(quantity)|\(line.isDispatched ? trimmed : "")"
        if pendingLineVoid?.request != request { pendingLineVoid = (request, UUID()) }
        let key = pendingLineVoid?.key
        let ok = await run {
            guard let orderId else { throw APIError.notFound(L10n.string("order.no_active_order")) }
            try await api.voidLine(orderId: orderId, lineId: serverLineId, quantity: quantity, reason: line.isDispatched ? trimmed : nil,
                                   operatorId: session.currentOperator?.id, idempotencyKey: key)
            if let order = try await api.activeOrder(table: tableNumber) { hydrate(order) }
        }
        if ok {
            pendingLineVoid = nil
            voidCandidate = nil
            if line.isDispatched { notifier.success(String(format: L10n.string("order.line_voided"), quantity, line.name, trimmed)) }
        }
        return ok
    }

    public func cycleCourse(_ lineId: UUID) {
        guard let index = lines.firstIndex(where: { $0.id == lineId }), lines[index].isDraft else { return }
        lines[index].course = lines[index].course.next
    }

    /// Ajoute le siège suivant (99 au plus) et le rend actif.
    public func addSeat() {
        guard let next = seats.last.map({ $0 + 1 }) ?? Optional(1), next <= 99 else { return }
        addedSeat = next
        activeSeat = next
    }

    /// Change le siège d'une ligne (nil = Partagé) : brouillon en local, ligne enregistrée via le serveur, ligne envoyée sans effet.
    public func setSeat(_ lineId: UUID, to seat: Int?) async {
        guard let line = lines.first(where: { $0.id == lineId }), !line.isDispatched else { return }
        guard let serverLineId = line.serverLineId else {
            if let index = lines.firstIndex(where: { $0.id == lineId }) { lines[index].seatNumber = seat }
            return
        }
        _ = await run {
            guard let orderId else { throw APIError.notFound(L10n.string("order.no_active_order")) }
            try await api.setLineSeat(orderId: orderId, lineId: serverLineId, seatNumber: seat)
            if let order = try await api.activeOrder(table: tableNumber) { hydrate(order) }
        }
    }

    /// Vide les articles non envoyés (les articles déjà en cuisine sont conservés).
    public func clearDrafts() {
        let removed = draftLines.count
        guard removed > 0 else {
            if !lines.isEmpty { notifier.warning(L10n.string("order.drafts_locked")) }
            return
        }
        lines.removeAll(where: \.isDraft)
        notifier.info(lines.isEmpty ? L10n.string("order.cleared") : String(format: L10n.string("order.drafts_removed"), removed))
    }

    // MARK: - Synchronisation serveur

    /// Enregistre les brouillons côté serveur. Renvoie l'identifiant de commande.
    @discardableResult
    public func commitDrafts() async throws -> UUID? {
        let drafts = draftLines
        guard !drafts.isEmpty else { return orderId }
        // Le serveur crée les commandes « à emporter » par défaut : une table est servie sur place,
        // le comptoir garde le mode choisi par le caissier.
        let wanted: OrderDestination = isCounter ? destination : .eatIn
        // Même envoi tant qu'il reste sans réponse (réseau coupé) : même clé, le serveur n'ajoute pas les lignes deux fois.
        let inputs = drafts.map(\.asInput)
        let fingerprint = "\(tableNumber)|\(inputs)"
        if pendingItems?.request != fingerprint { pendingItems = (fingerprint, UUID()) }
        let order = try await api.addItems(table: tableNumber, items: inputs, idempotencyKey: pendingItems?.key)
        pendingItems = nil
        lines.removeAll(where: \.isDraft)
        hydrate(order)
        if order.destination != wanted {
            do {
                try await api.setDestination(orderId: order.orderId, destination: wanted)
                destination = wanted
            } catch {
                destination = order.destination
                notifier.error(error)
            }
        }
        return orderId
    }

    private func commitDraftsSilently() async {
        guard hasDrafts else { return }
        do { try await commitDrafts() } catch { notifier.error(error) }
    }

    private func run(_ operation: () async throws -> Void) async -> Bool {
        guard !isBusy else { return false }
        isBusy = true
        defer { isBusy = false }
        do {
            try await operation()
            return true
        } catch APIError.deviceNotPaired {
            // Le brouillon reste sur l'iPad : il sera envoyé après le nouvel appairage.
            onDeviceUnpaired()
            notifier.error(APIError.deviceNotPaired)
            return false
        } catch APIError.unauthorized {
            session.handleUnauthorized()
            notifier.error(APIError.unauthorized)
            return false
        } catch {
            notifier.error(error)
            return false
        }
    }

    // MARK: - Cuisine

    /// Envoie les articles en cuisine. Renvoie `true` si l'envoi a réussi.
    @discardableResult
    public func sendToKitchen() async -> Bool {
        guard !lines.isEmpty else { notifier.warning(L10n.string("order.empty_ticket")); return false }
        guard hasUndispatched else { notifier.info(L10n.string("order.already_in_kitchen")); return false }
        let ok = await run {
            try await commitDrafts()
            try await api.dispatch(table: tableNumber)
        }
        guard ok else { return false }
        notifier.success(String(format: L10n.string("order.sent_to_kitchen"), title))
        if let order = try? await api.activeOrder(table: tableNumber) { hydrate(order) }
        return true
    }

    public func fireSuite() async {
        let ok = await run { try await api.fireSuite(table: tableNumber) }
        if ok { notifier.success(String(format: L10n.string("order.suite_fired"), title)) }
    }

    // MARK: - Destination (comptoir)

    public func switchDestination(_ newValue: OrderDestination) async {
        guard newValue != destination else { return }
        let previous = destination
        destination = newValue
        if let orderId {
            do {
                try await api.setDestination(orderId: orderId, destination: newValue)
            } catch {
                destination = previous
                notifier.error(error)
                return
            }
        }
        notifier.info(newValue == .takeaway ? L10n.string("order.mode_takeaway") : L10n.string("order.mode_eat_in"))
    }

    // MARK: - Remises

    public func applyGlobalDiscount(type: DiscountType, value: Decimal, reason: String) async -> Bool {
        guard value > 0 else { notifier.warning(L10n.string("order.discount_invalid_amount")); return false }
        let ok = await run {
            guard let id = try await commitDrafts() else { throw APIError.notFound(L10n.string("order.no_active_order")) }
            try await api.applyDiscount(orderId: id, type: type, value: value, reason: reason, operatorId: session.currentOperator?.id)
            if let order = try await api.activeOrder(table: tableNumber) { hydrate(order) }
        }
        if ok { notifier.success(String(format: L10n.string("order.discount_applied"), GlobalDiscount(type: type, value: value).label)) }
        return ok
    }

    public func removeDiscount() async {
        guard let orderId else { return }
        let ok = await run {
            try await api.removeDiscount(orderId: orderId)
            if let order = try await api.activeOrder(table: tableNumber) { hydrate(order) }
        }
        if ok { notifier.info(L10n.string("order.discount_removed")) }
    }

    /// Enregistre les brouillons avant d'ouvrir l'écran de remise, pour que chaque ligne
    /// proposée à « Offrir » ait un identifiant serveur.
    public func prepareForDiscount() async -> Bool {
        await run { try await commitDrafts() }
    }

    /// Lignes pouvant être offertes (enregistrées et pas encore offertes).
    public var compEligibleLines: [CartLine] { lines.filter { !$0.isDraft && !$0.isComp } }

    public func comp(lineId: UUID, reason: String) async -> Bool {
        guard let line = lines.first(where: { $0.id == lineId }), let serverLineId = line.serverLineId else {
            notifier.warning(L10n.string("order.comp_requires_save"))
            return false
        }
        let ok = await run {
            guard let orderId else { throw APIError.notFound(L10n.string("order.no_active_order")) }
            try await api.compItem(orderId: orderId, lineId: serverLineId, reason: reason, operatorId: session.currentOperator?.id)
            if let order = try await api.activeOrder(table: tableNumber) { hydrate(order) }
        }
        if ok { notifier.success(String(format: L10n.string("order.item_comped"), line.name)) }
        return ok
    }

    /// Remise d'une ligne enregistrée, en % ou en montant (€ TTC de la ligne entière) ; 0 la retire.
    public func discountLine(lineId: UUID, type: DiscountType, value: Decimal, reason: String) async -> Bool {
        guard let line = lines.first(where: { $0.id == lineId }), let serverLineId = line.serverLineId else {
            notifier.warning(L10n.string("order.comp_requires_save"))
            return false
        }
        let ok = await run {
            guard let orderId else { throw APIError.notFound(L10n.string("order.no_active_order")) }
            try await api.discountItem(orderId: orderId, lineId: serverLineId, type: type, value: value, reason: reason, operatorId: session.currentOperator?.id)
            if let order = try await api.activeOrder(table: tableNumber) { hydrate(order) }
        }
        if ok {
            if value > 0 { notifier.success(String(format: L10n.string("order.discount_applied"), GlobalDiscount(type: type, value: value).label)) }
            else { notifier.info(L10n.string("order.discount_removed")) }
        }
        return ok
    }

    // MARK: - Transfert / fusion

    public func transfer(to target: String, merge: Bool) async -> Bool {
        var message: String?
        let ok = await run {
            try await commitDrafts()
            let result = try await api.transfer(from: tableNumber, to: target, merge: merge)
            if result.success == false { throw APIError.server(status: 400, message: result.message) }
            message = result.message
        }
        guard ok else { return false }
        notifier.success(message ?? String(format: L10n.string("order.transferred"), target))
        await load(table: target)
        return true
    }

    // MARK: - Encaissement table

    /// Résultat d'un encaissement, pour l'affichage du rendu monnaie / reste dû.
    public struct CheckoutOutcome: Equatable, Sendable {
        public var receiptNumber: String?
        public var change: Money
        public var remaining: Money
        public var pickupNumber: String?
        public var buzzer: String?
        public var creditVoucher: CreditVoucher?
        public var isComplete: Bool { remaining.cents <= 0 }

        public init(receiptNumber: String?, change: Money, remaining: Money, pickupNumber: String? = nil, buzzer: String? = nil, creditVoucher: CreditVoucher? = nil) {
            self.receiptNumber = receiptNumber
            self.change = change
            self.remaining = remaining
            self.pickupNumber = pickupNumber
            self.buzzer = buzzer
            self.creditVoucher = creditVoucher
        }
    }

    /// Encaisse `amount` (part de split ou totalité + pourboire) avec le moyen `method`.
    public func pay(method: PaymentMethod, amount: Money, tendered: Money, printReceipt: Bool = false, tip: Money = .zero, lines selection: [LineSelection]? = nil) async -> CheckoutOutcome? {
        guard amount.cents > 0 else { notifier.warning(L10n.string("payment.zero_amount")); return nil }
        guard tendered >= amount || method != .cash else {
            notifier.warning(String(format: L10n.string("payment.insufficient_tendered"), tendered.formatted, amount.formatted))
            return nil
        }
        var outcome: CheckoutOutcome?
        let ok = await run {
            try await commitDrafts()
            let change = OrderMath.change(tendered: tendered, due: amount)
            let request = PaymentRequest(
                orderId: orderId, tableNumber: tableNumber, operatorId: session.currentOperator?.id,
                terminalId: terminalId(),
                tenders: [TenderInput(method: method, amount: amount, tendered: max(tendered, amount), changeGiven: change)],
                requestReceiptPrint: printReceipt,
                tipAmount: tip,
                lines: selection
            )
            let result = try await api.pay(request, idempotencyKey: paymentKey(for: request))
            pendingPayment = nil
            lastPrintQueued = result.printQueued
            outcome = CheckoutOutcome(receiptNumber: result.receiptNumber, change: change, remaining: result.remainingBalance)
        }
        guard ok, let outcome else { return nil }
        if outcome.isComplete {
            notifier.success(String(format: L10n.string("payment.paid_receipt"), outcome.receiptNumber ?? "NF"))
            reset(keepingTable: true)
        } else {
            remainingBalance = outcome.remaining
            notifier.info(String(format: L10n.string("payment.remaining_due"), outcome.remaining.formatted))
        }
        return outcome
    }

    // MARK: - Paiement par article

    /// Reste à payer d'une ligne du serveur (net − part couverte) ; nil si le serveur ne le communique pas.
    public func lineRemaining(_ lineId: UUID) -> Money? {
        lineNet[lineId].map { ($0 - (linePaid[lineId] ?? .zero)).clampedAtZero() }
    }

    /// Convives proposés pour la prochaine part d'une ligne : le précédent moins un (les autres se partagent le reste).
    public func suggestedSharedBy(for lineId: UUID) -> Int { lastSharedBy[lineId].map(PaymentPlan.nextSharedBy(after:)) ?? 1 }

    /// Choisit `quantity` unités de la ligne partagées entre `sharedBy` convives ; `quantity` 0 retire la ligne de la sélection.
    public func selectItem(_ lineId: UUID, quantity: Int, sharedBy: Int) {
        itemSelection.removeAll { $0.orderItemId == lineId }
        if quantity > 0 { itemSelection.append(LineSelection(orderItemId: lineId, quantity: quantity, sharedBy: min(max(sharedBy, 1), LineSelection.maxSharedBy))) }
        itemQuote = nil
    }

    /// Sélectionne (ou, si tout y est déjà, retire) les quantités entières restant à payer des lignes d'un siège.
    public func toggleSeatForPayment(_ seat: Int) {
        let payable = lines.filter { $0.seatNumber == seat && $0.serverLineId != nil && (lineRemaining($0.id) ?? .zero).cents > 0 }
        let allSelected = !payable.isEmpty && payable.allSatisfy { line in itemSelection.contains { $0.orderItemId == line.id } }
        for line in payable { selectItem(line.id, quantity: allSelected ? 0 : line.quantity, sharedBy: 1) }
    }

    public func clearItemSelection() { itemSelection = []; itemQuote = nil; pendingByItem = nil }

    /// Devis de la sélection (rien n'est écrit) ; un refus s'affiche et vide le devis.
    @discardableResult
    public func refreshItemQuote() async -> LinesQuote? {
        guard let orderId, !itemSelection.isEmpty else { itemQuote = nil; return nil }
        do {
            itemQuote = try await api.quoteLines(orderId: orderId, lines: itemSelection)
        } catch APIError.unauthorized {
            session.handleUnauthorized()
        } catch {
            itemQuote = nil
            notifier.error(error)
        }
        return itemQuote
    }

    /// Encaisse la sélection : devis, puis règlement du montant du devis (+ pourboire). La sélection est vidée si le règlement passe.
    public func payByItem(method: PaymentMethod, tendered: Money? = nil, printReceipt: Bool = false, tip: Money = .zero) async -> CheckoutOutcome? {
        let chosen = itemSelection
        // Relance après un échec (réponse perdue) : même sélection, même montant, donc même clé : le serveur rejoue le reçu déjà écrit.
        // Un nouveau devis changerait le montant (le reste a baissé) et ferait payer deux fois.
        let base: Money
        if let pending = pendingByItem, pending.selection == chosen, pending.method == method, pending.tip == tip {
            base = pending.base
        } else {
            guard let quote = await refreshItemQuote() else { return nil }
            base = quote.amount
            pendingByItem = (chosen, method, tip, base)
        }
        let amount = base + tip
        guard let outcome = await pay(method: method, amount: amount, tendered: tendered ?? amount, printReceipt: printReceipt, tip: tip, lines: chosen) else { return nil }
        pendingByItem = nil
        for choice in chosen { lastSharedBy[choice.orderItemId] = choice.sharedBy }
        itemSelection = []
        itemQuote = nil
        if !outcome.isComplete { await load(table: tableNumber) } // parts couvertes et reste dû à jour
        return outcome
    }

    // MARK: - Encaissement comptoir

    public func counterCheckout(method: PaymentMethod, amount: Money, tendered: Money, tip: Money, buzzer: String?, printReceipt: Bool, policy: MealVoucherPolicy) async -> CheckoutOutcome? {
        guard !lines.isEmpty else { notifier.warning(L10n.string("order.empty_ticket")); return nil }
        if method == .cash && tendered < amount {
            notifier.warning(String(format: L10n.string("payment.insufficient_amount"), tendered.formatted, amount.formatted))
            return nil
        }
        var outcome: CheckoutOutcome?
        let ok = await run {
            guard let id = try await commitDrafts() else { throw APIError.notFound(L10n.string("order.counter_order_not_found")) }
            let trimmedBuzzer = buzzer?.trimmingCharacters(in: .whitespaces)
            let request = CounterCheckoutRequest(
                orderId: id, terminalId: terminalId(), destination: destination,
                pickupBuzzer: (trimmedBuzzer?.isEmpty ?? true) ? nil : trimmedBuzzer,
                tipAmount: tip, requestFiscalReceiptPrint: printReceipt, mealVoucherPolicy: policy,
                tenders: [CounterTender(method: method, amount: min(tendered, amount), tendered: tendered, facialValue: method == .mealVoucher ? tendered : nil)]
            )
            let result = try await api.counterCheckout(request, idempotencyKey: paymentKey(for: request))
            pendingPayment = nil
            lastPrintQueued = result.printQueued
            outcome = CheckoutOutcome(
                receiptNumber: result.receiptNumber, change: result.changeGiven, remaining: result.remainingBalance,
                pickupNumber: result.pickupNumber, buzzer: (trimmedBuzzer?.isEmpty ?? true) ? nil : trimmedBuzzer,
                creditVoucher: result.issuedCreditVoucher
            )
        }
        guard ok, let outcome else { return nil }
        if outcome.isComplete {
            notifier.success(String(format: L10n.string("payment.sale_validated"), outcome.pickupNumber ?? ""))
            reset(keepingTable: true)
        } else {
            remainingBalance = outcome.remaining
        }
        return outcome
    }

    // MARK: - Facturation chambre (PMS hôtel)

    public func chargeRoom(_ room: HotelRoom, tip: Money, signaturePNG: Data?) async -> Bool {
        var message: String?
        let ok = await run {
            try await commitDrafts()
            let signature = signaturePNG.map { "data:image/png;base64,\($0.base64EncodedString())" }
            let result = try await api.chargeRoom(RoomChargeRequest(
                orderId: orderId, tableNumber: tableNumber, roomNumber: room.roomNumber, guestName: room.guestName,
                amount: amountDue, tipAmount: tip, signatureDataUrl: signature, notes: "Facturation chambre \(room.roomNumber)"
            ))
            if result.success == false { throw APIError.server(status: 400, message: result.message) }
            message = result.message
        }
        guard ok else { return false }
        notifier.success(message ?? L10n.string("payment.room_charge_validated"))
        reset(keepingTable: true)
        return true
    }

    // MARK: - Commandes en attente (comptoir)

    public func refreshHeldOrders() async {
        heldOrders = (try? await api.heldOrders(terminalId: terminalId())) ?? heldOrders
    }

    /// Nom proposé à la mise en attente : premier « Client #N » pas encore utilisé.
    public var suggestedHoldLabel: String {
        let used = Set(heldOrders.compactMap(\.customerLabel))
        var number = 1
        while used.contains("Client #\(number)") { number += 1 }
        return "Client #\(number)"
    }

    public func hold(label: String) async -> Bool {
        guard !lines.isEmpty else { notifier.warning(L10n.string("payment.empty_ticket_hold")); return false }
        // Nom par défaut envoyé au serveur et journalisé : texte figé, non localisé (cf. règles projet).
        let name = label.trimmingCharacters(in: .whitespaces).isEmpty ? "Client comptoir" : label
        let ok = await run {
            guard let id = try await commitDrafts() else { throw APIError.notFound(L10n.string("order.order_not_found")) }
            try await api.holdOrder(orderId: id, terminalId: terminalId(), label: name)
        }
        guard ok else { return false }
        notifier.success(String(format: L10n.string("payment.order_held"), name))
        reset(keepingTable: true)
        await openCounter(destination: destination)
        return true
    }

    public func recall(_ held: HeldOrder) async -> Bool {
        if hasDrafts, isCounter {
            notifier.warning(L10n.string("payment.hold_current_first"))
            return false
        }
        let ok = await run {
            let order = try await api.recallHeldOrder(holdId: held.holdId)
            tableNumber = DiningTable.counterNumber
            lines = []
            hydrate(order)
        }
        guard ok else { return false }
        notifier.success(L10n.string("payment.order_recalled"))
        await refreshHeldOrders()
        return true
    }

    public func voidHeld(_ held: HeldOrder, supervisorPin: String) async -> Bool {
        guard !supervisorPin.isEmpty else { notifier.warning(L10n.string("payment.supervisor_pin_required")); return false }
        // Motif envoyé au serveur et journalisé : texte figé, non localisé (cf. règles projet).
        let ok = await run {
            try await api.voidHeldOrder(holdId: held.holdId, supervisorPin: supervisorPin, reason: "Annulation au comptoir", terminalId: terminalId())
        }
        guard ok else { return false }
        notifier.success(L10n.string("payment.held_order_voided"))
        await refreshHeldOrders()
        return true
    }
}
