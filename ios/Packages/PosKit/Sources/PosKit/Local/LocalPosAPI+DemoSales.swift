import Foundation

extension LocalPosAPI {
    private typealias DemoSale = (table: String, covers: Int, waiter: String, items: [(String, Int)], method: PaymentMethod, tip: Int)
    private enum DemoCase { case plain, discount, comp, cancelled }

    /// Articles ajoutés à la carte de démonstration (prix et coût en centimes), créés comme depuis l'écran de gestion.
    private static let demoProducts: [(name: String, category: String, price: Int, tax: Decimal, station: String, cost: Int)] = [
        ("Soupe à l'oignon gratinée", "CAT_STARTERS", 850, 10, "HOT_KITCHEN", 210),
        ("Burrata et tomates anciennes", "CAT_STARTERS", 1200, 10, "COLD", 410),
        ("Foie gras maison", "CAT_STARTERS", 1650, 10, "COLD", 620),
        ("Escargots de Bourgogne x6", "CAT_STARTERS", 950, 10, "HOT_KITCHEN", 320),
        ("Magret de canard au miel", "CAT_MAINS", 2200, 10, "GRILL", 740),
        ("Pavé de saumon grillé", "CAT_MAINS", 1950, 10, "GRILL", 680),
        ("Risotto aux champignons", "CAT_MAINS", 1700, 10, "HOT_KITCHEN", 390),
        ("Fish and chips", "CAT_MAINS", 1600, 10, "HOT_KITCHEN", 450),
        ("Blanquette de veau", "CAT_MAINS", 2050, 10, "HOT_KITCHEN", 690),
        ("Pizza Reine", "CAT_PIZZAS", 1350, 10, "HOT_KITCHEN", 310),
        ("Pizza Calzone", "CAT_PIZZAS", 1450, 10, "HOT_KITCHEN", 330),
        ("Pizza Diavola", "CAT_PIZZAS", 1400, 10, "HOT_KITCHEN", 320),
        ("Crème brûlée", "CAT_DESSERTS", 700, 10, "DESSERT", 150),
        ("Moelleux au chocolat", "CAT_DESSERTS", 800, 10, "DESSERT", 200),
        ("Tarte Tatin", "CAT_DESSERTS", 750, 10, "DESSERT", 180),
        ("Coupe de glaces 3 boules", "CAT_DESSERTS", 650, 10, "DESSERT", 140),
        ("Assiette de fromages", "CAT_DESSERTS", 900, 10, "COLD", 340),
        ("Coca-Cola 33cl", "CAT_DRINKS", 400, 10, "BAR", 80),
        ("Jus d'orange pressé", "CAT_DRINKS", 500, 10, "BAR", 130),
        ("Eau plate 1L", "CAT_DRINKS", 500, 10, "BAR", 70),
        ("Expresso", "CAT_DRINKS", 220, 10, "BAR", 35),
        ("Thé ou infusion", "CAT_DRINKS", 350, 10, "BAR", 40),
        ("Kir royal", "CAT_DRINKS", 900, 20, "BAR", 260),
        ("Bouteille Chablis 75cl", "CAT_DRINKS", 3200, 20, "BAR", 1150),
    ]

    /// Les quatre premiers paniers sont rejoués aujourd'hui ; l'historique les parcourt tous.
    private static let demoSales: [DemoSale] = [
        ("T1", 2, "Sophie", [("Burger Gourmet Rossini", 2), ("Bière Artisanale IPA 33cl", 2), ("Eau Pétillante 50cl", 3), ("Moelleux au chocolat", 1)], .creditCard, 300),
        ("T2", 4, "Sophie", [("Pizza Margherita AOP", 2), ("Pizza 4 Fromages", 2), ("Tiramisu Maison", 3), ("Coca-Cola 33cl", 4)], .creditCard, 500),
        ("T3", 3, "Alexandre", [("Entrecôte 300g", 2), ("Salade César Poulet", 1), ("Verre Bordeaux AOP 12cl", 3), ("Crème brûlée", 2), ("Expresso", 3)], .cash, 0),
        ("T4", 2, "Alexandre", [("Tartare de Saumon", 2), ("Café Gourmand", 2), ("Eau plate 1L", 1)], .mealVoucher, 0),
        ("T5", 6, "Sophie", [("Foie gras maison", 3), ("Magret de canard au miel", 4), ("Blanquette de veau", 2), ("Bouteille Chablis 75cl", 2), ("Assiette de fromages", 2)], .creditCard, 800),
        ("T6", 4, "Alexandre", [("Pizza Reine", 2), ("Pizza Calzone", 1), ("Pizza Diavola", 1), ("Jus d'orange pressé", 2), ("Coupe de glaces 3 boules", 3)], .cash, 0),
        ("T7", 2, "Sophie", [("Burrata et tomates anciennes", 1), ("Risotto aux champignons", 2), ("Kir royal", 2), ("Thé ou infusion", 2)], .creditCard, 200),
        ("T8", 4, "Alexandre", [("Soupe à l'oignon gratinée", 2), ("Fish and chips", 2), ("Pavé de saumon grillé", 2), ("Tarte Tatin", 4)], .mealVoucher, 0),
        ("T1", 2, "Sophie", [("Escargots de Bourgogne x6", 2), ("Pavé de saumon grillé", 2), ("Verre Bordeaux AOP 12cl", 2), ("Expresso", 2)], .creditCard, 250),
        ("T2", 3, "Alexandre", [("Burger Gourmet Rossini", 1), ("Fish and chips", 2), ("Coca-Cola 33cl", 3), ("Crème brûlée", 3)], .cash, 0),
    ]

