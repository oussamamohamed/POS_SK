import Foundation

extension LocalPosAPI {
    /// Une commande prise sur une table de salle est consommée sur place ; seul « Comptoir » (ventes directes) reste à emporter
    /// (`TableManagementService.DestinationForTable`).
    func defaultDestination(forTable number: String) -> OrderDestination {
        number.caseInsensitiveCompare(DiningTable.counterNumber) == .orderedSame ? .takeaway : .eatIn
    }

    /// Renseigne le total de chaque ligne et le total TTC de la commande (même calcul que le serveur : `OrderMath`).
    func decorate(_ order: ActiveOrder) -> ActiveOrder {
        var decorated = order
        let cart = decorated.lines.map(CartLine.init(serverLine:))
        for index in decorated.lines.indices { decorated.lines[index].totalPrice = OrderMath.lineTotal(cart[index]) }
        decorated.totalTtcAmount = OrderMath.totals(lines: cart, destination: decorated.destination, discount: decorated.globalDiscount).totalTtc
        return decorated
    }

    /// Commande active d'une table, avec serveur, couverts et heure d'ouverture de la table.
    func activeOrder(on table: DiningTable) throws -> ActiveOrder? {
        guard let id = table.activeOrderId, var order = try orderRepository.order(id: id) else { return nil }
        order.waiterName = table.assignedWaiterName
        order.coversCount = table.coversCount
        order.openedAtUtc = table.openedAtUtc ?? order.openedAtUtc
        // Même reste dû que le règlement et la Z (`PaymentSettlementRules.DueCents`) : TTC + pourboire conservé − réglé.
        let (total, tip, paid) = try balance(of: order)
        order.amountPaidTtc = paid
        order.amountDueTtc = (total + tip - paid).clampedAtZero()
        var decorated = decorate(order)
        let nets = FiscalReceiptMath.netByLine(order: order), covered = try fiscalRepository.coveredByItem(orderId: id)
        for index in decorated.lines.indices {
            let lineId = decorated.lines[index].lineId
            decorated.lines[index].netAmount = Money(cents: nets[lineId] ?? 0)
            decorated.lines[index].paidAmount = Money(cents: covered[lineId] ?? 0)
        }
        return decorated
    }

    public func openTable(number: String, covers: Int, operatorId: UUID?, waiterName: String?) async throws {
        try requireAuth()
        let covers = covers <= 0 ? 2 : covers
        let floor = floorRepository, orders = orderRepository
        try db.transaction {
            if try !floor.tableExists(number) { try floor.insert(DiningTable(tableNumber: number, capacity: covers)) }
            let existing = try floor.table(number)
            // Une table déjà occupée garde sa commande (comme le .NET : une commande à encaisser ne devient jamais orpheline).
            let orderId: UUID
            if let id = existing?.activeOrderId, try orders.order(id: id) != nil {
                orderId = id
            } else {
                let created = ActiveOrder(tableNumber: number, openedAtUtc: clock(), destination: defaultDestination(forTable: number))
                try orders.insert(created, operatorId: operatorId ?? localNoOperator, status: .open)
                orderId = created.orderId
            }
            let openedAt = existing?.activeOrderId == nil ? Date() : (existing?.openedAtUtc ?? Date())
            try floor.update(number, status: .occupied, covers: covers, waiterName: waiterName ?? "Serveur", waiterId: operatorId, activeOrderId: orderId, openedAt: openedAt)
        }
    }

    public func activeOrder(table: String) async throws -> ActiveOrder? {
        try requireAuth()
        guard let found = try floorRepository.table(table) else { return nil }
        return try activeOrder(on: found)
    }

