import Foundation

extension LocalPosAPI {
    private static let discountFailed = APIError.server(status: 400, message: "Opération de remise échouée.")
    /// Au-delà de 2 décimales, serveur (arrondi au plus loin de zéro) et clients arrondiraient différemment au centime.
    private static let discountTooPrecise = APIError.server(status: 400, message: "La valeur de la remise est limitée à 2 décimales.")
    private static let compFailed = APIError.server(status: 400, message: "Opération de gratuité échouée.")

    /// Remise globale sur la commande. Refusée (même message générique que le serveur) si la valeur est négative, si un pourcentage dépasse
    /// 100, si le motif est vide ou si la commande est inconnue. Chaque remise est journalisée dans `OrderDiscountAudits`.
    public func applyDiscount(orderId: UUID, type: DiscountType, value: Decimal, reason: String, operatorId: UUID?) async throws {
        try requireManager()
        let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        var cents = value * 100, wholeCents = Decimal()
        NSDecimalRound(&wholeCents, &cents, 0, .plain)
        guard cents == wholeCents else { throw Self.discountTooPrecise }
        guard value >= 0, !trimmed.isEmpty, !(type == .percentage && value > 100) else { throw Self.discountFailed }
        let orders = orderRepository, payments = fiscalRepository
        try db.transaction {
            guard let order = try orders.order(id: orderId) else { throw Self.discountFailed }
            guard try orders.status(of: orderId)?.isModifiable == true else { throw APIError.localOrderClosed }
            guard try !payments.hasActiveReceipt(orderId: orderId) else { throw APIError.localOrderLockedByReceipt }
            let totals = OrderMath.totals(
                lines: order.lines.map(CartLine.init(serverLine:)), destination: order.destination,
                discount: GlobalDiscount(type: type, value: value, reason: trimmed)
            )
            _ = try orders.setDiscount(orderId: orderId, type: type, value: value, reason: trimmed)
            try orders.insertDiscountAudit(
                orderId: orderId, itemId: nil, type: type, value: value, saved: (totals.subtotalTtc - totals.totalTtc).clampedAtZero(),
                reason: trimmed, operatorId: operatorId ?? localNoOperator
            )
        }
    }

    public func removeDiscount(orderId: UUID) async throws {
        try requireManager()
        // Écart assumé : commande inconnue → 404 (le .NET lève une exception non gérée) ; commande réglée ou annulée → 409.
        let orders = orderRepository, payments = fiscalRepository
        try db.transaction {
            guard let status = try orders.status(of: orderId) else { throw APIError.notFound("Commande introuvable.") }
            guard status.isModifiable else { throw APIError.localOrderClosed }
            guard try !payments.hasActiveReceipt(orderId: orderId) else { throw APIError.localOrderLockedByReceipt }
            _ = try orders.setDiscount(orderId: orderId, type: nil, value: 0, reason: nil)
        }
    }

    /// Offre une ligne (gratuité). L'économie journalisée est `prix unitaire × quantité`, hors options (comme `CompOrderItemAsync`).
    public func compItem(orderId: UUID, lineId: UUID, reason: String, operatorId: UUID?) async throws {
        try requireManager()
        let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw Self.compFailed }
        let orders = orderRepository, payments = fiscalRepository
        try db.transaction {
            guard let order = try orders.order(id: orderId) else { throw Self.compFailed }
            guard try orders.status(of: orderId)?.isModifiable == true else { throw APIError.localOrderClosed }
            guard try !payments.hasActiveReceipt(orderId: orderId) else { throw APIError.localOrderLockedByReceipt }
            guard let line = order.lines.first(where: { $0.lineId == lineId }) else { throw Self.compFailed }
            guard try orders.comp(lineId: lineId, orderId: orderId, reason: trimmed) else { throw Self.compFailed }
            try orders.insertDiscountAudit(
                orderId: orderId, itemId: lineId, type: .comp, value: 100, saved: line.unitPrice * line.quantity,
                reason: trimmed, operatorId: operatorId ?? localNoOperator
            )
        }
    }

    /// Remise sur une ligne (`DiscountOrderItemAsync`), en % ou en montant TTC sur la ligne entière : un seul des deux est non nul.
    /// 0 la retire sans trace ; sinon motif obligatoire, ligne offerte refusée, économie journalisée = TTC de la ligne avant − après.
    public func discountItem(orderId: UUID, lineId: UUID, type: DiscountType, value: Decimal, reason: String, operatorId: UUID?) async throws {
        try requireManager()
        guard type == .percentage || type == .fixedAmount else { throw Self.discountFailed }
        let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value >= 0, type == .fixedAmount || value <= 100 else { throw Self.discountFailed }
        var cents = value * 100, wholeCents = Decimal()
        NSDecimalRound(&wholeCents, &cents, 0, .plain)
        guard cents == wholeCents else { throw Self.discountTooPrecise }
        guard value == 0 || !trimmed.isEmpty else { throw Self.discountFailed }
        let percent = type == .percentage ? value : 0
        let amount = type == .fixedAmount ? Money(euros: value) : .zero
        let orders = orderRepository, payments = fiscalRepository
        try db.transaction {
            guard let order = try orders.order(id: orderId) else { throw Self.discountFailed }
            guard try orders.status(of: orderId)?.isModifiable == true else { throw APIError.localOrderClosed }
            guard try !payments.hasActiveReceipt(orderId: orderId) else { throw APIError.localOrderLockedByReceipt }
            guard let line = order.lines.first(where: { $0.lineId == lineId }) else { throw Self.discountFailed }
            var discounted = CartLine(serverLine: line)
            let before = OrderMath.lineTotal(discounted)
            discounted.discountPercent = percent
            discounted.discountAmount = amount
            guard try orders.setLineDiscount(lineId: lineId, orderId: orderId, percent: percent, amountCents: amount.cents) else { throw Self.discountFailed }
            guard value > 0 else { return }
            try orders.insertDiscountAudit(
                orderId: orderId, itemId: lineId, type: type, value: value,
                saved: (before - OrderMath.lineTotal(discounted)).clampedAtZero(), reason: trimmed, operatorId: operatorId ?? localNoOperator
            )
        }
    }

    /// Siège d'une ligne non envoyée (`SetLineSeatAsync`, tout opérateur). Même ordre de contrôles que le serveur : plage (400), ligne
    /// inconnue (404), commande verrouillée par un reçu, ligne déjà envoyée (`line_already_sent`).
    public func setLineSeat(orderId: UUID, lineId: UUID, seatNumber: Int?) async throws {
        try requireAuth()
        guard seatNumber.map({ (1...99).contains($0) }) ?? true else {
            throw APIError.server(status: 400, message: "Ligne de commande invalide : la quantité doit être positive et les montants ne peuvent pas être négatifs.")
        }
        let orders = orderRepository, payments = fiscalRepository
        try db.transaction {
            guard let line = try orders.order(id: orderId)?.lines.first(where: { $0.lineId == lineId }) else { throw APIError.notFound(nil) }
            guard try !payments.hasActiveReceipt(orderId: orderId) else { throw APIError.localOrderLockedByReceipt }
            guard !line.isDispatched else { throw APIError.lineAlreadySent }
            _ = try orders.setLineSeat(lineId: lineId, orderId: orderId, seatNumber: seatNumber)
        }
    }
}
