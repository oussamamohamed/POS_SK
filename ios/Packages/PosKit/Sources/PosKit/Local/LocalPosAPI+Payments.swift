import Foundation

struct LocalSettlement {
    let receiptNumber: String
    let fiscalSignature: String
    let totalPaid: Money
    let changeGiven: Money
    let remaining: Money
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
            stockRepository.recordSale(order: order, operatorId: nil)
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
    func settle(order: ActiveOrder, tenders: [(method: PaymentMethod, amount: Money, tendered: Money)], terminalId: String) throws -> LocalSettlement {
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
        let amounts = FiscalReceiptMath.amounts(
            order: order, totalPaidCents: totalPaid.cents, tipCents: tip.cents, priorFiscalTtcCents: try fiscal.priorFiscalTtcCents(orderId: order.orderId),
            coveredByItem: try fiscal.coveredByItem(orderId: order.orderId)
        )
        // Seules les espèces rendent la monnaie : jamais la valeur faciale d'un titre-restaurant ni une carte sur-saisie.
        var change = Money.zero
        var inputs: [FiscalTenderInput] = []
        for tender in tenders {
            let tenderChange = tender.method == .cash ? (tender.tendered - tender.amount).clampedAtZero() : .zero
            change += tenderChange
            inputs.append(FiscalTenderInput(method: tender.method, amount: tender.amount.cents, tendered: tender.tendered.cents, change: tenderChange.cents))
        }
        guard let context = try fiscal.receiptContext(orderId: order.orderId) else { throw Self.paymentFailed }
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
        let card = try await chargeCard(request.tenders.map { ($0.method, $0.amount) }, orderId: orderId) { $0 + request.tipAmount }
        do {
            return try await recordPayment(request)
        } catch {
            logCardNotRecorded(card, orderId: orderId)
            throw error
        }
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
            let settlement = try settle(order: order, tenders: tenders, terminalId: request.terminalId)
            return (orderId, PaymentResult(
                receiptNumber: settlement.receiptNumber, totalPaid: settlement.totalPaid, changeGiven: settlement.changeGiven,
                remainingBalance: settlement.remaining, fiscalSignature: settlement.fiscalSignature, printQueued: false
            ))
        }
        // Après la validation : ticket seulement s'il est demandé et que la note est soldée.
        guard request.requestReceiptPrint, result.remainingBalance == .zero, let number = result.receiptNumber else { return result }
        var printed = result
        printed.printQueued = queueTableReceipt(orderId: paidOrderId, receiptNumber: number, hasCash: request.tenders.contains { $0.method == .cash })
        return printed
    }
}