    public func addItems(table number: String, items: [OrderItemInput], idempotencyKey: UUID?) async throws -> ActiveOrder {
        try requireAuth()
        guard items.allSatisfy({ $0.quantity > 0 && $0.unitPrice >= .zero && $0.modifiersPriceExtra >= .zero }) else {
            throw APIError.server(status: 400, message: "Ligne de commande invalide : la quantité doit être positive et les montants ne peuvent pas être négatifs.")
        }
        let floor = floorRepository, orders = orderRepository, catalog = catalogRepository
        try db.transaction {
            // Le refus annule toute la transaction : les lignes déjà envoyées ne bougent pas.
            for input in items {
                if try catalog.isOutOfStock(productId: input.productId) { throw Self.productUnavailable }
            }
            if try !floor.tableExists(number) { try floor.insert(DiningTable(tableNumber: number, capacity: 2)) }
            guard let table = try floor.table(number) else { throw SQLiteError(code: -1, message: "Table \(number) introuvable après création") }
            let orderId: UUID
            if let id = table.activeOrderId, try orders.order(id: id) != nil {
                orderId = id
            } else {
                let created = ActiveOrder(tableNumber: number, openedAtUtc: clock(), destination: defaultDestination(forTable: number))
                try orders.insert(created, operatorId: localNoOperator, status: .open)
                orderId = created.orderId
            }
            var lines = try orders.lines(orderId: orderId)
            for input in items {
                let sameLine = lines.firstIndex {
                    !$0.isDispatched && $0.productId == input.productId && $0.course == input.course && $0.unitPrice == input.unitPrice
                        && $0.isHappyHourApplied == input.isHappyHourApplied && $0.modifiersPriceExtra == input.modifiersPriceExtra
                        && $0.modifiersSummary == input.modifiers && !$0.isComp && $0.discountPercent == 0 && ($0.discountAmount ?? .zero) == .zero
                        && $0.seatNumber == input.seatNumber
                }
                if let index = sameLine {
                    lines[index].quantity += input.quantity
                    try orders.setQuantity(lineId: lines[index].lineId, quantity: lines[index].quantity)
                } else {
                    let line = OrderLine(
                        productId: input.productId, productName: input.productName, quantity: input.quantity, unitPrice: input.unitPrice,
                        taxRatePercent: input.taxRatePercent, preparationStationId: input.preparationStationId, modifiersSummary: input.modifiers,
                        course: input.course, modifiersPriceExtra: input.modifiersPriceExtra, taxRateTakeawayPercent: input.taxRateTakeawayPercent,
                        isHappyHourApplied: input.isHappyHourApplied, originalUnitPrice: input.originalUnitPrice,
                        appliedHappyHourScheduleId: input.appliedHappyHourScheduleId, seatNumber: input.seatNumber
                    )
                    try orders.insert(line, orderId: orderId)
                    lines.append(line)
                }
            }
            try floor.update(
                number, status: table.activeOrderId == orderId ? table.status : .occupied, covers: table.coversCount,
                waiterName: table.assignedWaiterName, waiterId: try floor.waiterId(of: number), activeOrderId: orderId,
                openedAt: table.openedAtUtc ?? Date()
            )
        }
        guard let table = try floorRepository.table(number), let order = try activeOrder(on: table) else {
            throw SQLiteError(code: -1, message: "Commande de la table \(number) introuvable après écriture")
        }
        return order
    }

    public func setDestination(orderId: UUID, destination: OrderDestination) async throws {
        try requireAuth()
        let orders = orderRepository
        try db.transaction {
            guard let status = try orders.status(of: orderId) else { throw APIError.notFound("Commande introuvable.") }
            guard status.isModifiable else { throw APIError.localOrderClosed }
            try requireDestinationUnlocked(orderId: orderId, destination)
            _ = try orders.setDestination(orderId: orderId, destination)
        }
    }

    /// Les taux de TVA d'un reçu dépendent de la destination : elle ne change plus tant qu'un reçu actif existe.
    func requireDestinationUnlocked(orderId: UUID, _ destination: OrderDestination) throws {
        guard let order = try orderRepository.order(id: orderId), order.destination != destination else { return }
        guard try !fiscalRepository.hasActiveReceipt(orderId: orderId) else { throw APIError.localOrderLockedByReceipt }
    }
}
