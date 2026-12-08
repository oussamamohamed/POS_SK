import Foundation

/// Backend en mémoire qui reproduit le comportement de `RestaurantPos.Api` (données d'amorçage
/// comprises). Utilisé par les tests unitaires, les tests UI (`-UITestMode`) et les aperçus SwiftUI :
/// les tests sont ainsi déterministes et ne dépendent ni du réseau ni d'une base de données.
public actor InMemoryPosAPI: PosAPI {

    // MARK: État

    struct StaffRecord { var member: StaffMember; var pin: String }
    struct OrderRecord {
        var order: ActiveOrder
        var tipCents = 0
        var paidCents = 0
        /// TTC fiscal déjà couvert par les reçus de la commande (hors pourboire), pour borner le reçu suivant.
        var fiscalTtcCents = 0
        /// TTC déjà couvert par ligne de commande (paiement par article).
        var coveredByItem: [UUID: Int] = [:]
    }

    private var staffRecords: [StaffRecord]
    private var categoriesStore: [MenuCategory]
    private var productsStore: [Product]
    private var tablesStore: [DiningTable]
    private(set) var orders: [UUID: OrderRecord] = [:]
    private var tickets: [KitchenTicket] = []
    /// Ligne de commande de chaque article de bon (`KitchenTicketItem.OrderItemId` du .NET, absent du modèle client).
    private var ticketItemLines: [UUID: UUID] = [:]
    /// Succès d'annulation / correction par clé d'idempotence (comme `OrderLineVoidRequests` côté .NET).
    private var appliedVoidKeys: [UUID: String] = [:]
    /// Clés reçues par `voidLine`, dans l'ordre (tests).
    public private(set) var voidLineKeys: [UUID?] = []
    /// Si vrai, le prochain `voidLine` applique son effet puis échoue comme une réponse perdue (délai dépassé).
    public var loseNextVoidLineResponse = false
    /// Succès d'encaissement par clé d'idempotence (comme `IdempotentRequests` côté .NET) : demande et réponse gardée.
    private var appliedPaymentKeys: [UUID: (request: String, result: Any)] = [:]
    /// Clés reçues par `pay` et `counterCheckout`, dans l'ordre (tests).
    public private(set) var payKeys: [UUID?] = []
    public private(set) var counterCheckoutKeys: [UUID?] = []
    /// Clés reçues par `addItems` et `voidReceipt`, dans l'ordre (tests).
    public private(set) var addItemsKeys: [UUID?] = []
    public private(set) var voidReceiptKeys: [UUID?] = []
    /// Si vrai, le prochain encaissement s'applique puis échoue comme une réponse perdue (délai dépassé).
    public var loseNextPaymentResponse = false
    /// Idem pour le prochain ajout de lignes ou la prochaine annulation de reçu (séparé : un encaissement envoie d'abord le brouillon).
    public var loseNextWriteResponse = false
    private var held: [HeldOrder] = []
    private var rooms: [HotelRoom]
    private var printersStore: [Printer]
    private var printJobsStore: [PrintJobInfo] = []
    private var layouts: [String: TouchGridLayout] = [:]
    private var schedules: [HappyHourSchedule]
    private var overrideUntil: Date?
    private var receipts: [(terminal: String, ttc: Int, ht: Int, vat: [String: Int], method: PaymentMethod)] = []
    private var closures: [FiscalReport] = []
    private var pickupCounter = 0
    private var receiptCounter = 0
    private var token: String?
    private var failedLogins = 0
    private var settingsStore = RestaurantSettings(receiptLanguage: "fr")
    /// Réservations avec leur téléphone en clair (masqué à la lecture pour un non-responsable).
    private var reservationsStore: [Reservation] = []
    private var ingredientsStore: [Ingredient] = []
    private var stockMovementsStore: [StockMovement] = []
    private var stockSettingsStore = StockSettings()
    private var serverBackupStore = ServerBackupStatus(configured: true, folder: "backups", overdue: true)
    private var modifierConsumptionStore: [UUID: [ModifierConsumptionItem]] = [:]
    private var cashSessionsStore: [CashSession] = []
    private var alertRulesStore = [AlertRule(type: AlertRuleType.cashVariance, threshold: 1000, enabled: false), AlertRule(type: AlertRuleType.voidsCount, threshold: 3, enabled: false),
                                   AlertRule(type: AlertRuleType.discountPercent, threshold: 30, enabled: false), AlertRule(type: AlertRuleType.compsTotal, threshold: 5000, enabled: false)]
    private var alertSettingsStore = AlertSettings()
    /// Démonstration : une alerte d'annulations à traiter (le serveur réel en crée au franchissement d'un seuil).
    private var alertsStore = [PilotAlert(ruleType: AlertRuleType.voidsCount, operatorName: "Sophie", terminalId: "T01", periodKey: "T01:0", detailJson: "{\"count\":4,\"totalCents\":6000}")]
    private var recipesStore: [UUID: [RecipeLine]] = [:]
    private var preparationRecipesStore: [UUID: [RecipeLine]] = [:]

    /// Journal des appels (utile pour vérifier dans les tests qu'un endpoint a bien été sollicité).
    public private(set) var calls: [String] = []
    /// Dernière requête de paiement reçue (tests).
    public private(set) var lastPaymentRequest: PaymentRequest?
    /// Latence artificielle pour simuler le réseau dans les aperçus.
    public var latency: Duration = .zero
    /// Si défini, chaque appel échoue avec cette erreur (tests de résilience).
    public var failure: APIError?

    public init(seed: Bool = true) {
        let seeds = Seed.make()
        staffRecords = seeds.staff
        categoriesStore = seeds.categories
        productsStore = seeds.products
        tablesStore = seeds.tables
        rooms = seeds.rooms
        printersStore = seeds.printers
        schedules = seeds.schedules
        if !seed {
            productsStore = []
            categoriesStore = []
            alertsStore = []
        } else {
            reservationsStore = Self.demoReservations(now: Date())
            // Coûts de revient de démonstration (les autres articles restent « coût manquant »).
            for (index, ratio) in [0.25, 0.55, 0.30, 0.80].enumerated() where index < productsStore.count {
                productsStore[index].cost = Money(cents: Int(Double(productsStore[index].price.cents) / 1.1 * ratio))
            }
        }
    }

    /// Réservations de démonstration (tests UI, aperçus) autour de l'heure courante : une attendue avec téléphone,
    /// une en retard, une sans table et un client en liste d'attente.
    private static func demoReservations(now: Date) -> [Reservation] {
        // Toujours dans la journée locale en cours : près de minuit, « dans 1 h » ou « il y a 30 min » tomberait sur un autre jour
        // et ces réservations disparaîtraient de l'écran du jour (tests instables).
        let day = Calendar.current.startOfDay(for: now)
        func at(_ minutes: Double) -> Date { min(max(now.addingTimeInterval(minutes * 60), day.addingTimeInterval(60)), day.addingTimeInterval(86_400 - 60)) }
        return [
            Reservation(guestName: "Martin", covers: 2, startsAtUtc: at(60), tableNumber: "T1", note: "Anniversaire", phone: "+33 6 12 34 56 78"),
            Reservation(guestName: "Petit", covers: 4, startsAtUtc: at(-30), tableNumber: "T2", isLate: true),
            Reservation(guestName: "Durand", covers: 3, startsAtUtc: at(120)),
            Reservation(guestName: "Leroy", covers: 2, startsAtUtc: at(-20), isWaitlist: true, quoteMinutes: 10)
        ]
    }

    public func setFailure(_ error: APIError?) { failure = error }
    public func setLatency(_ value: Duration) { latency = value }
    public func setLoseNextVoidLineResponse(_ value: Bool) { loseNextVoidLineResponse = value }
    public func setLoseNextPaymentResponse(_ value: Bool) { loseNextPaymentResponse = value }
    public func setLoseNextWriteResponse(_ value: Bool) { loseNextWriteResponse = value }
    public func forceHappyHour(minutes: Int) { overrideUntil = Date().addingTimeInterval(TimeInterval(minutes * 60)) }

    private func step(_ name: String) async throws {
        calls.append(name)
        if latency > .zero { try? await Task.sleep(for: latency) }
        if let failure { throw failure }
    }

    public func setToken(_ token: String?) { self.token = token }
    public func setDeviceToken(_ token: String?) { calls.append("setDeviceToken") }

    // MARK: Auth

    public func login(pin: String) async throws -> LoginResponse {
        try await step("login")
        guard let record = staffRecords.first(where: { $0.pin == pin && $0.member.isActive }) else {
            failedLogins += 1
            return LoginResponse(success: false, operatorId: nil, operatorName: nil, role: nil, token: nil, errorMessage: "Code PIN ou identifiants incorrects")
        }
        failedLogins = 0
        token = "mock-\(record.member.id)"
        return LoginResponse(success: true, operatorId: record.member.id, operatorName: record.member.name, role: record.member.role, token: token)
    }

    public func pair(code: String) async throws -> PairResponse {
        try await step("pair")
        guard code.trimmingCharacters(in: .whitespaces).uppercased() == "TESTCODE" else {
            throw APIError.server(status: 400, message: "Code invalide ou expiré")
        }
        let demo = DeviceCredentials.demo
        return PairResponse(deviceId: demo.deviceId, token: demo.token, terminalId: demo.terminalId, name: demo.name, role: demo.role, serverName: demo.serverName)
    }

    private func requireAuth() throws { if token == nil { throw APIError.unauthorized } }

    private func currentRole() -> UserRole? {
        guard let token, let id = UUID(uuidString: token.replacingOccurrences(of: "mock-", with: "")) else { return nil }
        return staffRecords.first { $0.member.id == id && $0.member.isActive }?.member.role
    }

    private func requireManager() throws {
        try requireAuth()
        guard currentRole()?.isManager == true else { throw APIError.forbidden("Action réservée à un responsable.") }
    }

    private func supervisor(pin: String) -> StaffRecord? {
        staffRecords.first { $0.pin == pin && $0.member.role.isManager && $0.member.isActive }
    }

    // MARK: Catalogue

    public func categories() async throws -> [MenuCategory] { try await step("categories"); return categoriesStore.filter { $0.isActive != false } }
    public func products() async throws -> [Product] {
        try await step("products")
        let isManager = currentRole()?.isManager == true
        return productsStore.filter { $0.isActive != false }.map { product in
            var p = product
            if !isManager { p.cost = nil }
            return p
        }
    }

    public func createCategory(name: String, colorHex: String, displayOrder: Int) async throws {
        try await step("createCategory"); try requireManager()
        categoriesStore.append(MenuCategory(id: "CAT_\(UUID().uuidString.prefix(8))", name: name, iconName: "utensils", colorHex: colorHex, displayOrder: displayOrder))
    }

    public func updateCategory(id: String, name: String, colorHex: String, displayOrder: Int, preparationStationId: String?) async throws {
        try await step("updateCategory"); try requireManager()
        guard let i = categoriesStore.firstIndex(where: { $0.id == id }) else { throw APIError.notFound(nil) }
        categoriesStore[i].name = name
        categoriesStore[i].colorHex = colorHex
        if let preparationStationId { categoriesStore[i].preparationStationId = preparationStationId.isEmpty ? nil : preparationStationId }
    }

    public func createProduct(_ d: ProductDraft) async throws {
        try await step("createProduct"); try requireManager()
        guard d.cost.map({ $0 >= .zero }) ?? true else { throw APIError.server(status: 400, message: "Le coût de revient d'un article ne peut pas être négatif.") }
        productsStore.append(Product(name: d.name, categoryId: d.categoryId, description: d.description, price: d.price, taxRatePercent: d.taxRatePercent, colorHex: d.colorHex, displayOrder: d.displayOrder, isQuickKey: d.isQuickKey, preparationStationId: d.stationId, cost: d.cost))
    }

    public func updateProduct(id: UUID, _ d: ProductDraft) async throws {
        try await step("updateProduct"); try requireManager()
        guard let i = productsStore.firstIndex(where: { $0.id == id }) else { throw APIError.notFound(nil) }
        productsStore[i].name = d.name
        productsStore[i].categoryId = d.categoryId
        productsStore[i].price = d.price
        productsStore[i].taxRatePercent = d.taxRatePercent
        productsStore[i].isQuickKey = d.isQuickKey
        productsStore[i].preparationStationId = d.stationId
        productsStore[i].colorHex = d.colorHex
        guard d.cost.map({ $0 >= .zero }) ?? true else { throw APIError.server(status: 400, message: "Le coût de revient d'un article ne peut pas être négatif.") }
        if let cost = d.cost { productsStore[i].cost = cost } else if d.hadCost { productsStore[i].cost = nil }
    }

    public func archiveProduct(id: UUID) async throws {
        try await step("archiveProduct"); try requireManager()
        guard let i = productsStore.firstIndex(where: { $0.id == id }) else { throw APIError.notFound(nil) }
        productsStore[i].isActive = false
    }

    public func setAvailability(productId: UUID, isAvailable: Bool) async throws {
        try await step("setAvailability"); try requireAuth()
        guard let i = productsStore.firstIndex(where: { $0.id == productId }) else { throw APIError.notFound(nil) }
        productsStore[i].isAvailable = isAvailable
    }

    public func setAllergens(productId: UUID, declared: Bool, mask: Int, overridden: Bool) async throws {
        try await step("setAllergens"); try requireManager()
        guard Allergens.isValid(mask: mask) else { throw APIError.server(status: 400, message: "Liste d'allergènes invalide.") }
        guard let i = productsStore.firstIndex(where: { $0.id == productId }) else { throw APIError.notFound(nil) }
        productsStore[i].allergensDeclared = declared
        productsStore[i].allergenMask = declared ? mask : 0
        productsStore[i].allergensOverridden = overridden
    }

    // MARK: Stock : ingrédients et fiches techniques

    public func ingredients() async throws -> [Ingredient] {
        try await step("ingredients"); try requireManager()
        return ingredientsStore.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }.map { i in
            var copy = i
            copy.stockMilli = i.isPreparation ? nil : stockLevel(i.id)
            return copy
        }
    }

    public func createIngredient(_ draft: IngredientDraft) async throws -> Ingredient {
        try await step("createIngredient"); try requireManager()
        let name = try RecipeRules.validate(draft, otherNames: ingredientsStore.map(\.name))
        var ingredient = Ingredient(name: name)
        apply(draft, name: name, to: &ingredient)
        ingredientsStore.append(ingredient)
        return ingredient
    }

    public func updateIngredient(id: UUID, _ draft: IngredientDraft) async throws -> Ingredient {
        try await step("updateIngredient"); try requireManager()
        guard let i = ingredientsStore.firstIndex(where: { $0.id == id }) else { throw APIError.notFound(nil) }
        let name = try RecipeRules.validate(draft, otherNames: ingredientsStore.filter { $0.id != id }.map(\.name))
        if ingredientsStore[i].unit != draft.unit, isUsed(id) { throw RecipeError.inUse(products: []) }
        apply(draft, name: name, to: &ingredientsStore[i])
        return ingredientsStore[i]
    }

    public func deleteIngredient(id: UUID) async throws {
        try await step("deleteIngredient"); try requireManager()
        guard ingredientsStore.contains(where: { $0.id == id }) else { throw APIError.notFound(nil) }
        if stockMovementsStore.contains(where: { $0.ingredientId == id }) { throw RecipeError.hasMovements }
        if isUsed(id) {
            let products = recipesStore.filter { $0.value.contains { $0.ingredientId == id } }.compactMap { owner, _ in productsStore.first { $0.id == owner }?.name }
            let preps = preparationRecipesStore.filter { $0.value.contains { $0.ingredientId == id } }.compactMap { owner, _ in ingredientsStore.first { $0.id == owner }?.name }
            throw RecipeError.inUse(products: (products + preps).sorted())
        }
        ingredientsStore.removeAll { $0.id == id }
        preparationRecipesStore[id] = nil
    }

    public func recipe(productId: UUID) async throws -> Recipe {
        try await step("recipe"); try requireManager()
        guard productsStore.contains(where: { $0.id == productId }) else { throw APIError.notFound(nil) }
        return try recipeResult(recipesStore[productId] ?? [])
    }

    public func setRecipe(productId: UUID, lines: [RecipeLine]) async throws -> Recipe {
        try await step("setRecipe"); try requireManager()
        guard let p = productsStore.firstIndex(where: { $0.id == productId }) else { throw APIError.notFound(nil) }
        try RecipeRules.checkLines(lines)
        let result = try recipeResult(lines)
        recipesStore[productId] = lines.isEmpty ? nil : lines
        if !lines.isEmpty, !productsStore[p].allergensOverridden {
            productsStore[p].allergenMask = result.allergenMask
            productsStore[p].allergensDeclared = true
        }
        return result
    }

    public func preparationRecipe(id: UUID) async throws -> [RecipeLine] {
        try await step("preparationRecipe"); try requireManager()
        guard ingredientsStore.contains(where: { $0.id == id && $0.isPreparation }) else { throw APIError.notFound(nil) }
        return preparationRecipesStore[id] ?? []
    }

    public func setPreparationRecipe(id: UUID, lines: [RecipeLine]) async throws -> Ingredient {
        try await step("setPreparationRecipe"); try requireManager()
        guard let i = ingredientsStore.firstIndex(where: { $0.id == id && $0.isPreparation }) else { throw APIError.notFound(nil) }
        try RecipeRules.checkLines(lines)
        var preps = preparationRecipesStore
        preps[id] = lines
        ingredientsStore[i].unitCostMilliCents = try RecipeCostCalculator.preparationUnitCost(id, ingredients: ingredientMap(), preparationLines: preps)
        preparationRecipesStore[id] = lines
        return ingredientsStore[i]
    }

    private func ingredientMap() -> [UUID: Ingredient] { Dictionary(uniqueKeysWithValues: ingredientsStore.map { ($0.id, $0) }) }

    private func isUsed(_ ingredient: UUID) -> Bool {
        recipesStore.values.contains { $0.contains { $0.ingredientId == ingredient } } || preparationRecipesStore.values.contains { $0.contains { $0.ingredientId == ingredient } }
    }

    private func recipeResult(_ lines: [RecipeLine]) throws -> Recipe {
        let cost = try RecipeCostCalculator.compute(lines: lines, ingredients: ingredientMap(), preparationLines: preparationRecipesStore)
        return Recipe(lines: lines, costCents: cost.cents, allergenMask: cost.allergenMask)
    }

    private func apply(_ d: IngredientDraft, name: String, to i: inout Ingredient) {
        i.name = name
        i.unit = d.unit
        i.isPreparation = d.isPreparation
        i.yieldMilli = d.isPreparation ? d.yieldMilli : nil
        i.unitCostMilliCents = d.unitCostMilliCents
        i.allergenMask = d.allergenMask
        i.lowStockMilli = d.lowStockMilli
        i.isActive = d.isActive
    }

    // MARK: Stock : mouvements et alertes

    private func stockLevel(_ id: UUID) -> Int64 { stockMovementsStore.filter { $0.ingredientId == id }.reduce(0) { $0 + $1.quantityMilli } }

    private func trackedIngredient(_ id: UUID) throws -> Int {
        guard let i = ingredientsStore.firstIndex(where: { $0.id == id }) else { throw APIError.notFound(nil) }
        if ingredientsStore[i].isPreparation { throw RecipeError.ingredientInvalid }
        return i
    }

    public func receiveStock(ingredientId: UUID, quantityMilli: Int64, unitCostMilliCents: Int64, note: String?) async throws -> StockMovement {
        try await step("receiveStock"); try requireManager()
        guard quantityMilli > 0, unitCostMilliCents >= 0 else { throw RecipeError.ingredientInvalid }
        let i = try trackedIngredient(ingredientId)
        let stock = stockLevel(ingredientId)
        if stock > 0 {
            let sum = U128.zero.adding(UInt64(stock), times: UInt64(max(ingredientsStore[i].unitCostMilliCents, 0))).adding(UInt64(quantityMilli), times: UInt64(unitCostMilliCents))
            ingredientsStore[i].unitCostMilliCents = Int64((try? sum.divided(by: UInt64(stock + quantityMilli))) ?? 0)
        } else {
            ingredientsStore[i].unitCostMilliCents = unitCostMilliCents
        }
        let movement = StockMovement(ingredientId: ingredientId, kind: StockMovementKind.receipt, quantityMilli: quantityMilli, unitCostMilliCents: unitCostMilliCents, note: note)
        stockMovementsStore.append(movement)
        return movement
    }

    public func countStock(ingredientId: UUID, countedMilli: Int64, note: String?) async throws -> CountResult {
        try await step("countStock"); try requireManager()
        guard countedMilli >= 0 else { throw RecipeError.ingredientInvalid }
        let i = try trackedIngredient(ingredientId)
        let variance = countedMilli - stockLevel(ingredientId)
        let cost = ingredientsStore[i].unitCostMilliCents
        if variance != 0 {
            stockMovementsStore.append(StockMovement(ingredientId: ingredientId, kind: StockMovementKind.count, quantityMilli: variance, unitCostMilliCents: cost, note: note))
        }
        return CountResult(varianceMilli: variance, valueCents: LocalStockRepository.valueCents(quantityMilli: variance, unitCostMilliCents: cost))
    }

    public func recordStockLoss(ingredientId: UUID, quantityMilli: Int64, note: String?) async throws -> StockMovement {
        try await step("recordStockLoss"); try requireManager()
        guard quantityMilli > 0 else { throw RecipeError.ingredientInvalid }
        let i = try trackedIngredient(ingredientId)
        let movement = StockMovement(ingredientId: ingredientId, kind: StockMovementKind.loss, quantityMilli: -quantityMilli, unitCostMilliCents: ingredientsStore[i].unitCostMilliCents, note: note)
        stockMovementsStore.append(movement)
        return movement
    }

    public func stockMovements(ingredientId: UUID?, from: Date?, to: Date?) async throws -> [StockMovement] {
        try await step("stockMovements"); try requireManager()
        return stockMovementsStore.filter { (ingredientId == nil || $0.ingredientId == ingredientId) && (from == nil || $0.createdAtUtc >= from!) && (to == nil || $0.createdAtUtc <= to!) }
            .sorted { $0.createdAtUtc > $1.createdAtUtc }
    }

    public func modifierConsumption(optionId: UUID) async throws -> [ModifierConsumptionItem] {
        try await step("modifierConsumption"); try requireManager()
        return modifierConsumptionStore[optionId] ?? []
    }

    public func setModifierConsumption(optionId: UUID, items: [ModifierConsumptionItem]) async throws -> [ModifierConsumptionItem] {
        try await step("setModifierConsumption"); try requireManager()
        guard productsStore.contains(where: { $0.modifierGroups.contains { $0.options.contains { $0.id == optionId } } }) else { throw APIError.notFound(nil) }
        let raw = Set(ingredientsStore.filter { !$0.isPreparation }.map(\.id))
        guard items.allSatisfy({ $0.deltaQuantityMilli != 0 && raw.contains($0.ingredientId) }), Set(items.map(\.ingredientId)).count == items.count else { throw RecipeError.ingredientInvalid }
        modifierConsumptionStore[optionId] = items
        return items
    }

    public func stockAlerts() async throws -> StockAlerts {
        try await step("stockAlerts"); try requireManager()
        let low = ingredientsStore.filter { !$0.isPreparation && $0.isActive }.compactMap { i -> LowStockAlert? in
            guard let threshold = i.lowStockMilli, stockLevel(i.id) <= threshold else { return nil }
            return LowStockAlert(ingredientId: i.id, name: i.name, unit: i.unit, stockMilli: stockLevel(i.id), lowStockMilli: threshold)
        }
        return StockAlerts(lowStock: low)
    }

    public func stockSettings() async throws -> StockSettings {
        try await step("stockSettings"); try requireManager()
        return stockSettingsStore
    }

    public func serverBackupStatus() async throws -> ServerBackupStatus {
        try await step("serverBackupStatus"); try requireManager()
        return serverBackupStore
    }

    public func runServerBackup() async throws -> ServerBackupResult {
        try await step("runServerBackup"); try requireManager()
        let result = ServerBackupResult(fileName: "pos-backup-demo-\(serverBackupStore.copies + 1).posbak", sizeBytes: 561_208)
        serverBackupStore.lastSuccessUtc = Date()
        serverBackupStore.lastFileName = result.fileName
        serverBackupStore.lastSizeBytes = result.sizeBytes
        serverBackupStore.copies = min(serverBackupStore.copies + 1, 14)
        serverBackupStore.overdue = false
        return result
    }

    public func saveStockSettings(_ settings: StockSettings) async throws -> StockSettings {
        try await step("saveStockSettings"); try requireManager()
        stockSettingsStore = settings
        return settings
    }

    // MARK: Tendances et résumé

    public func insights(tzOffsetMinutes: Int) async throws -> Insights {
        try await step("insights"); try requireManager()
        // Démonstration : le ticket moyen baisse de 20 % par rapport à mercredi dernier à la même heure.
        return Insights(cards: [InsightCard(metric: "avgTicket", currentCents: 3_120, referenceCents: 3_900, deltaPercent: InsightsMath.deltaPercent(current: 3_120, reference: 3_900))])
    }

    public func dailySummary(terminalId: String, tzOffsetMinutes: Int) async throws -> DailySummary? {
        try await step("dailySummary"); try requireManager()
        return DailySummary(terminalId: "T01", closureSequence: 12, closedAtUtc: Date(), totalSalesTtcCents: 64_500, totalSalesHtCents: 58_636, receiptCount: 30, covers: 52, averageTicketCents: 2_150,
                            paymentTotalsCents: ["Cash": 34_500, "CreditCard": 30_000], tipsByServer: [TipSummary(serverName: "Sophie", tipsCents: 2_500)],
                            cash: DailySummaryCash(floatCents: 5_000, countedCents: 39_400, varianceCents: -100), openAlerts: alertsStore.filter(\.isOpen))
    }

    // MARK: Caisse et alertes

    private func expectedCash(_ s: CashSession) -> Int { CashMath.expected(openingFloat: s.openingFloatCents, cashTenders: [], movements: s.movements) }

    public func openCashSession(openingFloatCents: Int) async throws -> CashSession {
        try await step("openCashSession"); try requireAuth()
        guard openingFloatCents >= 0 else { throw CashError.invalid }
        guard !cashSessionsStore.contains(where: { $0.count == nil }) else { throw CashError.sessionAlreadyOpen }
        let session = CashSession(terminalId: "T01", openedByOperatorId: UUID(), openingFloatCents: openingFloatCents, expectedCents: openingFloatCents)
        cashSessionsStore.append(session)
        return session
    }

    public func currentCashSession() async throws -> CashSession? {
        try await step("currentCashSession"); try requireAuth()
        return cashSessionsStore.first { $0.count == nil }
    }

    public func addCashMovement(sessionId: UUID, kind: String, amountCents: Int, reason: String) async throws -> CashMovement {
        try await step("addCashMovement"); try requireAuth()
        guard let i = cashSessionsStore.firstIndex(where: { $0.id == sessionId }) else { throw APIError.notFound(nil) }
        let text = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard amountCents > 0, kind == "in" || kind == "out", (3...200).contains(text.utf16.count) else { throw CashError.movementInvalid }
        guard cashSessionsStore[i].count == nil else { throw CashError.sessionClosed }
        let movement = CashMovement(kind: kind, amountCents: amountCents, reason: text, operatorId: cashSessionsStore[i].openedByOperatorId)
        cashSessionsStore[i].movements.append(movement)
        cashSessionsStore[i].expectedCents = expectedCash(cashSessionsStore[i])
        return movement
    }

    public func countCash(sessionId: UUID, countedCents: Int, denominations: [CashDenomination], varianceNote: String?) async throws -> CashCountResult {
        try await step("countCash"); try requireAuth()
        guard let i = cashSessionsStore.firstIndex(where: { $0.id == sessionId }) else { throw APIError.notFound(nil) }
        if let existing = cashSessionsStore[i].count { return CashCountResult(expectedCents: existing.expectedCents, countedCents: existing.countedCents, varianceCents: existing.varianceCents) }
        guard countedCents >= 0 else { throw CashError.invalid }
        let expected = expectedCash(cashSessionsStore[i])
        let variance = CashMath.variance(counted: countedCents, expected: expected)
        let note = varianceNote?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let rule = alertRulesStore.first { $0.type == AlertRuleType.cashVariance }
        if let rule, rule.enabled, alertSettingsStore.cashVarianceNoteRequired, abs(variance) > rule.threshold, note == nil { throw CashError.varianceNoteRequired }
        cashSessionsStore[i].count = CashCount(expectedCents: expected, countedCents: countedCents, varianceCents: variance, varianceNote: note)
        cashSessionsStore[i].expectedCents = expected
        var created = false
        if let rule, rule.enabled, abs(variance) > rule.threshold {
            alertsStore.insert(PilotAlert(ruleType: AlertRuleType.cashVariance, terminalId: "T01", periodKey: "T01:0", detailJson: "{\"varianceCents\":\(variance)}"), at: 0)
            created = true
        }
        return CashCountResult(expectedCents: expected, countedCents: countedCents, varianceCents: variance, alertCreated: created)
    }

    public func cashSessions(from: Date?, to: Date?) async throws -> [CashSession] {
        try await step("cashSessions"); try requireManager()
        return cashSessionsStore.reversed()
    }

    public func alerts(state: String?) async throws -> [PilotAlert] {
        try await step("alerts"); try requireManager()
        return alertsStore.filter { state == nil || $0.state == state }
    }

    public func resolveAlert(id: UUID, note: String) async throws -> PilotAlert {
        try await step("resolveAlert"); try requireManager()
        guard let i = alertsStore.firstIndex(where: { $0.id == id }) else { throw APIError.notFound(nil) }
        let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if alertsStore[i].isOpen {
            guard !text.isEmpty else { throw CashError.noteRequired }
            alertsStore[i].state = "resolved"
            alertsStore[i].resolvedAtUtc = Date()
            alertsStore[i].resolutionNote = text
        }
        return alertsStore[i]
    }

    public func alertRules() async throws -> [AlertRule] {
        try await step("alertRules"); try requireManager()
        return alertRulesStore
    }

    public func setAlertRule(type: String, threshold: Int, enabled: Bool) async throws -> AlertRule {
        try await step("setAlertRule"); try requireManager()
        guard let i = alertRulesStore.firstIndex(where: { $0.type == type }) else { throw APIError.notFound(nil) }
        guard threshold >= 0 else { throw CashError.ruleInvalid }
        alertRulesStore[i].threshold = threshold
        alertRulesStore[i].enabled = enabled
        return alertRulesStore[i]
    }

    public func alertSettings() async throws -> AlertSettings {
        try await step("alertSettings"); try requireManager()
        return alertSettingsStore
    }

    public func saveAlertSettings(_ settings: AlertSettings) async throws -> AlertSettings {
        try await step("saveAlertSettings"); try requireManager()
        guard (1...100).contains(settings.trendThresholdPercent) else { throw CashError.ruleInvalid }
        alertSettingsStore = settings
        return settings
    }

    // MARK: Analyse du menu et réservations

    /// Données de démonstration déterministes : les premiers articles avec des quantités décroissantes (pas de lignes de commande fines en mémoire).
    public func menuAnalysis(from: Date, to: Date, categoryId: String?) async throws -> MenuAnalysisReport {
        try await step("menuAnalysis"); try requireManager()
        // Tous les plats de la démonstration, dont celui sans coût (« Eau Pétillante ») : l'analyse montre le cas « coût manquant ».
        let quantities = [24, 18, 9, 4, 2, 1, 3, 3, 2, 2, 1]
        let sales = zip(productsStore.filter { $0.isActive != false && (categoryId == nil || $0.categoryId == categoryId) }, quantities).map { product, quantity -> MenuSale in
            let htCents = Decimal(product.price.cents) / (1 + product.taxRatePercent / 100) * Decimal(quantity)
            return MenuSale(productId: product.id, name: product.name, categoryName: categoriesStore.first { $0.id == product.categoryId }?.name,
                            quantity: quantity, revenueHtCents: htCents,
                            unitCostCents: recipesStore[product.id].flatMap { try? recipeResult($0).costCents }.map(Int.init) ?? product.cost?.cents)
        }
        return MenuAnalysisCalculator.report(from: from, to: to, sales: sales)
    }

    private func visible(_ r: Reservation, now: Date = Date()) -> Reservation {
        var copy = r
        if currentRole()?.isManager != true { copy.phone = nil }
        copy.isLate = ReservationRules.isLate(status: r.status, isWaitlist: r.isWaitlist, startsAt: r.startsAtUtc, now: now)
        return copy
    }

    private func reservationIndex(_ id: UUID) throws -> Int {
        guard let i = reservationsStore.firstIndex(where: { $0.id == id }) else { throw ReservationError.notFound.apiError }
        return i
    }

    private func checkTable(_ d: ReservationDraft, ignoring id: UUID?) throws {
        guard let number = d.tableNumber else { return }
        guard let table = tablesStore.first(where: { $0.tableNumber == number }) else { throw ReservationError.unknownTable.apiError }
        guard d.covers <= table.capacity else { throw ReservationError.tableCapacity.apiError }
        let clash = reservationsStore.contains {
            $0.tableNumber == number && !$0.isWaitlist && $0.id != id && ($0.status == .booked || $0.status == .seated)
                && ReservationRules.overlaps(start: d.startsAt, minutes: d.durationMinutes, otherStart: $0.startsAtUtc, otherMinutes: $0.durationMinutes)
        }
        if clash { throw ReservationError.tableConflict.apiError }
    }

    public func reservations(from: Date, to: Date) async throws -> [Reservation] {
        try await step("reservations"); try requireAuth()
        return reservationsStore.filter { $0.startsAtUtc >= from && $0.startsAtUtc <= to }
            .sorted { ($0.startsAtUtc, $0.createdAtUtc) < ($1.startsAtUtc, $1.createdAtUtc) }
            .map { visible($0) }
    }

    public func createReservation(_ draft: ReservationDraft) async throws -> Reservation {
        try await step("createReservation"); try requireAuth()
        let d: ReservationDraft
        do { d = try ReservationRules.validate(draft); try checkTable(d, ignoring: nil) } catch let e as ReservationError { throw e.apiError }
        let r = Reservation(guestName: d.guestName, covers: d.covers, startsAtUtc: d.startsAt, durationMinutes: d.durationMinutes, tableNumber: d.tableNumber, note: d.note, phone: d.phone, isWaitlist: d.isWaitlist, quoteMinutes: d.quoteMinutes)
        reservationsStore.append(r)
        return visible(r)
    }

    public func updateReservation(id: UUID, _ draft: ReservationDraft) async throws -> Reservation {
        try await step("updateReservation"); try requireAuth()
        let i = try reservationIndex(id)
        guard reservationsStore[i].status == .booked else { throw ReservationError.invalidState.apiError }
        let d: ReservationDraft
        do { d = try ReservationRules.validate(draft); try checkTable(d, ignoring: id) } catch let e as ReservationError { throw e.apiError }
        let keepPhone = currentRole()?.isManager != true
        reservationsStore[i].guestName = d.guestName
        reservationsStore[i].covers = d.covers
        reservationsStore[i].startsAtUtc = d.startsAt
        reservationsStore[i].durationMinutes = d.durationMinutes
        reservationsStore[i].tableNumber = d.tableNumber
        reservationsStore[i].note = d.note
        if !keepPhone { reservationsStore[i].phone = d.phone; reservationsStore[i].hasPhone = d.phone != nil }
        reservationsStore[i].isWaitlist = d.isWaitlist
        reservationsStore[i].quoteMinutes = d.quoteMinutes
        return visible(reservationsStore[i])
    }

    public func seatReservation(id: UUID, tableNumber: String?, operatorId: UUID?, waiterName: String?) async throws -> Reservation {
        try await step("seatReservation"); try requireAuth()
        let i = try reservationIndex(id)
        let r = reservationsStore[i]
        guard r.status == .booked else { throw ReservationError.invalidState.apiError }
        let requested = tableNumber?.trimmingCharacters(in: .whitespaces)
        guard let target = (requested?.isEmpty == false ? requested : r.tableNumber) else { throw ReservationError.tableRequired.apiError }
        guard let t = tableIndex(target) else { throw ReservationError.unknownTable.apiError }
        guard r.covers <= tablesStore[t].capacity else { throw ReservationError.tableCapacity.apiError }
        guard tablesStore[t].status == .free, tablesStore[t].activeOrderId == nil else { throw ReservationError.tableOccupied.apiError }
        tablesStore[t].coversCount = r.covers
        tablesStore[t].assignedWaiterName = waiterName
        tablesStore[t].status = .occupied
        tablesStore[t].openedAtUtc = Date()
        reservationsStore[i].tableNumber = target
        reservationsStore[i].status = .seated
        return visible(reservationsStore[i])
    }

    public func setReservationStatus(id: UUID, status: ReservationStatus) async throws -> Reservation {
        try await step("setReservationStatus"); try requireAuth()
        let i = try reservationIndex(id)
        guard ReservationRules.transitionAllowed(from: reservationsStore[i].status, to: status) else { throw ReservationError.invalidState.apiError }
        reservationsStore[i].status = status
        return visible(reservationsStore[i])
    }

    // MARK: Grille

    private func layoutKey(_ category: String, _ page: Int) -> String { "\(category)#\(page)" }

    private func pagesCount(_ category: String) -> Int {
        max(1, (layouts.values.filter { $0.categoryId == category }.map(\.pageIndex).max() ?? 0) + 1)
    }

    private func withTotals(_ layout: TouchGridLayout) -> TouchGridLayout {
        var l = layout
        l.totalPages = pagesCount(layout.categoryId)
        l.slots = l.slots.map { slot in
            var s = slot
            s.gridLayoutId = l.id
            s.slotIndex = slot.rowIndex * l.columnsCount + slot.columnIndex
            if let pid = slot.productId, let p = productsStore.first(where: { $0.id == pid }) {
                s.product = ProductSummary(id: p.id, name: p.name, price: p.price, preparationStationId: p.preparationStationId, colorHex: p.colorHex)
            } else {
                s.product = nil
            }
            return s
        }
        return l
    }

    public func gridLayout(categoryId: String, page: Int) async throws -> TouchGridLayout {
        try await step("gridLayout")
        if let layout = layouts[layoutKey(categoryId, page)] { return withTotals(layout) }
        guard page == 0 else { throw APIError.notFound("Aucune grille") }
        // Comme le serveur : génération automatique d'une grille 4×4 à la première lecture.
        let products = categoryId == "ALL" ? productsStore.filter { $0.isActive != false } : productsStore.filter { $0.categoryId == categoryId && $0.isActive != false }
        let slots = (0..<16).map { i in
            GridSlot(productId: products[safe: i]?.id, rowIndex: i / 4, columnIndex: i % 4)
        }
        let layout = TouchGridLayout(categoryId: categoryId, name: categoryId, slots: slots)
        layouts[layoutKey(categoryId, 0)] = layout
        return withTotals(layout)
    }

    public func saveGridLayout(_ request: UpdateGridLayoutRequest) async throws -> TouchGridLayout {
        try await step("saveGridLayout"); try requireManager()
        let key = layoutKey(request.categoryId, request.pageIndex)
        var layout = layouts[key] ?? TouchGridLayout(categoryId: request.categoryId, pageIndex: request.pageIndex)
        layout.columnsCount = request.columnsCount
        layout.rowsCount = request.rowsCount
        layout.version = (layout.version ?? 0) + 1
        layout.slots = request.slots.map { GridSlot(productId: $0.productId, rowIndex: $0.rowIndex, columnIndex: $0.columnIndex, customLabel: $0.customLabel, customColorHex: $0.customColorHex) }
        layouts[key] = layout
        return withTotals(layout)
    }

    public func swapGridSlots(layoutId: UUID, from: GridPosition, to: GridPosition) async throws -> TouchGridLayout {
        try await step("swapGridSlots"); try requireManager()
        guard let key = layouts.first(where: { $0.value.id == layoutId })?.key, var layout = layouts[key] else { throw APIError.notFound("Grille introuvable") }
        let a = layout.slots.firstIndex { $0.rowIndex == from.row && $0.columnIndex == from.column }
        let b = layout.slots.firstIndex { $0.rowIndex == to.row && $0.columnIndex == to.column }
        switch (a, b) {
        case let (a?, b?):
            (layout.slots[a].rowIndex, layout.slots[b].rowIndex) = (layout.slots[b].rowIndex, layout.slots[a].rowIndex)
            (layout.slots[a].columnIndex, layout.slots[b].columnIndex) = (layout.slots[b].columnIndex, layout.slots[a].columnIndex)
        case let (a?, nil):
            layout.slots[a].rowIndex = to.row
            layout.slots[a].columnIndex = to.column
        default:
            break
        }
        layout.version = (layout.version ?? 0) + 1
        layouts[key] = layout
        return withTotals(layout)
    }

    public func updateGridDimensions(categoryId: String, columns: Int, rows: Int, applyToAll: Bool) async throws -> [TouchGridLayout] {
        try await step("updateGridDimensions"); try requireManager()
        var updated: [TouchGridLayout] = []
        for (key, var layout) in layouts where applyToAll || layout.categoryId == categoryId {
            layout.columnsCount = columns
            layout.rowsCount = rows
            layout.slots.removeAll { $0.rowIndex >= rows || $0.columnIndex >= columns }
            layouts[key] = layout
            updated.append(withTotals(layout))
        }
        return updated
    }

    // MARK: Salle & commandes

    private func tableIndex(_ number: String) -> Int? { tablesStore.firstIndex { $0.tableNumber == number } }

    private func refreshTableTotals() {
        for i in tablesStore.indices {
            if let id = tablesStore[i].activeOrderId, let record = orders[id] {
                tablesStore[i].activeOrderTotalTtc = totals(of: record.order).totalTtc
            } else {
                tablesStore[i].activeOrderTotalTtc = .zero
            }
        }
    }

    private func totals(of order: ActiveOrder) -> OrderTotals {
        OrderMath.totals(lines: order.lines.map(CartLine.init(serverLine:)), destination: order.destination, discount: order.globalDiscount)
    }

    public func tables() async throws -> [DiningTable] {
        try await step("tables")
        refreshTableTotals()
        return tablesStore
    }

    public func createTable(number: String, capacity: Int) async throws {
        try await step("createTable"); try requireAuth()
        guard tableIndex(number) == nil else { throw APIError.server(status: 400, message: "Table existante") }
        tablesStore.append(DiningTable(tableNumber: number, capacity: capacity))
    }

    public func openTable(number: String, covers: Int, operatorId: UUID?, waiterName: String?) async throws {
        try await step("openTable"); try requireAuth()
        guard let i = tableIndex(number) else { throw APIError.notFound(nil) }
        tablesStore[i].coversCount = covers
        tablesStore[i].assignedWaiterName = waiterName
        tablesStore[i].status = .occupied
        tablesStore[i].openedAtUtc = tablesStore[i].openedAtUtc ?? Date()
        if let id = tablesStore[i].activeOrderId { orders[id]?.order.coversCount = covers }
    }

    public func activeOrder(table: String) async throws -> ActiveOrder? {
        try await step("activeOrder"); try requireAuth()
        guard let i = tableIndex(table), let id = tablesStore[i].activeOrderId else { return nil }
        return decorated(orders[id]?.order)
    }

    private func decorated(_ order: ActiveOrder?) -> ActiveOrder? {
        guard var order else { return nil }
        let total = totals(of: order).totalTtc
        order.totalTtcAmount = total
        // Même reste dû que le .NET (`PaymentSettlementRules.DueCents`) : TTC + pourboire − réglé.
        let record = orders[order.orderId]
        let paid = record?.paidCents ?? 0
        order.amountPaidTtc = Money(cents: paid)
        order.amountDueTtc = Money(cents: max(0, total.cents + (record?.tipCents ?? 0) - paid))
        let nets = FiscalReceiptMath.netByLine(order: order)
        for index in order.lines.indices {
            let lineId = order.lines[index].lineId
            order.lines[index].netAmount = Money(cents: nets[lineId] ?? 0)
            order.lines[index].paidAmount = Money(cents: record?.coveredByItem[lineId] ?? 0)
        }
        return order
    }

    private func ensureOrder(table: String) -> UUID {
        if tableIndex(table) == nil {
            tablesStore.append(DiningTable(tableNumber: table, capacity: table == DiningTable.counterNumber ? 1 : 2))
        }
        let i = tableIndex(table)!
        if let id = tablesStore[i].activeOrderId, orders[id] != nil { return id }
        let order = ActiveOrder(tableNumber: table, waiterName: tablesStore[i].assignedWaiterName, coversCount: tablesStore[i].coversCount, destination: .takeaway)
        orders[order.orderId] = OrderRecord(order: order)
        tablesStore[i].activeOrderId = order.orderId
        tablesStore[i].status = .occupied
        tablesStore[i].openedAtUtc = tablesStore[i].openedAtUtc ?? Date()
        return order.orderId
    }

    public func addItems(table: String, items: [OrderItemInput], idempotencyKey: UUID?) async throws -> ActiveOrder {
        addItemsKeys.append(idempotencyKey) // avant `step` : une clé envoyée compte même si l'appel échoue
        try await step("addItems"); try requireAuth()
        let fingerprint = "items|\(table)|\(items)"
        if let replay = try replayedPayment(idempotencyKey, fingerprint, as: ActiveOrder.self) { return replay }
        if items.contains(where: { input in productsStore.first { $0.id == input.productId }?.isOutOfStock == true }) {
            throw APIError.server(status: 409, message: "Produit en rupture : il ne peut pas être ajouté à la commande.")
        }
        let id = ensureOrder(table: table)
        var order = orders[id]!.order
        for input in items {
            if let j = order.lines.firstIndex(where: { !$0.isDispatched && $0.productId == input.productId && $0.course == input.course && $0.unitPrice == input.unitPrice && $0.isHappyHourApplied == input.isHappyHourApplied && $0.modifiersPriceExtra == input.modifiersPriceExtra && $0.modifiersSummary == input.modifiers && $0.seatNumber == input.seatNumber }) {
                order.lines[j].quantity += input.quantity
            } else {
                order.lines.append(OrderLine(productId: input.productId, productName: input.productName, quantity: input.quantity, unitPrice: input.unitPrice, taxRatePercent: input.taxRatePercent, preparationStationId: input.preparationStationId, modifiersSummary: input.modifiers, course: input.course, discountAmount: .zero, modifiersPriceExtra: input.modifiersPriceExtra, taxRateTakeawayPercent: input.taxRateTakeawayPercent, isHappyHourApplied: input.isHappyHourApplied, originalUnitPrice: input.originalUnitPrice, appliedHappyHourScheduleId: input.appliedHappyHourScheduleId, seatNumber: input.seatNumber))
            }
        }
        orders[id]!.order = order
        let result = decorated(order)!
        try rememberPayment(idempotencyKey, fingerprint, result, isPayment: false)
        return result
    }

    public func dispatch(table: String) async throws {
        try await step("dispatch"); try requireAuth()
        guard let i = tableIndex(table), let id = tablesStore[i].activeOrderId, var record = orders[id] else { throw APIError.notFound(nil) }
        let pending = record.order.lines.filter { !$0.isDispatched }
        let prefix = record.order.destination == .takeaway ? "[À EMPORTER] " : ""
        for (station, lines) in Dictionary(grouping: pending, by: { $0.preparationStationId ?? "HOT_KITCHEN" }) {
            let items = lines.map {
                KitchenTicketItem(productName: $0.productName, quantity: $0.quantity, modifiersSummary: $0.modifiersSummary.isEmpty ? nil : $0.modifiersSummary.joined(separator: ", "))
            }
            for (item, line) in zip(items, lines) { ticketItemLines[item.id] = line.lineId }
            tickets.append(KitchenTicket(orderId: id, tableNumber: prefix + table, serverName: record.order.waiterName, coversCount: record.order.coversCount, stationId: station, items: items))
        }
        for j in record.order.lines.indices { record.order.lines[j].isDispatched = true }
        orders[id] = record
    }

    public func fireSuite(table: String) async throws {
        try await step("fireSuite"); try requireAuth()
        guard let i = tableIndex(table), let id = tablesStore[i].activeOrderId, let record = orders[id] else { return }
        let suite = record.order.lines.filter { $0.course == .suite }
        tickets.append(KitchenTicket(orderId: id, tableNumber: table, stationId: "HOT_KITCHEN", items: suite.map { KitchenTicketItem(productName: "[RÉCLAME SUITE] \($0.productName)", quantity: $0.quantity) }))
    }

    public func transfer(from: String, to: String, merge: Bool) async throws -> OperationResult {
        try await step(merge ? "merge" : "transfer"); try requireAuth()
        guard let s = tableIndex(from), let sourceId = tablesStore[s].activeOrderId, let t = tableIndex(to) else {
            return OperationResult(success: false, message: "Échec du transfert de table.")
        }
        if let targetId = tablesStore[t].activeOrderId, var target = orders[targetId] {
            target.order.lines += orders[sourceId]!.order.lines
            orders[targetId] = target
            orders[sourceId] = nil
        } else {
            orders[sourceId]!.order.tableNumber = to
            tablesStore[t].activeOrderId = sourceId
            tablesStore[t].status = .occupied
            tablesStore[t].coversCount = tablesStore[s].coversCount
            tablesStore[t].openedAtUtc = tablesStore[s].openedAtUtc
        }
        tablesStore[s].activeOrderId = nil
        tablesStore[s].status = .free
        tablesStore[s].coversCount = 0
        tablesStore[s].openedAtUtc = nil
        return OperationResult(success: true, message: merge ? "Tables \(from) et \(to) fusionnées" : "Commande transférée de \(from) vers \(to)")
    }

    public func setDestination(orderId: UUID, destination: OrderDestination) async throws {
        try await step("setDestination")
        orders[orderId]?.order.destination = destination
    }

    public func applyDiscount(orderId: UUID, type: DiscountType, value: Decimal, reason: String, operatorId: UUID?) async throws {
        try await step("applyDiscount"); try requireManager()
        // Même règle que le serveur et `LocalPosAPI` : au-delà de 2 décimales, refus.
        var cents = value * 100, wholeCents = Decimal()
        NSDecimalRound(&wholeCents, &cents, 0, .plain)
        guard cents == wholeCents else { throw APIError.server(status: 400, message: "La valeur de la remise est limitée à 2 décimales.") }
        guard orders[orderId] != nil else { throw APIError.server(status: 400, message: "Opération de remise échouée.") }
        orders[orderId]!.order.globalDiscountType = type
        orders[orderId]!.order.globalDiscountValue = value
        orders[orderId]!.order.globalDiscountReason = reason
    }

    public func removeDiscount(orderId: UUID) async throws {
        try await step("removeDiscount"); try requireManager()
        orders[orderId]?.order.globalDiscountType = nil
        orders[orderId]?.order.globalDiscountValue = 0
        orders[orderId]?.order.globalDiscountReason = nil
    }

    public func compItem(orderId: UUID, lineId: UUID, reason: String, operatorId: UUID?) async throws {
        try await step("compItem"); try requireManager()
        guard let j = orders[orderId]?.order.lines.firstIndex(where: { $0.lineId == lineId }) else { throw APIError.server(status: 400, message: "Opération de gratuité échouée.") }
        orders[orderId]!.order.lines[j].isComp = true
    }

    public func discountItem(orderId: UUID, lineId: UUID, type: DiscountType, value: Decimal, reason: String, operatorId: UUID?) async throws {
        try await step("discountItem"); try requireManager()
        let failed = APIError.server(status: 400, message: "Opération de remise échouée.")
        guard type == .percentage || type == .fixedAmount, value >= 0, type == .fixedAmount || value <= 100,
              value == 0 || !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let j = orders[orderId]?.order.lines.firstIndex(where: { $0.lineId == lineId }),
              orders[orderId]!.order.lines[j].isComp == false else { throw failed }
        // Pourcentage et montant s'excluent : poser l'un efface l'autre.
        orders[orderId]!.order.lines[j].discountPercent = type == .percentage ? value : 0
        orders[orderId]!.order.lines[j].discountAmount = type == .fixedAmount ? Money(euros: value) : .zero
    }

    public func setLineSeat(orderId: UUID, lineId: UUID, seatNumber: Int?) async throws {
        try await step("setLineSeat"); try requireAuth()
        guard let j = orders[orderId]?.order.lines.firstIndex(where: { $0.lineId == lineId }) else { throw APIError.notFound("Ligne introuvable.") }
        guard seatNumber.map({ (1...99).contains($0) }) ?? true else { throw APIError.server(status: 400, message: "Numéro de siège invalide.") }
        guard !orders[orderId]!.order.lines[j].isDispatched else { throw APIError.lineAlreadySent }
        orders[orderId]!.order.lines[j].seatNumber = seatNumber
    }

    /// Même règles que `OrderLineVoidService` (.NET) : correction d'une ligne non envoyée (tout opérateur), sinon annulation (manager/admin, motif).
    public func voidLine(orderId: UUID, lineId: UUID, quantity: Int, reason: String?, operatorId: UUID?, idempotencyKey: UUID?) async throws {
        voidLineKeys.append(idempotencyKey) // avant `step` : une clé envoyée compte même si l'appel échoue
        try await step("voidLine"); try requireAuth()
        let request = "\(orderId)|\(lineId)|\(quantity)|\((reason ?? "").trimmingCharacters(in: .whitespacesAndNewlines))"
        if let idempotencyKey, let applied = appliedVoidKeys[idempotencyKey] {
            guard applied == request else { throw APIError.server(status: 409, message: "Cette demande a déjà été envoyée avec d'autres informations : recommencez l'opération.") }
            return
        }
        // Mêmes messages et même ordre de contrôles que `LocalPosAPI.voidLine` et le .NET (textes FR du serveur).
        guard let record = orders[orderId], let j = record.order.lines.firstIndex(where: { $0.lineId == lineId }) else { throw APIError.notFound("Commande introuvable.") }
        // Soldée (pas de suivi des statuts ici) : non modifiable, comme une commande réglée côté serveur.
        if record.paidCents > 0, record.paidCents >= totals(of: record.order).totalTtc.cents + record.tipCents {
            throw APIError.server(status: 409, message: "Cette commande n'est plus modifiable.")
        }
        if record.paidCents > 0 || record.fiscalTtcCents > 0 {
            throw APIError.server(status: 409, message: "Cette commande a déjà des reçus : annulez-les avant de modifier ses lignes.")
        }
        let line = record.order.lines[j]
        guard quantity >= 1, quantity <= line.quantity else { throw APIError.server(status: 400, message: "La quantité à retirer doit être comprise entre 1 et celle de la ligne.") }
        if line.isDispatched {
            guard currentRole()?.isManager == true else { throw APIError.forbidden("Autorisation insuffisante : code PIN superviseur ou gérant requis.") }
            let trimmed = (reason ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw APIError.server(status: 400, message: "Le motif est obligatoire pour annuler une ligne envoyée en cuisine.") }
            guard trimmed.utf16.count <= OrderLineVoidRules.maxReasonLength else { throw APIError.server(status: 400, message: OrderLineVoidRules.reasonTooLongMessage) }
            // Article de bon de CETTE ligne (pas le premier du même nom : un plat renvoyé sur un second bon est une autre ligne).
            func isTarget(_ item: KitchenTicketItem) -> Bool { ticketItemLines[item.id] == lineId && item.status != .cancelled }
            if let t = tickets.firstIndex(where: { $0.items.contains(where: isTarget) }), let i = tickets[t].items.firstIndex(where: isTarget) {
                tickets[t].items[i].cancelledQuantity = min(tickets[t].items[i].quantity, tickets[t].items[i].cancelledQuantity + quantity)
                if tickets[t].items[i].cancelledQuantity >= tickets[t].items[i].quantity { tickets[t].items[i].status = .cancelled }
            }
        }
        if quantity == line.quantity { orders[orderId]!.order.lines.remove(at: j) } else { orders[orderId]!.order.lines[j].quantity -= quantity }
        if let idempotencyKey { appliedVoidKeys[idempotencyKey] = request }
        if loseNextVoidLineResponse {
            loseNextVoidLineResponse = false
            throw APIError.transport("The request timed out.")
        }
    }

    // MARK: Encaissement

    /// Même règle que le mode autonome et le .NET : `FiscalReceiptMath.amounts` (plus fort reste par taux, pourboire exclu du reçu).
    private func record(receiptFor record: OrderRecord, terminal: String, paidCents: Int, method: PaymentMethod, lines: [LineSelection]? = nil) throws -> (number: String, ttcCents: Int) {
        let amounts: FiscalReceiptAmounts
        if let lines {
            do {
                amounts = try FiscalReceiptMath.amounts(order: record.order, totalPaidCents: paidCents, tipCents: record.tipCents, priorFiscalTtcCents: record.fiscalTtcCents,
                                                        coveredByItem: record.coveredByItem, selection: lines)
            } catch let error as LineSelectionError { throw error.apiError }
        } else {
            amounts = FiscalReceiptMath.amounts(
                order: record.order, totalPaidCents: paidCents, tipCents: record.tipCents, priorFiscalTtcCents: record.fiscalTtcCents, coveredByItem: record.coveredByItem
            )
        }
        receiptCounter += 1
        let vat = (try? JSONSerialization.jsonObject(with: Data(amounts.taxBreakdownJson.utf8)) as? [String: Int]) ?? [:]
        receipts.append((terminal, amounts.ttcCents, amounts.htCents, vat, method))
        return ("\(terminal)-\(String(format: "%06d", receiptCounter))", amounts.ttcCents)
    }

    private func settle(orderId: UUID, terminal: String, tenders: [(PaymentMethod, Int, Int)], lines: [LineSelection]? = nil) throws -> (receipt: String, paid: Int, change: Int, remaining: Int) {
        guard var record = orders[orderId] else { throw APIError.server(status: 400, message: "Commande introuvable pour ce règlement.") }
        let due = totals(of: record.order).totalTtc.cents + record.tipCents
        let paid = tenders.reduce(0) { $0 + $1.1 }
        let tendered = tenders.reduce(0) { $0 + $1.2 }
        let remainingBefore = max(0, due - record.paidCents)
        let change = max(0, tendered - remainingBefore)
        let remaining = max(0, due - (record.paidCents + paid))
        let receipt = try self.record(receiptFor: record, terminal: terminal, paidCents: paid, method: tenders.first?.0 ?? .cash, lines: lines)
        if let lines, let quote = try? FiscalReceiptMath.quote(order: record.order, selection: lines, coveredByItem: record.coveredByItem) {
            for (item, cents) in quote.amountByItem { record.coveredByItem[item, default: 0] += cents }
        }
        record.paidCents += paid
        record.fiscalTtcCents += receipt.ttcCents
        orders[orderId] = record
        if remaining == 0, let i = tablesStore.firstIndex(where: { $0.activeOrderId == orderId }) {
            tablesStore[i].activeOrderId = nil
            tablesStore[i].status = .free
            tablesStore[i].coversCount = 0
            tablesStore[i].openedAtUtc = nil
            tablesStore[i].assignedWaiterName = nil
            for r in reservationsStore.indices where reservationsStore[r].tableNumber == tablesStore[i].tableNumber && reservationsStore[r].status == .seated {
                reservationsStore[r].status = .done
            }
        }
        return (receipt.number, paid, change, remaining)
    }

    /// Rejoue le succès gardé pour `key` (même demande), 409 si la clé porte une autre demande ; nil si la clé est nouvelle.
    private func replayedPayment<R>(_ key: UUID?, _ fingerprint: String, as type: R.Type) throws -> R? {
        guard let key, let applied = appliedPaymentKeys[key] else { return nil }
        guard applied.request == fingerprint, let result = applied.result as? R else {
            throw APIError.server(status: 409, message: "Cette demande a déjà été envoyée avec d'autres informations : recommencez l'opération.")
        }
        return result
    }

    private func rememberPayment(_ key: UUID?, _ fingerprint: String, _ result: Any, isPayment: Bool = true) throws {
        if let key { appliedPaymentKeys[key] = (fingerprint, result) }
        let lost = isPayment ? loseNextPaymentResponse : loseNextWriteResponse
        if lost {
            if isPayment { loseNextPaymentResponse = false } else { loseNextWriteResponse = false }
            throw APIError.transport("The request timed out.")
        }
    }

    public func pay(_ request: PaymentRequest, idempotencyKey: UUID?) async throws -> PaymentResult {
        payKeys.append(idempotencyKey) // avant `step` : une clé envoyée compte même si l'appel échoue
        try await step("pay"); try requireAuth()
        let fingerprint = "pay|\(request)"
        if let replay = try replayedPayment(idempotencyKey, fingerprint, as: PaymentResult.self) { return replay }
        lastPaymentRequest = request
        var id = request.orderId
        if id == nil || orders[id!] == nil, let i = tableIndex(request.tableNumber) { id = tablesStore[i].activeOrderId }
        guard let orderId = id else { throw APIError.server(status: 400, message: "Commande introuvable pour ce règlement.") }
        let tipBefore = orders[orderId]?.tipCents ?? 0
        orders[orderId]?.tipCents += request.tipAmount.cents
        let result: (receipt: String, paid: Int, change: Int, remaining: Int)
        do {
            result = try settle(orderId: orderId, terminal: request.terminalId, tenders: request.tenders.map { ($0.method, $0.amount.cents, $0.tendered.cents) }, lines: request.lines)
        } catch {
            orders[orderId]?.tipCents = tipBefore // refus : rien n'est écrit, pourboire compris
            throw error
        }
        let paid = PaymentResult(receiptNumber: result.receipt, totalPaid: Money(cents: result.paid), changeGiven: Money(cents: result.change), remainingBalance: Money(cents: result.remaining), fiscalSignature: String(repeating: "A", count: 64), printQueued: request.requestReceiptPrint && (result.remaining == 0 || request.lines != nil) && hasReceiptPrinter)
        try rememberPayment(idempotencyKey, fingerprint, paid)
        return paid
    }

    public func quoteLines(orderId: UUID, lines: [LineSelection]) async throws -> LinesQuote {
        try await step("quoteLines"); try requireAuth()
        guard let record = orders[orderId] else { throw APIError.server(status: 400, message: "Commande introuvable pour ce règlement.") }
        do {
            let quote = try FiscalReceiptMath.quote(order: record.order, selection: lines, coveredByItem: record.coveredByItem)
            return LinesQuote(
                amount: Money(cents: quote.totalCents), vatByRate: [:], mealVoucherEligibleAmount: .zero,
                lines: record.order.lines.compactMap { line in quote.amountByItem[line.lineId].map { LinesQuote.Line(orderItemId: line.lineId, amount: Money(cents: $0)) } }
            )
        } catch let error as LineSelectionError { throw error.apiError }
    }

    public func hotelRooms() async throws -> [HotelRoom] { try await step("hotelRooms"); return rooms }

    public func chargeRoom(_ request: RoomChargeRequest) async throws -> OperationResult {
        try await step("chargeRoom"); try requireAuth()
        guard let r = rooms.firstIndex(where: { $0.roomNumber == request.roomNumber }) else { return OperationResult(success: false, message: "Facturation chambre échouée.") }
        let total = request.amount + request.tipAmount
        guard total <= rooms[r].availableCredit else { return OperationResult(success: false, message: "Plafond de crédit chambre dépassé.") }
        rooms[r].currentBalance += total
        if let i = tableIndex(request.tableNumber) {
            if let id = tablesStore[i].activeOrderId { orders[id] = nil }
            tablesStore[i].activeOrderId = nil
            tablesStore[i].status = .free
            tablesStore[i].coversCount = 0
        }
        return OperationResult(success: true, message: "Facturation de \(total.formatted) enregistrée sur la chambre \(request.roomNumber) (\(request.guestName))")
    }

    // MARK: Comptoir

    public func openCounterOrder(terminalId: String, destination: OrderDestination) async throws -> ActiveOrder {
        try await step("openCounterOrder"); try requireAuth()
        let existed = tableIndex(DiningTable.counterNumber).flatMap { tablesStore[$0].activeOrderId } != nil
        let id = ensureOrder(table: DiningTable.counterNumber)
        if !existed { orders[id]!.order.destination = destination }
        return decorated(orders[id]!.order)!
    }

    public func holdOrder(orderId: UUID, terminalId: String, label: String) async throws {
        try await step("holdOrder"); try requireAuth()
        guard let record = orders[orderId], !record.order.lines.isEmpty else { throw APIError.server(status: 400, message: "Impossible de mettre en attente un panier vide.") }
        held.append(HeldOrder(terminalId: terminalId, orderId: orderId, customerLabel: label, destination: record.order.destination, itemCount: record.order.lines.reduce(0) { $0 + $1.quantity }, totalTtc: totals(of: record.order).totalTtc))
        if let i = tablesStore.firstIndex(where: { $0.activeOrderId == orderId }) {
            tablesStore[i].activeOrderId = nil
            tablesStore[i].status = .free
        }
    }

    public func heldOrders(terminalId: String) async throws -> [HeldOrder] {
        try await step("heldOrders"); try requireAuth()
        return held.filter { $0.terminalId == terminalId }
    }

    public func recallHeldOrder(holdId: UUID) async throws -> ActiveOrder {
        try await step("recallHeldOrder"); try requireAuth()
        guard let h = held.firstIndex(where: { $0.holdId == holdId }) else { throw APIError.notFound("Commande en attente introuvable ou déjà rappelée.") }
        let orderId = held[h].orderId
        held.remove(at: h)
        if tableIndex(DiningTable.counterNumber) == nil { tablesStore.append(DiningTable(tableNumber: DiningTable.counterNumber, capacity: 1)) }
        let i = tableIndex(DiningTable.counterNumber)!
        tablesStore[i].activeOrderId = orderId
        tablesStore[i].status = .occupied
        return decorated(orders[orderId]!.order)!
    }

    public func voidHeldOrder(holdId: UUID, supervisorPin: String, reason: String, terminalId: String) async throws {
        try await step("voidHeldOrder"); try requireAuth()
        guard supervisor(pin: supervisorPin) != nil else { throw APIError.forbidden("Autorisation insuffisante : code PIN superviseur ou gérant requis.") }
        guard let h = held.firstIndex(where: { $0.holdId == holdId }) else { throw APIError.notFound(nil) }
        orders[held[h].orderId] = nil
        held.remove(at: h)
    }

    public func counterCheckout(_ request: CounterCheckoutRequest, idempotencyKey: UUID?) async throws -> CounterCheckoutResult {
        counterCheckoutKeys.append(idempotencyKey)
        try await step("counterCheckout"); try requireAuth()
        let fingerprint = "counter|\(request)"
        if let replay = try replayedPayment(idempotencyKey, fingerprint, as: CounterCheckoutResult.self) { return replay }
        guard var record = orders[request.orderId], !record.order.lines.isEmpty else { throw APIError.server(status: 400, message: "Commande introuvable ou panier vide.") }
        pickupCounter += 1
        let pickup = String(format: "#A-%02d", pickupCounter)
        record.order.destination = request.destination
        record.tipCents = request.tipAmount.cents
        orders[request.orderId] = record
        var voucher: CreditVoucher?
        if let t = request.tenders.first(where: { $0.method == .mealVoucher }) {
            let due = totals(of: record.order).totalTtc + request.tipAmount
            let facial = t.facialValue ?? t.tendered
            if facial > due {
                switch request.mealVoucherPolicy {
                case .strictRejection: throw APIError.server(status: 400, message: "Titre-restaurant supérieur au montant dû : refusé.")
                case .customerCreditVoucher: voucher = CreditVoucher(voucherCode: "CR-TEST0001", amount: facial - due, expiresAtUtc: Date().addingTimeInterval(90 * 86400))
                case .capAtBalance: break
                }
            }
        }
        let result = try settle(orderId: request.orderId, terminal: request.terminalId, tenders: request.tenders.map { ($0.method, $0.amount.cents, $0.method == .mealVoucher ? $0.amount.cents : $0.tendered.cents) })
        let sale = CounterCheckoutResult(orderId: request.orderId, pickupNumber: pickup, totalPaid: Money(cents: result.paid), changeGiven: Money(cents: result.change), remainingBalance: Money(cents: result.remaining), receiptNumber: result.receipt, fiscalSignature: String(repeating: "B", count: 64), issuedCreditVoucher: voucher, openCashDrawer: request.tenders.contains { $0.method == .cash }, printQueued: request.requestFiscalReceiptPrint && result.remaining == 0 && hasReceiptPrinter)
        try rememberPayment(idempotencyKey, fingerprint, sale)
        return sale
    }

    // MARK: Cuisine

    public func kitchenTickets() async throws -> [KitchenTicket] {
        try await step("kitchenTickets")
        return tickets.filter { $0.status != .served }.sorted { ($0.dispatchedAtUtc ?? .distantPast) > ($1.dispatchedAtUtc ?? .distantPast) }
    }

    public func bumpTicket(id: UUID) async throws {
        try await step("bumpTicket"); try requireAuth()
        guard currentRole()?.canBumpKitchen == true else { throw APIError.forbidden("Réservé à la cuisine et aux responsables.") }
        guard let i = tickets.firstIndex(where: { $0.id == id }) else { throw APIError.notFound(nil) }
        tickets[i].status = TicketStatus(rawValue: min(tickets[i].status.rawValue + 1, TicketStatus.served.rawValue)) ?? .served
    }

    // MARK: Fiscal

    private func summary(terminal: String) -> FiscalReport {
        let lastSequenceReceipts = receipts.filter { $0.terminal == terminal }
        var vat: [String: Money] = [:]
        var pay: [String: Money] = [:]
        for r in lastSequenceReceipts {
            for (rate, cents) in r.vat { vat[rate, default: .zero] += Money(cents: cents) }
            pay["\(r.method)".prefix(1).uppercased() + "\(r.method)".dropFirst(), default: .zero] += Money(cents: r.ttc)
        }
        let ttc = lastSequenceReceipts.reduce(0) { $0 + $1.ttc }
        let ht = lastSequenceReceipts.reduce(0) { $0 + $1.ht }
        let perpetual = (closures.last?.perpetualGrandTotal ?? .zero) + Money(cents: ttc)
        return FiscalReport(terminalId: terminal, totalSalesTtc: Money(cents: ttc), totalSalesHt: Money(cents: ht), receiptCount: lastSequenceReceipts.count, vatBreakdown: vat, paymentTotals: pay, perpetualGrandTotal: perpetual, periodEndUtc: Date())
    }

    public func xReport(terminalId: String) async throws -> FiscalReport {
        try await step("xReport"); try requireManager()
        return summary(terminal: terminalId)
    }

    public func printXReport(terminalId: String) async throws -> Bool {
        try await step("printXReport"); try requireManager()
        return hasReceiptPrinter
    }

    private var closureDuplicates: [String: Int] = [:]
    private var receiptDuplicates: [String: Int] = [:]

    public func reprintLatestClosure(terminalId: String) async throws -> ReprintResult {
        try await step("reprintLatestClosure"); try requireManager()
        guard closures.contains(where: { $0.terminalId == terminalId }) else { throw APIError.notFound(nil) }
        let next = (closureDuplicates[terminalId] ?? 0) + 1
        closureDuplicates[terminalId] = next
        return ReprintResult(printQueued: hasReceiptPrinter, duplicateNumber: next)
    }

    public func reprintReceipt(receiptIdentifier: String) async throws -> ReprintResult {
        try await step("reprintReceipt"); try requireManager()
        let next = (receiptDuplicates[receiptIdentifier] ?? 0) + 1
        receiptDuplicates[receiptIdentifier] = next
        return ReprintResult(printQueued: hasReceiptPrinter, duplicateNumber: next)
    }

    public func latestClosure(terminalId: String) async throws -> FiscalReport? {
        try await step("latestClosure"); try requireManager()
        return closures.last { $0.terminalId == terminalId }
    }

    public func zClosure(terminalId: String, managerId: UUID, managerName: String) async throws -> FiscalReport {
        try await step("zClosure"); try requireManager()
        let open = tablesStore.compactMap { t -> String? in
            guard let id = t.activeOrderId, let record = orders[id], !record.order.lines.isEmpty else { return nil }
            let remaining = max(0, totals(of: record.order).totalTtc.cents + record.tipCents - record.paidCents)
            return "\(t.tableNumber) (\(String(format: "%d.%02d", remaining / 100, remaining % 100)))"
        }
        if !open.isEmpty {
            throw APIError.server(status: 409, message: "Clôture Z impossible : \(open.count) commande(s) en cours : \(open.joined(separator: ", "))")
        }
        var report = summary(terminal: terminalId)
        report.closureSequence = closures.filter { $0.terminalId == terminalId }.count + 1
        report.signatureHash = String(format: "%064X", report.totalSalesTtc.cents &* 2654435761 &+ (report.closureSequence ?? 0))
        report.closedAtUtc = Date()
        closures.append(report)
        receipts.removeAll { $0.terminal == terminalId }
        report.printQueued = hasReceiptPrinter
        return report
    }

    public func exportFec(from: Date, to: Date, siren: String, company: String?) async throws -> (fileName: String, data: Data) {
        try await step("exportFec"); try requireManager()
        let header = "JournalCode|JournalLib|EcritureNum|EcritureDate|CompteNum|CompteLib|Debit|Credit\n"
        return ("\(siren)FEC\(Int(to.timeIntervalSince1970)).txt", Data(header.utf8))
    }

    public func exportSalesCsv(from: Date, to: Date) async throws -> (fileName: String, data: Data) {
        try await step("exportSalesCsv"); try requireManager()
        return ("ventes.csv", Data("Date;Journal;Pièce;Compte;Libellé;Débit;Crédit\r\n".utf8))
    }

    public func dashboard(from: Date, to: Date) async throws -> FinancialDashboard {
        try await step("dashboard"); try requireManager()
        let ttc = receipts.reduce(0) { $0 + $1.ttc }
        let ht = receipts.reduce(0) { $0 + $1.ht }
        let count = max(1, receipts.count)
        return FinancialDashboard(kpis: .init(totalSalesTtc: Money(cents: ttc), totalSalesHt: Money(cents: ht), averageOrderTtc: Money(cents: ttc / count), averageCoverTtc: Money(cents: ttc / count), totalOrdersCount: receipts.count, totalCoversCount: receipts.count))
    }

    /// Journée (ou période) de démonstration déterministe : une courbe horaire ou quotidienne, la référence un peu plus basse jusqu'à maintenant.
    public func takings(from: Date, to: Date, tzOffsetMinutes: Int, compare: String?) async throws -> TakingsReport {
        try await step("takings"); try requireManager()
        let hourly = to.timeIntervalSince(from) <= 25 * 3600
        let todayHours = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 6400, 14200, 12800, 5200, 3900, 4800, 9600, 15800, 0, 0, 0, 0, 0]
        let weekHours = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 5900, 11400, 13900, 6100, 4200, 5600, 10400, 16800, 21600, 19800, 12100, 0, 0]
        let days = max(1, Int((to.timeIntervalSince(from) / 86_400).rounded(.up)))
        let series: [TakingsPoint]
        if hourly {
            series = (0..<24).map { TakingsPoint(label: "\($0)", current: Money(cents: todayHours[$0]), compare: Money(cents: weekHours[$0])) }
        } else {
            let calendar = Calendar(identifier: .gregorian)
            series = (0..<days).map { i in
                let day = calendar.date(byAdding: .day, value: i, to: from) ?? from
                let c = calendar.dateComponents([.month, .day], from: day)
                return TakingsPoint(label: String(format: "%02d-%02d", c.month ?? 0, c.day ?? 0), current: Money(cents: 60_000 + (i % 3) * 15_000), compare: Money(cents: 55_000 + (i % 4) * 12_000))
            }
        }
        let total = series.reduce(0) { $0 + $1.current.cents }
        let reference = series.reduce(0) { $0 + $1.compare.cents }
        let byNow = hourly ? weekHours[0...18].reduce(0, +) : reference
        let cardShare = total * 6 / 10
        return TakingsReport(
            fromUtc: from, toUtc: to, granularity: hourly ? "hour" : "day", compare: compare ?? (hourly ? "lastWeek" : "previous"),
            totalTtc: Money(cents: total), compareTotalTtc: Money(cents: reference), compareByNowTtc: Money(cents: byNow),
            covers: 40 * days, tablesTurned: 12 * days, spendPerCover: Money(cents: total / (40 * days)), series: series,
            paymentMethods: [.init(methodName: "Carte", totalAmount: Money(cents: cardShare), transactionsCount: 8, percentageOfTotal: 60), .init(methodName: "Espèces", totalAmount: Money(cents: total - cardShare), transactionsCount: 4, percentageOfTotal: 40)],
            staffPerformance: [.init(serverName: "Sophie", tablesServedCount: 7, totalSalesTtc: Money(cents: cardShare), averageTableTtc: Money(cents: cardShare / 7)), .init(serverName: "Marc", tablesServedCount: 5, totalSalesTtc: Money(cents: total - cardShare), averageTableTtc: Money(cents: (total - cardShare) / 5))],
            tipsTotalTtc: Money(cents: total / 25), tipsByServer: [.init(serverName: "Sophie", tipsTtc: Money(cents: total / 40)), .init(serverName: "Marc", tipsTtc: Money(cents: total / 100))],
            discountsTtc: Money(cents: total / 30), compsTtc: Money(cents: total / 50), voidsCount: 1, voidsTtc: Money(cents: 2_400),
            categories: [.init(name: "Plats", quantity: 30, salesTtc: Money(cents: total * 6 / 10), share: 0.6), .init(name: "Boissons", quantity: 50, salesTtc: Money(cents: total * 3 / 10), share: 0.3), .init(name: "Desserts", quantity: 12, salesTtc: Money(cents: total / 10), share: 0.1)],
            topProducts: [.init(productId: UUID(), productName: "Burger Gourmet Rossini", quantitySold: 18, totalSalesTtc: Money(cents: total / 3), percentageOfTotal: 33.3), .init(productId: UUID(), productName: "Pizza Margherita AOP", quantitySold: 12, totalSalesTtc: Money(cents: total / 5), percentageOfTotal: 20)],
            vat: [.init(ratePercent: 5.5, baseHt: Money(cents: total / 10), vat: Money(cents: total / 100)), .init(ratePercent: 10, baseHt: Money(cents: total * 7 / 10), vat: Money(cents: total / 14))])
    }

    /// Reçu annulable de la démonstration (identifiant stable pour que l'écran puisse le désigner) et dernier appel d'annulation.
    public static let voidableReceiptId = UUID(uuidString: "00000000-0000-0000-0000-000000000003")!
    public private(set) var voidCalls: [(receiptId: UUID, restock: Bool)] = []

    public func takingsReceipts(from: Date, to: Date) async throws -> [TakingsReceipt] {
        try await step("takingsReceipts"); try requireManager()
        let base = min(Date(), to)
        let voided = voidCalls.contains { $0.receiptId == Self.voidableReceiptId }
        var rows = [
            TakingsReceipt(id: Self.voidableReceiptId, receiptNumber: "T01-000003", atUtc: base.addingTimeInterval(-600), tableNumber: "T3", serverName: "Sophie", methods: ["Carte"], totalTtc: Money(cents: 4_650), isCancelled: voided),
            TakingsReceipt(receiptNumber: "T01-000002", atUtc: base.addingTimeInterval(-3_000), tableNumber: "T2", serverName: "Marc", methods: ["Espèces"], totalTtc: Money(cents: 2_400), isCancelled: true),
            TakingsReceipt(receiptNumber: "T01-000001", atUtc: base.addingTimeInterval(-3_100), tableNumber: "T2", serverName: "Marc", methods: ["Espèces"], totalTtc: Money(cents: -2_400), isCredit: true)
        ]
        if voided { rows.insert(TakingsReceipt(receiptNumber: "T01-000004", atUtc: base.addingTimeInterval(-60), tableNumber: "T3", serverName: "Sophie", methods: ["Carte"], totalTtc: Money(cents: -4_650), isCredit: true), at: 0) }
        return rows
    }

    public func voidReceipt(receiptId: UUID, restock: Bool, idempotencyKey: UUID?) async throws -> OperationResult {
        voidReceiptKeys.append(idempotencyKey) // avant `step` : une clé envoyée compte même si l'appel échoue
        try await step("voidReceipt"); try requireManager()
        let fingerprint = "voidReceipt|\(receiptId)|\(restock)"
        if let replay = try replayedPayment(idempotencyKey, fingerprint, as: OperationResult.self) { return replay }
        guard receiptId == Self.voidableReceiptId, !voidCalls.contains(where: { $0.receiptId == receiptId }) else { throw APIError.server(status: 400, message: "Annulation du reçu impossible.") }
        voidCalls.append((receiptId, restock))
        let result = OperationResult(success: true, message: "T01-000003")
        try rememberPayment(idempotencyKey, fingerprint, result, isPayment: false)
        return result
    }

    public func journalToday(tzOffsetMinutes: Int) async throws -> [JournalEntry] {
        try await step("journalToday"); try requireManager()
        let now = Date()
        return [
            JournalEntry(atUtc: now.addingTimeInterval(-300), eventType: "DUPLICATE_PRINTED", terminalId: "T01", operatorName: "Alexandre Dupont", payloadJson: "{\"receiptNumber\":\"T01-000003\",\"duplicateNumber\":1}"),
            JournalEntry(atUtc: now.addingTimeInterval(-3_000), eventType: "RECEIPT_VOIDED", terminalId: "T01", operatorName: "Alexandre Dupont", payloadJson: "{\"receiptNumber\":\"T01-000001\"}"),
            JournalEntry(atUtc: now.addingTimeInterval(-7_200), eventType: "LOGIN_SUCCEEDED", operatorName: "Alexandre Dupont")
        ]
    }

    public var mockVerificationResult: FiscalVerificationResult?

    public func verifyChains() async throws -> FiscalVerificationResult {
        try await step("verifyChains"); try requireManager()
        if let mock = mockVerificationResult {
            return mock
        }
        return FiscalVerificationResult(
            isValid: true,
            checkedAtUtc: Date(),
            chains: [
                FiscalChainStatus(chain: "receipts", terminalId: "POS_MAIN_TERM", checkedCount: receipts.count, isValid: true),
                FiscalChainStatus(chain: "z_closures", terminalId: "POS_MAIN_TERM", checkedCount: closures.count, isValid: true),
                FiscalChainStatus(chain: "period_closures", terminalId: "POS_MAIN_TERM", checkedCount: 0, isValid: true),
                FiscalChainStatus(chain: "journal", terminalId: nil, checkedCount: 1, legacyCount: 0, isValid: true),
                FiscalChainStatus(chain: "archives", terminalId: nil, checkedCount: 0, isValid: true)
            ]
        )
    }

    public var storedPeriodClosures: [FiscalPeriodClosure] = []

    public func periodClosures(terminalId: String? = nil, periodType: FiscalPeriodType? = nil) async throws -> [FiscalPeriodClosure] {
        try await step("periodClosures")
        return storedPeriodClosures.filter { closure in
            if let terminalId, closure.terminalId != terminalId { return false }
            if let periodType, closure.periodType != periodType { return false }
            return true
        }
    }

    public func executePeriodClosure(terminalId: String, periodType: FiscalPeriodType, periodKey: String) async throws -> FiscalPeriodClosure {
        try await step("executePeriodClosure"); try requireManager()
        if storedPeriodClosures.contains(where: { $0.terminalId == terminalId && $0.periodType == periodType && $0.periodKey == periodKey }) {
            throw APIError.server(status: 409, message: "Cette période est déjà clôturée.")
        }
        let seq = storedPeriodClosures.filter { $0.terminalId == terminalId && $0.periodType == periodType }.count + 1
        let closure = FiscalPeriodClosure(
            id: UUID(),
            terminalId: terminalId,
            periodType: periodType,
            periodKey: periodKey,
            closureSequence: seq,
            periodStartUtc: Date().addingTimeInterval(-86400 * 30),
            periodEndUtc: Date(),
            totalTtc: Money(cents: 10000),
            totalHt: Money(cents: 9000),
            totalTtcCents: 10000,
            totalHtCents: 9000,
            perpetualGrandTotal: Money(cents: 50000),
            perpetualGrandTotalCents: 50000,
            dailyClosureCount: 30,
            previousSignatureHash: seq > 1 ? "prev-hash" : nil,
            signatureHash: String(format: "%064X", seq),
            createdAtUtc: Date(),
            printQueued: hasReceiptPrinter
        )
        storedPeriodClosures.append(closure)
        return closure
    }

    public var storedArchives: [FiscalArchive] = []

    public func archives() async throws -> [FiscalArchive] {
        try await step("archives")
        return storedArchives
    }

    public func createArchive(periodClosureId: UUID) async throws -> FiscalArchive {
        try await step("createArchive"); try requireManager()
        if storedArchives.contains(where: { $0.periodClosureId == periodClosureId }) {
            throw APIError.server(status: 409, message: "Une archive existe déjà pour cette clôture.")
        }
        guard let closure = storedPeriodClosures.first(where: { $0.id == periodClosureId }) else {
            throw APIError.notFound("Clôture de période introuvable.")
        }
        let seq = storedArchives.count + 1
        let prev = storedArchives.last?.signatureHash ?? "GENESIS_0000000000000000000000000000000000000000000000000000000000000000"
        let sig = "SIG_ARCHIVE_\(seq)"
        let archive = FiscalArchive(
            id: UUID(),
            periodClosureId: periodClosureId,
            periodType: closure.periodType,
            periodKey: closure.periodKey,
            fileName: "archive-\(closure.terminalId)-\(closure.periodType == .monthly ? "M" : "A")-\(closure.periodKey).zip",
            fileSha256: "fake-sha256-\(seq)",
            fileSizeBytes: 2048,
            archiveSequence: seq,
            previousSignatureHash: prev,
            signatureHash: sig,
            createdByUserId: UUID(),
            createdAtUtc: Date()
        )
        storedArchives.append(archive)
        return archive
    }

    public func verifyArchive(data: Data, fileName: String) async throws -> ArchiveVerificationResult {
        try await step("verifyArchive"); try requireManager()
        if data.isEmpty {
            return ArchiveVerificationResult(isValid: false, archiveId: nil, reason: "unknown_archive")
        }
        if let matching = storedArchives.first(where: { $0.fileName == fileName }) {
            if data == Data("CORRUPT".utf8) {
                return ArchiveVerificationResult(isValid: false, archiveId: matching.id, reason: "hash_mismatch")
            }
            return ArchiveVerificationResult(isValid: true, archiveId: matching.id, reason: nil)
        }
        return ArchiveVerificationResult(isValid: false, archiveId: nil, reason: "unknown_archive")
    }

    public func archiveFile(id: UUID) async throws -> URL {
        try await step("archiveFile"); try requireManager()
        guard let archive = storedArchives.first(where: { $0.id == id }) else { throw APIError.notFound("Fichier d'archive introuvable.") }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(SafeFileName.sanitized(archive.fileName, fallback: "archive.zip"))
        try Data("ARCHIVE_DATA".utf8).write(to: url, options: .atomic)
        return url
    }

    // MARK: Personnel & imprimantes

    public func staff() async throws -> [StaffMember] { try await step("staff"); return staffRecords.map(\.member) }

    public func createStaff(name: String, role: UserRole, pin: String) async throws {
        try await step("createStaff"); try requireManager()
        guard !staffRecords.contains(where: { $0.pin == pin }) else { throw APIError.server(status: 400, message: "Ce code PIN est déjà attribué.") }
        staffRecords.append(StaffRecord(member: StaffMember(name: name, role: role), pin: pin))
    }

    public func updateStaff(id: UUID, name: String, role: UserRole, pin: String?, isActive: Bool) async throws {
        try await step("updateStaff"); try requireManager()
        guard let i = staffRecords.firstIndex(where: { $0.member.id == id }) else { throw APIError.notFound(nil) }
        staffRecords[i].member.name = name
        staffRecords[i].member.role = role
        staffRecords[i].member.isActive = isActive
        if let pin { staffRecords[i].pin = pin }
    }

    public func deactivateStaff(id: UUID) async throws {
        try await step("deactivateStaff"); try requireManager()
        guard let i = staffRecords.firstIndex(where: { $0.member.id == id }) else { throw APIError.notFound(nil) }
        staffRecords[i].member.isActive = false
    }

    public func printers() async throws -> [Printer] { try await step("printers"); return printersStore }

    public func savePrinter(_ printer: Printer, isNew: Bool) async throws {
        try await step("savePrinter"); try requireManager()
        if PrinterStore.validate(printer) != nil { throw APIError.server(status: 400, message: "Imprimante invalide : \(printer.name)") }
        if isNew {
            printersStore.append(printer)
        } else if let i = printersStore.firstIndex(where: { $0.id == printer.id }) {
            printersStore[i] = printer
        }
    }

    private var hasReceiptPrinter: Bool { printersStore.contains { $0.isActive && $0.assignedStationIds.contains("RECEIPT") } }

    /// Ajoute une impression en échec sur l'imprimante (tests).
    public func seedFailedPrintJob(printerId: UUID) {
        printJobsStore.append(PrintJobInfo(printerId: printerId, kind: "Receipt", status: "Failed", attempts: 5, lastError: "Connection refused"))
    }

    public func printerStatuses() async throws -> [PrinterStatus] {
        try await step("printerStatuses"); try requireAuth()
        return printersStore.map { p in
            let jobs = printJobsStore.filter { $0.printerId == p.id }
            return PrinterStatus(printerId: p.id, name: p.name, isActive: p.isActive, isOnline: nil,
                                 pendingCount: jobs.filter { $0.status == "Pending" }.count,
                                 failedCount: jobs.filter { $0.status == "Failed" }.count)
        }
    }

    public func printJobs(printerId: UUID) async throws -> [PrintJobInfo] {
        try await step("printJobs"); try requireManager()
        return printJobsStore.filter { $0.printerId == printerId && ["Pending", "Failed"].contains($0.status) }
    }

    public func retryPrintJob(id: UUID) async throws {
        try await step("retryPrintJob"); try requireManager()
        guard let i = printJobsStore.firstIndex(where: { $0.id == id }) else { throw APIError.notFound(nil) }
        guard printJobsStore[i].status == "Failed" else { throw APIError.server(status: 409, message: "Impression non réessayable.") }
        printJobsStore[i].status = "Pending"
        printJobsStore[i].attempts = 0
    }

    public func cancelPrintJob(id: UUID) async throws {
        try await step("cancelPrintJob"); try requireManager()
        guard let i = printJobsStore.firstIndex(where: { $0.id == id }) else { throw APIError.notFound(nil) }
        guard ["Pending", "Failed"].contains(printJobsStore[i].status) else { throw APIError.server(status: 409, message: "Impression non annulable.") }
        printJobsStore[i].status = "Cancelled"
    }

    public func testPrinter(id: UUID) async throws -> TestPrintResult {
        try await step("testPrinter")
        guard let p = printersStore.first(where: { $0.id == id }) else { throw APIError.notFound(nil) }
        return TestPrintResult(success: true, message: "Ticket de test envoyé à \(p.name) (\(p.testTarget))")
    }

    // MARK: Happy Hour

    private var activeOverride: Bool { (overrideUntil ?? .distantPast) > Date() }

    public func happyHourStatus(terminalId: String) async throws -> HappyHourStatus {
        try await step("happyHourStatus")
        guard activeOverride, let schedule = schedules.first else { return .inactive }
        let minutes = Int(ceil(overrideUntil!.timeIntervalSinceNow / 60))
        return HappyHourStatus(isActive: true, isOverride: true, activeScheduleName: schedule.name, activeScheduleId: schedule.id, appliesToTakeaway: schedule.appliesToTakeaway, currentWindow: HappyHourWindow(startTime: nil, endTime: nil, remainingMinutes: minutes))
    }

    public func happyHourPricing(terminalId: String) async throws -> HappyHourPricingTable {
        try await step("happyHourPricing")
        guard activeOverride, let schedule = schedules.first else { return HappyHourPricingTable(isActive: false, items: []) }
        var items: [HappyHourPrice] = []
        for product in productsStore {
            if let rule = schedule.priceRules.first(where: { $0.targetType == .product && $0.targetId.caseInsensitiveCompare(product.id.uuidString) == .orderedSame }) {
                let price = rule.fixedPrice ?? product.price.multiplied(by: 1 - (rule.discountPercent ?? 0) / 100)
                items.append(HappyHourPrice(productId: product.id, productName: product.name, standardPrice: product.price, happyHourPrice: price, ruleType: "FixedPrice"))
            } else if let rule = schedule.priceRules.first(where: { $0.targetType == .category && $0.targetId == product.categoryId }) {
                items.append(HappyHourPrice(productId: product.id, productName: product.name, standardPrice: product.price, happyHourPrice: product.price.multiplied(by: 1 - (rule.discountPercent ?? 0) / 100), ruleType: "CategoryDiscount"))
            }
        }
        return HappyHourPricingTable(isActive: true, items: items)
    }

    public func activateHappyHourOverride(terminalId: String, pin: String, minutes: Int, reason: String) async throws -> OperationResult {
        try await step("activateHappyHourOverride")
        guard let sup = supervisor(pin: pin) else { throw APIError.forbidden("Autorisation insuffisante : code PIN superviseur ou gérant requis.") }
        overrideUntil = max(overrideUntil ?? Date(), Date()).addingTimeInterval(TimeInterval(minutes * 60))
        return OperationResult(success: true, message: "Happy Hour activé/prolongé de \(minutes) minutes par \(sup.member.name).")
    }

    public func stopHappyHourOverride(terminalId: String, pin: String, reason: String) async throws -> OperationResult {
        try await step("stopHappyHourOverride")
        guard supervisor(pin: pin) != nil else { throw APIError.forbidden("Autorisation insuffisante : code PIN superviseur ou gérant requis.") }
        overrideUntil = nil
        return OperationResult(success: true, message: "Dérogation Happy Hour désactivée.")
    }

    public func happyHourSchedules() async throws -> [HappyHourSchedule] { try await step("happyHourSchedules"); return schedules }

    public func createHappyHourSchedule(_ schedule: HappyHourSchedule) async throws -> UUID? {
        try await step("createHappyHourSchedule")
        var s = schedule
        s.id = UUID()
        schedules.append(s)
        return s.id
    }

    public func deleteHappyHourSchedule(id: UUID) async throws {
        try await step("deleteHappyHourSchedule")
        schedules.removeAll { $0.id == id }
    }

    public func applyHappyHourRules(scheduleId: UUID, _ request: BatchPriceRulesRequest) async throws -> Int {
        try await step("applyHappyHourRules")
        guard let i = schedules.firstIndex(where: { $0.id == scheduleId }) else { throw APIError.notFound(nil) }
        for target in request.targetIds {
            schedules[i].priceRules.removeAll { $0.targetType == request.targetType && $0.targetId.caseInsensitiveCompare(target) == .orderedSame }
            let name = request.targetType == .category
                ? categoriesStore.first { $0.id == target }?.name ?? target
                : productsStore.first { $0.id.uuidString.caseInsensitiveCompare(target) == .orderedSame }?.name ?? target
            schedules[i].priceRules.append(HappyHourRule(targetType: request.targetType, targetId: target, targetName: name, pricingMode: request.pricingMode, fixedPrice: request.fixedPrice, discountPercent: request.discountPercent))
        }
        return request.targetIds.count
    }

    public func deleteHappyHourRules(scheduleId: UUID, ruleIds: [UUID]) async throws {
        try await step("deleteHappyHourRules")
        guard let i = schedules.firstIndex(where: { $0.id == scheduleId }) else { throw APIError.notFound(nil) }
        schedules[i].priceRules.removeAll { rule in rule.id.map(ruleIds.contains) ?? false }
    }

    // MARK: Réseau

    public func health() async throws -> TimeInterval { try await step("health"); return 0.004 }

    public func networkInfo() async throws -> NetworkInfo {
        try await step("networkInfo")
        return NetworkInfo(hostName: "simulateur.local", primaryIp: "127.0.0.1", ipAddresses: ["127.0.0.1"], port: 5080, serverName: "Caisse Principale (Démo)", status: "Online", version: "1.0.0")
    }

    public func syncStatus() async throws -> SyncStatus {
        try await step("syncStatus")
        return SyncStatus(totalMessages: 0, completedMessages: 0, pendingMessages: 0, status: "Synchronized", lastSyncUtc: Date())
    }

    public func forceSync() async throws { try await step("forceSync") }

    // MARK: - Réglages

    public func settings() async throws -> RestaurantSettings { try await step("settings"); try requireAuth(); return settingsStore }

    public func saveSettings(_ s: RestaurantSettings) async throws -> RestaurantSettings {
        try await step("saveSettings"); try requireManager()
        guard ["en", "fr", "ar"].contains(s.receiptLanguage), ["en", "fr", "ar"].contains(s.kitchenTicketLanguage) else {
            throw APIError.server(status: 400, message: "Langue non prise en charge.")
        }
        settingsStore = s
        return settingsStore
    }
}

