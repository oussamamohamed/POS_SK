import Foundation

struct LocalSettlement {
    let receiptNumber: String
    let fiscalSignature: String
    let totalPaid: Money
    let changeGiven: Money
    let remaining: Money
}

extension LineSelectionError {
    /// Même statut et même message que l'API .NET (`errors.invalid_selection`, `errors.line_exhausted`, `errors.amount_mismatch`).
    var apiError: APIError {
        switch self {
        case .invalidSelection: .server(status: 400, message: "Sélection d'articles invalide.")
        case .lineExhausted: .server(status: 409, message: "Un article de la sélection est déjà payé en totalité.")
        case .amountMismatch: .server(status: 400, message: "Les règlements ne correspondent pas aux articles choisis.")
        }
    }
}

extension LocalPosAPI {
    static let paymentFailed = APIError.server(status: 400, message: "Échec de l'encaissement.")

    /// Terminal des reçus, retraits et mises en attente. Comme le serveur, qui prend le terminal de l'appareil et ignore celui de la requête,
    /// le poste autonome n'a qu'un terminal : `T01`.
    func normalizedTerminal(_ requested: String) -> String { Self.standaloneTerminalId }

    /// Total TTC de la commande, pourboire déjà enregistré et montant déjà réglé (net des annulations).
    func balance(of order: ActiveOrder) throws -> (total: Money, tip: Money, paid: Money) {
        let total = decorate(order).totalTtcAmount ?? .zero
        let tip = Money(cents: try orderRepository.tipCents(of: order.orderId))
        let paid = Money(cents: try fiscalRepository.paidCents(orderId: order.orderId))
        return (total, tip, paid)
    }

    /// Clôture la commande (réglée ou annulée) et libère la table qui pointe encore sur elle (pas forcément `order.tableNumber`).
    func closeOrder(_ order: ActiveOrder, as status: LocalOrderStatus) throws {
        try orderRepository.setStatus(orderId: order.orderId, status)
        if status == .paid {
            // Consommation du stock dans la transaction du règlement ; jamais bloquante pour la vente, hors de toute chaîne fiscale.
            stockRepository.recordSale(order: order, operatorId: nil, now: clock())
            _ = try? stockRepository.refreshAutoAvailability()
            _ = try? alertRepository.evaluate(now: clock()) // seuils d'alerte : une panne ne remet jamais en cause l'encaissement
        }
        if let table = try floorRepository.tables().first(where: { $0.activeOrderId == order.orderId }) {
            try floorRepository.update(table.tableNumber, status: .free, covers: 0, waiterName: nil, waiterId: nil, activeOrderId: nil, openedAt: nil)
            try reservationRepository.completeSeated(table: table.tableNumber, now: clock())
        }
    }

    /// Enregistre des règlements sur une commande et écrit le reçu fiscal (chaîne `T01`). Refuse (sans rien écrire) un montant ≤ 0,
    /// un total supérieur au solde dû ou une commande déjà réglée ou annulée. Une liste de règlements vide n'est acceptée que pour une
    /// commande à total nul (offerte ou remisée à 100 %) : elle est clôturée avec un reçu à zéro. À appeler dans une transaction.
    func settle(order: ActiveOrder, tenders: [(method: PaymentMethod, amount: Money, tendered: Money)], terminalId: String, lines: [LineSelection]? = nil) throws -> LocalSettlement {
        let (total, tip, paid) = try balance(of: order)
        let isFreeOrder = tenders.isEmpty && total + tip == .zero && !order.lines.isEmpty
        guard isFreeOrder || (!tenders.isEmpty && tenders.allSatisfy({ $0.amount > .zero && $0.tendered >= .zero })),
              try orderRepository.status(of: order.orderId)?.isModifiable == true
        else { throw Self.paymentFailed }
        let remainingBefore = (total + tip - paid).clampedAtZero()
        let totalPaid = tenders.reduce(Money.zero) { $0 + $1.amount }
        guard totalPaid <= remainingBefore else { throw Self.paymentFailed }

        let terminal = normalizedTerminal(terminalId)
        let fiscal = fiscalRepository
        let prior = try fiscal.priorFiscalTtcCents(orderId: order.orderId), covered = try fiscal.coveredByItem(orderId: order.orderId)
        let amounts: FiscalReceiptAmounts
        if let lines {
            do {
                amounts = try FiscalReceiptMath.amounts(order: order, totalPaidCents: totalPaid.cents, tipCents: tip.cents, priorFiscalTtcCents: prior,
                                                        coveredByItem: covered, selection: lines)
            } catch let error as LineSelectionError { throw error.apiError }
        } else {
            amounts = FiscalReceiptMath.amounts(order: order, totalPaidCents: totalPaid.cents, tipCents: tip.cents, priorFiscalTtcCents: prior, coveredByItem: covered)
        }
        // Seules les espèces rendent la monnaie : jamais la valeur faciale d'un titre-restaurant ni une carte sur-saisie.
        var change = Money.zero
        var inputs: [FiscalTenderInput] = []
        for tender in tenders {
            let tenderChange = tender.method == .cash ? (tender.tendered - tender.amount).clampedAtZero() : .zero
            change += tenderChange
            inputs.append(FiscalTenderInput(method: tender.method, amount: tender.amount.cents, tendered: tender.tendered.cents, change: tenderChange.cents))
        }
        guard var context = try fiscal.receiptContext(orderId: order.orderId) else { throw Self.paymentFailed }
        // BOFiP § 150 : carte payée sur un compte Stripe de test, le reçu (signé) doit le dire.
        if cardTerminal?.isSimulation == true, tenders.contains(where: { $0.method == .creditCard }) { context.simulation = true }
        let receipt = try fiscal.appendReceipt(orderId: order.orderId, terminalId: terminal, amounts: amounts, tenders: inputs, context: context, now: clock())
        let remaining = remainingBefore - totalPaid
        if remaining == .zero { try closeOrder(order, as: .paid) }
        return LocalSettlement(receiptNumber: receipt.receiptNumber, fiscalSignature: receipt.signature, totalPaid: totalPaid, changeGiven: change, remaining: remaining)
    }

