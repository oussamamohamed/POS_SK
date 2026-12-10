import Foundation
@testable import PosKit

/// Double de test des stores : un vrai `LocalPosAPI` (SQLite, données de démonstration) derrière une couche « réseau » qui
/// enregistre les appels et les clés d'idempotence, injecte latence, erreurs et réponses perdues, et rejoue une clé déjà
/// vue comme le filtre d'idempotence du serveur (`IdempotencyFilter`). Aucune donnée n'est simulée en mémoire.
/// Code de transfert généré depuis `PosAPI` : à compléter quand le protocole gagne une méthode.
actor SpyPosAPI: PosAPI {
    let base: LocalPosAPI

    private(set) var calls: [String] = []
    private(set) var payKeys: [UUID?] = []
    private(set) var counterCheckoutKeys: [UUID?] = []
    private(set) var addItemsKeys: [UUID?] = []
    private(set) var voidReceiptKeys: [UUID?] = []
    private(set) var voidLineKeys: [UUID?] = []
    private(set) var lastPaymentRequest: PaymentRequest?
    private var failure: APIError?
    private var latency: Duration = .zero
    private var loseNextPaymentResponse = false
    private var loseNextWriteResponse = false
    private var loseNextVoidLineResponse = false
    /// Réponses déjà rendues par clé, avec l'empreinte de la demande : un nouvel essai avec la même clé ne réécrit rien.
    private var replies: [UUID: (request: String, reply: any Sendable)] = [:]

    init(base: LocalPosAPI) { self.base = base }

    /// Base SQLite en mémoire avec les données de démonstration (`.blank` : vierge, première configuration).
    static func demo(_ seed: LocalSeedMode = .demo) throws -> SpyPosAPI {
        SpyPosAPI(base: try LocalPosAPI(path: ":memory:", seed: seed, transport: FakePrinterTransport()))
    }

    func setFailure(_ error: APIError?) { failure = error }
    func setLatency(_ value: Duration) { latency = value }
    func setLoseNextPaymentResponse(_ value: Bool) { loseNextPaymentResponse = value }
    func setLoseNextWriteResponse(_ value: Bool) { loseNextWriteResponse = value }
    func setLoseNextVoidLineResponse(_ value: Bool) { loseNextVoidLineResponse = value }
    func seedFailedPrintJob(printerId: UUID) async throws { try await base.seedFailedPrintJob(printerId: printerId) }

    private func step(_ name: String) async throws {
        calls.append(name)
        if latency > .zero { try? await Task.sleep(for: latency) }
        if let failure { throw failure }
    }

    /// Une fois l'opération appliquée : rejoue la réponse d'une clé connue, sinon l'exécute, la mémorise, puis perd la réponse si demandé.
    private enum Lost { case payment, write, voidLine }

    private func once<T: Sendable>(_ key: UUID?, request: String, lose: Lost, _ operation: () async throws -> T) async throws -> T {
        if let key, let known = replies[key] {
            guard known.request == request, let reply = known.reply as? T else {
                throw APIError.server(status: 409, message: "Cette demande a déjà été envoyée avec d'autres informations : recommencez l'opération.")
            }
            return reply
        }
        let result = try await operation()
        if let key { replies[key] = (request, result) }
        if takeLoss(lose) { throw APIError.transport("The request timed out.") }
        return result
    }

    /// Vrai une seule fois après `setLoseNext…(true)`.
    private func takeLoss(_ kind: Lost) -> Bool {
        switch kind {
        case .payment: defer { loseNextPaymentResponse = false }; return loseNextPaymentResponse
        case .write: defer { loseNextWriteResponse = false }; return loseNextWriteResponse
        case .voidLine: defer { loseNextVoidLineResponse = false }; return loseNextVoidLineResponse
        }
    }

    func setToken(_ token: String?) async { calls.append("setToken"); await base.setToken(token) }
    func setDeviceToken(_ token: String?) async { calls.append("setDeviceToken"); await base.setDeviceToken(token) }

    func pay(_ request: PaymentRequest, idempotencyKey: UUID?) async throws -> PaymentResult {
        payKeys.append(idempotencyKey) // avant `step` : une clé envoyée compte même si l'appel échoue
        try await step("pay")
        lastPaymentRequest = request
        return try await once(idempotencyKey, request: "pay|\(request)", lose: .payment) { try await base.pay(request, idempotencyKey: idempotencyKey) }
    }

    func counterCheckout(_ request: CounterCheckoutRequest, idempotencyKey: UUID?) async throws -> CounterCheckoutResult {
        counterCheckoutKeys.append(idempotencyKey)
        try await step("counterCheckout")
        return try await once(idempotencyKey, request: "counter|\(request)", lose: .payment) { try await base.counterCheckout(request, idempotencyKey: idempotencyKey) }
    }

    func addItems(table: String, items: [OrderItemInput], idempotencyKey: UUID?) async throws -> ActiveOrder {
        addItemsKeys.append(idempotencyKey)
        try await step("addItems")
        return try await once(idempotencyKey, request: "items|\(table)|\(items)", lose: .write) { try await base.addItems(table: table, items: items, idempotencyKey: idempotencyKey) }
    }

    func voidReceipt(receiptId: UUID, restock: Bool, idempotencyKey: UUID?) async throws -> OperationResult {
        voidReceiptKeys.append(idempotencyKey)
        try await step("voidReceipt")
        return try await once(idempotencyKey, request: "voidReceipt|\(receiptId)|\(restock)", lose: .write) { try await base.voidReceipt(receiptId: receiptId, restock: restock, idempotencyKey: idempotencyKey) }
    }

    func voidLine(orderId: UUID, lineId: UUID, quantity: Int, reason: String?, operatorId: UUID?, idempotencyKey: UUID?) async throws {
        voidLineKeys.append(idempotencyKey)
        try await step("voidLine")
        try await once(idempotencyKey, request: "voidLine|\(orderId)|\(lineId)|\(quantity)|\((reason ?? "").trimmingCharacters(in: .whitespaces))", lose: .voidLine) {
            try await base.voidLine(orderId: orderId, lineId: lineId, quantity: quantity, reason: reason, operatorId: operatorId, idempotencyKey: idempotencyKey)
        }
    }

    // MARK: Transfert simple (généré)

    func login(pin: String) async throws -> LoginResponse { try await step("login"); return try await base.login(pin: pin) }
    func pair(code: String) async throws -> PairResponse { try await step("pair"); return try await base.pair(code: code) }
    func categories() async throws -> [MenuCategory] { try await step("categories"); return try await base.categories() }
    func products() async throws -> [Product] { try await step("products"); return try await base.products() }
    func createCategory(name: String, colorHex: String, displayOrder: Int) async throws { try await step("createCategory"); try await base.createCategory(name: name, colorHex: colorHex, displayOrder: displayOrder) }
    func updateCategory(id: String, name: String, colorHex: String, displayOrder: Int, preparationStationId: String?) async throws { try await step("updateCategory"); try await base.updateCategory(id: id, name: name, colorHex: colorHex, displayOrder: displayOrder, preparationStationId: preparationStationId) }
    func createProduct(_ draft: ProductDraft) async throws { try await step("createProduct"); try await base.createProduct(draft) }
    func updateProduct(id: UUID, _ draft: ProductDraft) async throws { try await step("updateProduct"); try await base.updateProduct(id: id, draft) }
    func archiveProduct(id: UUID) async throws { try await step("archiveProduct"); try await base.archiveProduct(id: id) }
    func setAvailability(productId: UUID, isAvailable: Bool) async throws { try await step("setAvailability"); try await base.setAvailability(productId: productId, isAvailable: isAvailable) }
    func setAllergens(productId: UUID, declared: Bool, mask: Int, overridden: Bool) async throws { try await step("setAllergens"); try await base.setAllergens(productId: productId, declared: declared, mask: mask, overridden: overridden) }
    func ingredients() async throws -> [Ingredient] { try await step("ingredients"); return try await base.ingredients() }
    func createIngredient(_ draft: IngredientDraft) async throws -> Ingredient { try await step("createIngredient"); return try await base.createIngredient(draft) }
    func updateIngredient(id: UUID, _ draft: IngredientDraft) async throws -> Ingredient { try await step("updateIngredient"); return try await base.updateIngredient(id: id, draft) }
    func deleteIngredient(id: UUID) async throws { try await step("deleteIngredient"); try await base.deleteIngredient(id: id) }
    func recipe(productId: UUID) async throws -> Recipe { try await step("recipe"); return try await base.recipe(productId: productId) }
    func setRecipe(productId: UUID, lines: [RecipeLine]) async throws -> Recipe { try await step("setRecipe"); return try await base.setRecipe(productId: productId, lines: lines) }
    func preparationRecipe(id: UUID) async throws -> [RecipeLine] { try await step("preparationRecipe"); return try await base.preparationRecipe(id: id) }
    func setPreparationRecipe(id: UUID, lines: [RecipeLine]) async throws -> Ingredient { try await step("setPreparationRecipe"); return try await base.setPreparationRecipe(id: id, lines: lines) }
    func receiveStock(ingredientId: UUID, quantityMilli: Int64, unitCostMilliCents: Int64, note: String?) async throws -> StockMovement { try await step("receiveStock"); return try await base.receiveStock(ingredientId: ingredientId, quantityMilli: quantityMilli, unitCostMilliCents: unitCostMilliCents, note: note) }
    func countStock(ingredientId: UUID, countedMilli: Int64, note: String?) async throws -> CountResult { try await step("countStock"); return try await base.countStock(ingredientId: ingredientId, countedMilli: countedMilli, note: note) }
    func recordStockLoss(ingredientId: UUID, quantityMilli: Int64, note: String?) async throws -> StockMovement { try await step("recordStockLoss"); return try await base.recordStockLoss(ingredientId: ingredientId, quantityMilli: quantityMilli, note: note) }
    func stockMovements(ingredientId: UUID?, from: Date?, to: Date?) async throws -> [StockMovement] { try await step("stockMovements"); return try await base.stockMovements(ingredientId: ingredientId, from: from, to: to) }
    func stockAlerts() async throws -> StockAlerts { try await step("stockAlerts"); return try await base.stockAlerts() }
    func stockSettings() async throws -> StockSettings { try await step("stockSettings"); return try await base.stockSettings() }
    func modifierConsumption(optionId: UUID) async throws -> [ModifierConsumptionItem] { try await step("modifierConsumption"); return try await base.modifierConsumption(optionId: optionId) }
    func setModifierConsumption(optionId: UUID, items: [ModifierConsumptionItem]) async throws -> [ModifierConsumptionItem] { try await step("setModifierConsumption"); return try await base.setModifierConsumption(optionId: optionId, items: items) }
    func saveStockSettings(_ settings: StockSettings) async throws -> StockSettings { try await step("saveStockSettings"); return try await base.saveStockSettings(settings) }
    func serverBackupStatus() async throws -> ServerBackupStatus { try await step("serverBackupStatus"); return try await base.serverBackupStatus() }
    func runServerBackup() async throws -> ServerBackupResult { try await step("runServerBackup"); return try await base.runServerBackup() }
    func openCashSession(openingFloatCents: Int) async throws -> CashSession { try await step("openCashSession"); return try await base.openCashSession(openingFloatCents: openingFloatCents) }
    func currentCashSession() async throws -> CashSession? { try await step("currentCashSession"); return try await base.currentCashSession() }
    func addCashMovement(sessionId: UUID, kind: String, amountCents: Int, reason: String) async throws -> CashMovement { try await step("addCashMovement"); return try await base.addCashMovement(sessionId: sessionId, kind: kind, amountCents: amountCents, reason: reason) }
    func countCash(sessionId: UUID, countedCents: Int, denominations: [CashDenomination], varianceNote: String?) async throws -> CashCountResult { try await step("countCash"); return try await base.countCash(sessionId: sessionId, countedCents: countedCents, denominations: denominations, varianceNote: varianceNote) }
    func cashSessions(from: Date?, to: Date?) async throws -> [CashSession] { try await step("cashSessions"); return try await base.cashSessions(from: from, to: to) }
    func alerts(state: String?) async throws -> [PilotAlert] { try await step("alerts"); return try await base.alerts(state: state) }
    func resolveAlert(id: UUID, note: String) async throws -> PilotAlert { try await step("resolveAlert"); return try await base.resolveAlert(id: id, note: note) }
    func alertRules() async throws -> [AlertRule] { try await step("alertRules"); return try await base.alertRules() }
    func setAlertRule(type: String, threshold: Int, enabled: Bool) async throws -> AlertRule { try await step("setAlertRule"); return try await base.setAlertRule(type: type, threshold: threshold, enabled: enabled) }
    func alertSettings() async throws -> AlertSettings { try await step("alertSettings"); return try await base.alertSettings() }
    func saveAlertSettings(_ settings: AlertSettings) async throws -> AlertSettings { try await step("saveAlertSettings"); return try await base.saveAlertSettings(settings) }
    func insights(tzOffsetMinutes: Int) async throws -> Insights { try await step("insights"); return try await base.insights(tzOffsetMinutes: tzOffsetMinutes) }
    func dailySummary(terminalId: String, tzOffsetMinutes: Int) async throws -> DailySummary? { try await step("dailySummary"); return try await base.dailySummary(terminalId: terminalId, tzOffsetMinutes: tzOffsetMinutes) }
    func gridLayout(categoryId: String, page: Int) async throws -> TouchGridLayout { try await step("gridLayout"); return try await base.gridLayout(categoryId: categoryId, page: page) }
    func saveGridLayout(_ request: UpdateGridLayoutRequest) async throws -> TouchGridLayout { try await step("saveGridLayout"); return try await base.saveGridLayout(request) }
    func swapGridSlots(layoutId: UUID, from: GridPosition, to: GridPosition) async throws -> TouchGridLayout { try await step("swapGridSlots"); return try await base.swapGridSlots(layoutId: layoutId, from: from, to: to) }
    func updateGridDimensions(categoryId: String, columns: Int, rows: Int, applyToAll: Bool) async throws -> [TouchGridLayout] { try await step("updateGridDimensions"); return try await base.updateGridDimensions(categoryId: categoryId, columns: columns, rows: rows, applyToAll: applyToAll) }
    func tables() async throws -> [DiningTable] { try await step("tables"); return try await base.tables() }
    func createTable(number: String, capacity: Int) async throws { try await step("createTable"); try await base.createTable(number: number, capacity: capacity) }
    func openTable(number: String, covers: Int, operatorId: UUID?, waiterName: String?) async throws { try await step("openTable"); try await base.openTable(number: number, covers: covers, operatorId: operatorId, waiterName: waiterName) }
    func activeOrder(table: String) async throws -> ActiveOrder? { try await step("activeOrder"); return try await base.activeOrder(table: table) }
    func dispatch(table: String) async throws { try await step("dispatch"); try await base.dispatch(table: table) }
    func fireSuite(table: String) async throws { try await step("fireSuite"); try await base.fireSuite(table: table) }
    func transfer(from: String, to: String, merge: Bool) async throws -> OperationResult { try await step("transfer"); return try await base.transfer(from: from, to: to, merge: merge) }
    func setDestination(orderId: UUID, destination: OrderDestination) async throws { try await step("setDestination"); try await base.setDestination(orderId: orderId, destination: destination) }
    func applyDiscount(orderId: UUID, type: DiscountType, value: Decimal, reason: String, operatorId: UUID?) async throws { try await step("applyDiscount"); try await base.applyDiscount(orderId: orderId, type: type, value: value, reason: reason, operatorId: operatorId) }
    func removeDiscount(orderId: UUID) async throws { try await step("removeDiscount"); try await base.removeDiscount(orderId: orderId) }
    func compItem(orderId: UUID, lineId: UUID, reason: String, operatorId: UUID?) async throws { try await step("compItem"); try await base.compItem(orderId: orderId, lineId: lineId, reason: reason, operatorId: operatorId) }
    func discountItem(orderId: UUID, lineId: UUID, type: DiscountType, value: Decimal, reason: String, operatorId: UUID?) async throws { try await step("discountItem"); try await base.discountItem(orderId: orderId, lineId: lineId, type: type, value: value, reason: reason, operatorId: operatorId) }
    func setLineSeat(orderId: UUID, lineId: UUID, seatNumber: Int?) async throws { try await step("setLineSeat"); try await base.setLineSeat(orderId: orderId, lineId: lineId, seatNumber: seatNumber) }
    func quoteLines(orderId: UUID, lines: [LineSelection]) async throws -> LinesQuote { try await step("quoteLines"); return try await base.quoteLines(orderId: orderId, lines: lines) }
    func hotelRooms() async throws -> [HotelRoom] { try await step("hotelRooms"); return try await base.hotelRooms() }
    func chargeRoom(_ request: RoomChargeRequest) async throws -> OperationResult { try await step("chargeRoom"); return try await base.chargeRoom(request) }
    func openCounterOrder(terminalId: String, destination: OrderDestination) async throws -> ActiveOrder { try await step("openCounterOrder"); return try await base.openCounterOrder(terminalId: terminalId, destination: destination) }
    func holdOrder(orderId: UUID, terminalId: String, label: String) async throws { try await step("holdOrder"); try await base.holdOrder(orderId: orderId, terminalId: terminalId, label: label) }
    func heldOrders(terminalId: String) async throws -> [HeldOrder] { try await step("heldOrders"); return try await base.heldOrders(terminalId: terminalId) }
    func recallHeldOrder(holdId: UUID) async throws -> ActiveOrder { try await step("recallHeldOrder"); return try await base.recallHeldOrder(holdId: holdId) }
    func voidHeldOrder(holdId: UUID, supervisorPin: String, reason: String, terminalId: String) async throws { try await step("voidHeldOrder"); try await base.voidHeldOrder(holdId: holdId, supervisorPin: supervisorPin, reason: reason, terminalId: terminalId) }
    func kitchenTickets() async throws -> [KitchenTicket] { try await step("kitchenTickets"); return try await base.kitchenTickets() }
    func bumpTicket(id: UUID) async throws { try await step("bumpTicket"); try await base.bumpTicket(id: id) }
    func xReport(terminalId: String) async throws -> FiscalReport { try await step("xReport"); return try await base.xReport(terminalId: terminalId) }
    func latestClosure(terminalId: String) async throws -> FiscalReport? { try await step("latestClosure"); return try await base.latestClosure(terminalId: terminalId) }
    func zClosure(terminalId: String, managerId: UUID, managerName: String) async throws -> FiscalReport { try await step("zClosure"); return try await base.zClosure(terminalId: terminalId, managerId: managerId, managerName: managerName) }
    func printXReport(terminalId: String) async throws -> Bool { try await step("printXReport"); return try await base.printXReport(terminalId: terminalId) }
    func reprintLatestClosure(terminalId: String) async throws -> ReprintResult { try await step("reprintLatestClosure"); return try await base.reprintLatestClosure(terminalId: terminalId) }
    func reprintReceipt(receiptIdentifier: String) async throws -> ReprintResult { try await step("reprintReceipt"); return try await base.reprintReceipt(receiptIdentifier: receiptIdentifier) }
    func exportFec(from: Date, to: Date, siren: String, company: String?) async throws -> (fileName: String, data: Data) { try await step("exportFec"); return try await base.exportFec(from: from, to: to, siren: siren, company: company) }
    func exportSalesCsv(from: Date, to: Date) async throws -> (fileName: String, data: Data) { try await step("exportSalesCsv"); return try await base.exportSalesCsv(from: from, to: to) }
    func dashboard(from: Date, to: Date) async throws -> FinancialDashboard { try await step("dashboard"); return try await base.dashboard(from: from, to: to) }
    func takings(from: Date, to: Date, tzOffsetMinutes: Int, compare: String?) async throws -> TakingsReport { try await step("takings"); return try await base.takings(from: from, to: to, tzOffsetMinutes: tzOffsetMinutes, compare: compare) }
    func takingsReceipts(from: Date, to: Date) async throws -> [TakingsReceipt] { try await step("takingsReceipts"); return try await base.takingsReceipts(from: from, to: to) }
    func journalToday(tzOffsetMinutes: Int) async throws -> [JournalEntry] { try await step("journalToday"); return try await base.journalToday(tzOffsetMinutes: tzOffsetMinutes) }
    func verifyChains() async throws -> FiscalVerificationResult { try await step("verifyChains"); return try await base.verifyChains() }
    func periodClosures(terminalId: String?, periodType: FiscalPeriodType?) async throws -> [FiscalPeriodClosure] { try await step("periodClosures"); return try await base.periodClosures(terminalId: terminalId, periodType: periodType) }
    func executePeriodClosure(terminalId: String, periodType: FiscalPeriodType, periodKey: String) async throws -> FiscalPeriodClosure { try await step("executePeriodClosure"); return try await base.executePeriodClosure(terminalId: terminalId, periodType: periodType, periodKey: periodKey) }
    func archives() async throws -> [FiscalArchive] { try await step("archives"); return try await base.archives() }
    func createArchive(periodClosureId: UUID) async throws -> FiscalArchive { try await step("createArchive"); return try await base.createArchive(periodClosureId: periodClosureId) }
    func verifyArchive(data: Data, fileName: String) async throws -> ArchiveVerificationResult { try await step("verifyArchive"); return try await base.verifyArchive(data: data, fileName: fileName) }
    func archiveFile(id: UUID) async throws -> URL { try await step("archiveFile"); return try await base.archiveFile(id: id) }
    func menuAnalysis(from: Date, to: Date, categoryId: String?) async throws -> MenuAnalysisReport { try await step("menuAnalysis"); return try await base.menuAnalysis(from: from, to: to, categoryId: categoryId) }
    func reservations(from: Date, to: Date) async throws -> [Reservation] { try await step("reservations"); return try await base.reservations(from: from, to: to) }
    func createReservation(_ draft: ReservationDraft) async throws -> Reservation { try await step("createReservation"); return try await base.createReservation(draft) }
    func updateReservation(id: UUID, _ draft: ReservationDraft) async throws -> Reservation { try await step("updateReservation"); return try await base.updateReservation(id: id, draft) }
    func seatReservation(id: UUID, tableNumber: String?, operatorId: UUID?, waiterName: String?) async throws -> Reservation { try await step("seatReservation"); return try await base.seatReservation(id: id, tableNumber: tableNumber, operatorId: operatorId, waiterName: waiterName) }
    func setReservationStatus(id: UUID, status: ReservationStatus) async throws -> Reservation { try await step("setReservationStatus"); return try await base.setReservationStatus(id: id, status: status) }
    func staff() async throws -> [StaffMember] { try await step("staff"); return try await base.staff() }
    func createStaff(name: String, role: UserRole, pin: String) async throws { try await step("createStaff"); try await base.createStaff(name: name, role: role, pin: pin) }
    func updateStaff(id: UUID, name: String, role: UserRole, pin: String?, isActive: Bool) async throws { try await step("updateStaff"); try await base.updateStaff(id: id, name: name, role: role, pin: pin, isActive: isActive) }
    func deactivateStaff(id: UUID) async throws { try await step("deactivateStaff"); try await base.deactivateStaff(id: id) }
    func printers() async throws -> [Printer] { try await step("printers"); return try await base.printers() }
    func savePrinter(_ printer: Printer, isNew: Bool) async throws { try await step("savePrinter"); try await base.savePrinter(printer, isNew: isNew) }
    func testPrinter(id: UUID) async throws -> TestPrintResult { try await step("testPrinter"); return try await base.testPrinter(id: id) }
    func printerStatuses() async throws -> [PrinterStatus] { try await step("printerStatuses"); return try await base.printerStatuses() }
    func printJobs(printerId: UUID) async throws -> [PrintJobInfo] { try await step("printJobs"); return try await base.printJobs(printerId: printerId) }
    func retryPrintJob(id: UUID) async throws { try await step("retryPrintJob"); try await base.retryPrintJob(id: id) }
    func cancelPrintJob(id: UUID) async throws { try await step("cancelPrintJob"); try await base.cancelPrintJob(id: id) }
    func happyHourStatus(terminalId: String) async throws -> HappyHourStatus { try await step("happyHourStatus"); return try await base.happyHourStatus(terminalId: terminalId) }
    func happyHourPricing(terminalId: String) async throws -> HappyHourPricingTable { try await step("happyHourPricing"); return try await base.happyHourPricing(terminalId: terminalId) }
    func activateHappyHourOverride(terminalId: String, pin: String, minutes: Int, reason: String) async throws -> OperationResult { try await step("activateHappyHourOverride"); return try await base.activateHappyHourOverride(terminalId: terminalId, pin: pin, minutes: minutes, reason: reason) }
    func stopHappyHourOverride(terminalId: String, pin: String, reason: String) async throws -> OperationResult { try await step("stopHappyHourOverride"); return try await base.stopHappyHourOverride(terminalId: terminalId, pin: pin, reason: reason) }
    func happyHourSchedules() async throws -> [HappyHourSchedule] { try await step("happyHourSchedules"); return try await base.happyHourSchedules() }
    func createHappyHourSchedule(_ schedule: HappyHourSchedule) async throws -> UUID? { try await step("createHappyHourSchedule"); return try await base.createHappyHourSchedule(schedule) }
    func deleteHappyHourSchedule(id: UUID) async throws { try await step("deleteHappyHourSchedule"); try await base.deleteHappyHourSchedule(id: id) }
    func applyHappyHourRules(scheduleId: UUID, _ request: BatchPriceRulesRequest) async throws -> Int { try await step("applyHappyHourRules"); return try await base.applyHappyHourRules(scheduleId: scheduleId, request) }
    func deleteHappyHourRules(scheduleId: UUID, ruleIds: [UUID]) async throws { try await step("deleteHappyHourRules"); try await base.deleteHappyHourRules(scheduleId: scheduleId, ruleIds: ruleIds) }
    func health() async throws -> TimeInterval { try await step("health"); return try await base.health() }
    func networkInfo() async throws -> NetworkInfo { try await step("networkInfo"); return try await base.networkInfo() }
    func syncStatus() async throws -> SyncStatus { try await step("syncStatus"); return try await base.syncStatus() }
    func forceSync() async throws { try await step("forceSync"); try await base.forceSync() }
    func settings() async throws -> RestaurantSettings { try await step("settings"); return try await base.settings() }
    func saveSettings(_ settings: RestaurantSettings) async throws -> RestaurantSettings { try await step("saveSettings"); return try await base.saveSettings(settings) }
}