// MARK: - Données d'amorçage (miroir de `Program.SeedDatabase`)

enum Seed {
    struct Bundle {
        var staff: [InMemoryPosAPI.StaffRecord]
        var categories: [MenuCategory]
        var products: [Product]
        var tables: [DiningTable]
        var rooms: [HotelRoom]
        var printers: [Printer]
        var schedules: [HappyHourSchedule]
    }

    static func make() -> Bundle {
        let staff = [
            InMemoryPosAPI.StaffRecord(member: StaffMember(name: "Alexandre Dupont (Manager)", role: .floorManager), pin: "1234"),
            InMemoryPosAPI.StaffRecord(member: StaffMember(name: "Sophie Martin (Serveuse)", role: .waiter), pin: "2468"),
            InMemoryPosAPI.StaffRecord(member: StaffMember(name: "Thomas Bernard (Chef)", role: .kitchenStaff), pin: "5678"),
            InMemoryPosAPI.StaffRecord(member: StaffMember(name: "Admin Système", role: .admin), pin: "9999"),
        ]
        let categories = [
            MenuCategory(id: "CAT_STARTERS", name: "Entrées Fraîches", iconName: "salad", colorHex: "#2ECC71", displayOrder: 1),
            MenuCategory(id: "CAT_MAINS", name: "Plats & Grillades", iconName: "meat", colorHex: "#E74C3C", displayOrder: 2),
            MenuCategory(id: "CAT_PIZZAS", name: "Pizzas Artisanales", iconName: "pizza", colorHex: "#E67E22", displayOrder: 3),
            MenuCategory(id: "CAT_DESSERTS", name: "Desserts Maison", iconName: "cake", colorHex: "#9B59B6", displayOrder: 4),
            MenuCategory(id: "CAT_DRINKS", name: "Boissons & Vins", iconName: "glass", colorHex: "#3498DB", displayOrder: 5),
        ]
        let cooking = ModifierGroup(groupName: "Cuisson de la Viande", minSelections: 1, maxSelections: 1, isMandatory: true, isSingleChoice: true, options: [
            ModifierOption(name: "Bleu"), ModifierOption(name: "Saignant"), ModifierOption(name: "À Point", isDefault: true), ModifierOption(name: "Bien Cuit"),
        ])
        let extras = ModifierGroup(groupName: "Suppléments Gourmands", minSelections: 0, maxSelections: 2, options: [
            ModifierOption(name: "Double Cheddar Fondu", extraPrice: Money(cents: 250)),
            ModifierOption(name: "Bacon Croustillant", extraPrice: Money(cents: 200)),
            ModifierOption(name: "Œuf au Plat", extraPrice: Money(cents: 150)),
        ])
        let ipa = Product(name: "Bière Artisanale IPA 33cl", categoryId: "CAT_DRINKS", price: Money(cents: 600), taxRatePercent: 20, colorHex: "#2980B9", displayOrder: 1, isQuickKey: true, preparationStationId: "BAR", cost: Money(cents: 150))
        let products = [
            ipa,
            Product(name: "Burger Gourmet Rossini", categoryId: "CAT_MAINS", price: Money(cents: 1950), taxRatePercent: 10, colorHex: "#C0392B", displayOrder: 1, isQuickKey: true, preparationStationId: "HOT_KITCHEN", modifierGroups: [cooking, extras], cost: Money(cents: 520), allergenMask: 65, allergensDeclared: true),
            Product(name: "Pizza Margherita AOP", categoryId: "CAT_PIZZAS", price: Money(cents: 1250), taxRatePercent: 10, taxRateTakeawayPercent: 5.5, colorHex: "#D35400", displayOrder: 1, isQuickKey: true, preparationStationId: "HOT_KITCHEN", cost: Money(cents: 260), allergenMask: 0, allergensDeclared: true),
            Product(name: "Salade César Poulet", categoryId: "CAT_STARTERS", price: Money(cents: 1100), taxRatePercent: 10, taxRateTakeawayPercent: 5.5, colorHex: "#27AE60", displayOrder: 1, preparationStationId: "COLD", cost: Money(cents: 280)),
            Product(name: "Tartare de Saumon", categoryId: "CAT_STARTERS", price: Money(cents: 1350), taxRatePercent: 10, colorHex: "#16A085", displayOrder: 2, preparationStationId: "COLD", cost: Money(cents: 450)),
            Product(name: "Entrecôte 300g", categoryId: "CAT_MAINS", price: Money(cents: 2600), taxRatePercent: 10, colorHex: "#922B21", displayOrder: 2, preparationStationId: "GRILL", modifierGroups: [cooking], cost: Money(cents: 900)),
            Product(name: "Pizza 4 Fromages", categoryId: "CAT_PIZZAS", price: Money(cents: 1450), taxRatePercent: 10, taxRateTakeawayPercent: 5.5, colorHex: "#E59866", displayOrder: 2, preparationStationId: "HOT_KITCHEN", cost: Money(cents: 340)),
            Product(name: "Tiramisu Maison", categoryId: "CAT_DESSERTS", price: Money(cents: 750), taxRatePercent: 10, taxRateTakeawayPercent: 5.5, colorHex: "#8E44AD", displayOrder: 1, preparationStationId: "DESSERT", cost: Money(cents: 180)),
            Product(name: "Café Gourmand", categoryId: "CAT_DESSERTS", price: Money(cents: 850), taxRatePercent: 10, colorHex: "#6C3483", displayOrder: 2, isQuickKey: true, preparationStationId: "BAR", cost: Money(cents: 200)),
            Product(name: "Verre Bordeaux AOP 12cl", categoryId: "CAT_DRINKS", price: Money(cents: 550), taxRatePercent: 20, colorHex: "#7B241C", displayOrder: 2, preparationStationId: "BAR", cost: Money(cents: 140)),
            Product(name: "Eau Pétillante 50cl", categoryId: "CAT_DRINKS", price: Money(cents: 450), taxRatePercent: 10, taxRateTakeawayPercent: 5.5, colorHex: "#5DADE2", displayOrder: 3, preparationStationId: "BAR"),
        ]
        let tables = [("T1", 2), ("T2", 4), ("T3", 6), ("T4", 2), ("T5", 8), ("T6", 4), ("T7", 2), ("T8", 4)].map { DiningTable(tableNumber: $0.0, capacity: $0.1) }
        let rooms = [
            HotelRoom(roomNumber: "101", guestName: "Jean Dujardin", maxCreditLimit: Money(cents: 30000)),
            HotelRoom(roomNumber: "204", guestName: "Alexandre Dupont", maxCreditLimit: Money(cents: 60000)),
            HotelRoom(roomNumber: "305", guestName: "Sophie Marceau", maxCreditLimit: Money(cents: 45000)),
        ]
        let printers = [
            Printer(name: "Imprimante Caisse Comptoir", ipAddress: "192.168.1.200", openCashDrawerOnReceipt: true, assignedStationIds: ["RECEIPT"]),
            Printer(name: "Imprimante Cuisine Chaude", ipAddress: "192.168.1.201", assignedStationIds: ["HOT_KITCHEN", "GRILL"]),
            Printer(name: "Imprimante Bar & Boissons", ipAddress: "192.168.1.202", assignedStationIds: ["BAR"]),
        ]
        let schedules = [
            HappyHourSchedule(id: UUID(), name: "Afterwork Standard", daysOfWeek: [1, 2, 3, 4, 5], startTime: "17:00", endTime: "20:00", priceRules: [
                HappyHourRule(targetType: .product, targetId: ipa.id.uuidString.lowercased(), targetName: ipa.name, pricingMode: .fixedPrice, fixedPrice: Money(cents: 500)),
                HappyHourRule(targetType: .category, targetId: "CAT_DRINKS", targetName: "Boissons & Vins", pricingMode: .percentageDiscount, discountPercent: 20),
            ]),
        ]
        return Bundle(staff: staff, categories: categories, products: products, tables: tables, rooms: rooms, printers: printers, schedules: schedules)
    }
}