    /// Règlement d'une table, en une ou plusieurs fois (note partagée). Le pourboire n'est accepté qu'au paiement qui solde la note.
    /// `idempotencyKey` est ignorée : appel en processus, sans réseau ni nouvelle tentative ; `TicketStore` arrête le double tap.
    public func pay(_ request: PaymentRequest, idempotencyKey: UUID?) async throws -> PaymentResult {
        try requireAuth()
        guard request.tipAmount >= .zero else { throw APIError.server(status: 400, message: "Montant de pourboire invalide.") }
        // TPE : le montant part au terminal avant toute écriture ; refus ou délai = rien n'est soldé, l'opérateur relance.
        let orderId = try request.orderId ?? floorRepository.table(request.tableNumber)?.activeOrderId
        try checkSelectionBeforeCharge(request, orderId: orderId)
        let card = try await chargeCard(request.tenders.map { ($0.method, $0.amount) }, orderId: orderId) { $0 + request.tipAmount }
        do {
            return try await recordPayment(request)
        } catch {
            logCardNotRecorded(card, orderId: orderId)
            throw error
        }
    }

    /// Comme le .NET : une sélection invalide ou un montant qui ne correspond pas est refusé avant tout débit du TPE.
    private func checkSelectionBeforeCharge(_ request: PaymentRequest, orderId: UUID?) throws {
        guard let lines = request.lines, let orderId, let order = try orderRepository.order(id: orderId) else { return }
        do {
            let quote = try FiscalReceiptMath.quote(order: order, selection: lines, coveredByItem: try fiscalRepository.coveredByItem(orderId: orderId))
            let offered = request.tenders.reduce(0) { $0 + $1.amount.cents }
            let (total, tip, paid) = try balance(of: order)
            // Parts arrondies après un ajout d'articles : jamais plus que le reste dû (le .NET refuse de même avant le TPE).
            guard offered - request.tipAmount.cents == quote.totalCents, quote.totalCents <= max(0, (total + tip - paid).cents) else { throw LineSelectionError.amountMismatch }
        } catch let error as LineSelectionError { throw error.apiError }
    }

    private func recordPayment(_ request: PaymentRequest) async throws -> PaymentResult {
        try requireAuth()
        guard request.tipAmount >= .zero else { throw APIError.server(status: 400, message: "Montant de pourboire invalide.") }
        let floor = floorRepository, orders = orderRepository, holds = holdRepository
        let (paidOrderId, result) = try db.transaction { () throws -> (UUID, PaymentResult) in
            let notFound = APIError.server(status: 400, message: "Commande introuvable pour ce règlement.")
            // Le repli sur la commande de la table ne vaut que sans `orderId` : un identifiant inconnu n'encaisse jamais une autre commande.
            guard let orderId = try request.orderId ?? floor.table(request.tableNumber)?.activeOrderId,
                  let order = try orders.order(id: orderId)
            else { throw notFound }
            guard try !holds.hasActiveHold(orderId: orderId) else { throw APIError.localOrderHeld }
            let tenders = request.tenders.map { (method: $0.method, amount: $0.amount, tendered: $0.tendered) }
            if request.tipAmount > .zero {
                let (total, tip, paid) = try balance(of: order)
                let remaining = total + tip - paid
                let offered = tenders.reduce(Money.zero) { $0 + $1.amount }
                guard offered >= remaining + request.tipAmount else {
                    throw APIError.server(status: 400, message: "Le pourboire ne peut être ajouté qu'au paiement qui solde la note.")
                }
                try orders.setTip(orderId: orderId, cents: tip.cents + request.tipAmount.cents)
            }
            let settlement = try settle(order: order, tenders: tenders, terminalId: request.terminalId, lines: request.lines)
            return (orderId, PaymentResult(
                receiptNumber: settlement.receiptNumber, totalPaid: settlement.totalPaid, changeGiven: settlement.changeGiven,
                remainingBalance: settlement.remaining, fiscalSignature: settlement.fiscalSignature, printQueued: false
            ))
        }
        // Après la validation : ticket seulement s'il est demandé et que la note est soldée (un reçu par article s'imprime toujours).
        guard request.requestReceiptPrint, result.remainingBalance == .zero || request.lines != nil, let number = result.receiptNumber else { return result }
        var printed = result
        printed.printQueued = queueTableReceipt(orderId: paidOrderId, receiptNumber: number, hasCash: request.tenders.contains { $0.method == .cash })
        return printed
    }

    /// Devis d'une sélection d'articles : n'écrit rien. Les refus portent le statut et le message de l'API .NET.
    public func quoteLines(orderId: UUID, lines: [LineSelection]) async throws -> LinesQuote {
        try requireAuth()
        guard let order = try orderRepository.order(id: orderId) else { throw APIError.server(status: 400, message: "Commande introuvable pour ce règlement.") }
        do {
            let quote = try FiscalReceiptMath.quote(order: order, selection: lines, coveredByItem: try fiscalRepository.coveredByItem(orderId: orderId))
            return LinesQuote(
                amount: Money(cents: quote.totalCents), vatByRate: [:], mealVoucherEligibleAmount: .zero,
                lines: order.lines.compactMap { line in quote.amountByItem[line.lineId].map { LinesQuote.Line(orderItemId: line.lineId, amount: Money(cents: $0)) } }
            )
        } catch let error as LineSelectionError { throw error.apiError }
    }
}