    /// Deux semaines d'activité (remises, offerts, annulations, une clôture Z par jour) puis quelques ventes du jour.
    /// Démonstration seulement (`-UITestDemoSales`) : passe par l'API publique, donc chaque vente est un vrai reçu fiscal chaîné.
    /// Ouvre une session responsable (PIN 1234 de la base de démonstration).
    public func seedDemoSales() async throws {
        let manager = try await login(pin: "1234")
        guard let managerId = manager.operatorId else { return }
        // Jamais de reçus antidatés derrière des reçus existants.
        if try db.query("SELECT 1 AS x FROM FiscalReceipts LIMIT 1").isEmpty {
            try await seedDemoProducts()
            try await seedDemoHistory(managerId: managerId, managerName: manager.operatorName ?? "")
        }
        for sale in Self.demoSales.prefix(4) { try await ring(sale, .plain, managerId: managerId) }
    }

    /// Tests UI (`-UITestDemoSales`), après `seedDemoSales` : règle « annulations » active et quatre ventes du jour annulées
    /// (l'alerte est levée à la quatrième), puis la vente d'un article sans coût ni fiche (bandeau « coût manquant »).
    public func seedDemoIncidents() async throws {
        let manager = try await login(pin: "1234")
        guard let managerId = manager.operatorId else { return }
        _ = try await setAlertRule(type: AlertRuleType.voidsCount, threshold: 3, enabled: true)
        for sale in Self.demoSales.prefix(4) { try await ring(sale, .cancelled, managerId: managerId) }
        _ = try await createProduct(ProductDraft(name: "Plat du jour", categoryId: "CAT_MAINS", price: Money(cents: 1500), stationId: "HOT_KITCHEN"))
        try await ring(("T1", 1, "Sophie", [("Plat du jour", 1)], .cash, 0), .plain, managerId: managerId)
    }

    private func seedDemoProducts() async throws {
        let families = try await categories()
        for (order, p) in Self.demoProducts.enumerated() {
            try await createProduct(ProductDraft(
                name: p.name, categoryId: p.category, price: Money(cents: p.price), taxRatePercent: p.tax, stationId: p.station,
                colorHex: families.first { $0.id == p.category }?.colorHex ?? "#3B82F6", displayOrder: 10 + order, cost: Money(cents: p.cost)))
        }
    }

    private func seedDemoHistory(managerId: UUID, managerName: String) async throws {
        let realClock = clock
        defer { clock = realClock }
        let today = calendar.startOfDay(for: realClock())
        for daysAgo in stride(from: 14, through: 1, by: -1) {
            guard let day = calendar.date(byAdding: .day, value: -daysAgo, to: today) else { continue }
            let isBusy = [6, 7].contains(calendar.component(.weekday, from: day)) // vendredi et samedi
            for index in 0 ..< (isBusy ? 9 : 5 + daysAgo % 3) {
                let moment = day.addingTimeInterval(TimeInterval(12 * 3600 + index * 70 * 60)) // de midi à 21 h 20
                clock = { moment }
                let kind: DemoCase = switch (daysAgo % 4, index) {
                case (1, 1): .discount
                case (2, 2): .comp
                case (3, 0): .cancelled
                default: .plain
                }
                try await ring(Self.demoSales[(daysAgo + index) % Self.demoSales.count], kind, managerId: managerId)
            }
            let closing = day.addingTimeInterval(23 * 3600)
            clock = { closing }
            _ = try await zClosure(terminalId: Self.standaloneTerminalId, managerId: managerId, managerName: managerName)
        }
    }

    private func ring(_ sale: DemoSale, _ kind: DemoCase, managerId: UUID) async throws {
        let catalog = try await products()
        let items = sale.items.compactMap { name, quantity in
            catalog.first { $0.name == name }.map {
                OrderItemInput(
                    productId: $0.id, productName: $0.name, quantity: quantity, unitPrice: $0.price, taxRatePercent: $0.taxRatePercent,
                    preparationStationId: $0.preparationStationId, modifiers: [], course: .direct, modifiersPriceExtra: .zero,
                    taxRateTakeawayPercent: $0.taxRateTakeawayPercent, isHappyHourApplied: false, originalUnitPrice: nil, appliedHappyHourScheduleId: nil)
            }
        }
        guard !items.isEmpty else { return }
        try await openTable(number: sale.table, covers: sale.covers, operatorId: managerId, waiterName: sale.waiter)
        _ = try await addItems(table: sale.table, items: items)
        guard let opened = try await activeOrder(table: sale.table) else { return }
        if kind == .discount {
            try await applyDiscount(orderId: opened.orderId, type: .percentage, value: 10, reason: "Client fidèle", operatorId: managerId)
        } else if kind == .comp, let line = opened.lines.last {
            try await compItem(orderId: opened.orderId, lineId: line.lineId, reason: "Attente en cuisine", operatorId: managerId)
        }
        guard let order = try await activeOrder(table: sale.table), let total = order.totalTtcAmount else { return }
        let paid = total + Money(cents: sale.tip) // le règlement couvre la note et le pourboire
        let tender = TenderInput(method: sale.method, amount: paid, tendered: paid, changeGiven: .zero)
        let result = try await pay(PaymentRequest(
            orderId: order.orderId, tableNumber: sale.table, operatorId: managerId, terminalId: Self.standaloneTerminalId, tenders: [tender],
            requestReceiptPrint: false, tipAmount: Money(cents: sale.tip)))
        if kind == .cancelled, let number = result.receiptNumber, let receipt = try fiscalRepository.receipt(identifier: number) {
            _ = try await voidReceipt(receiptId: receipt.id, restock: true)
        }
    }
}
