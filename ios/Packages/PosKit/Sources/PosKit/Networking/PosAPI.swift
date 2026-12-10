import Foundation

public enum APIError: Error, Equatable, Sendable, LocalizedError {
    case unauthorized
    case deviceNotPaired
    /// Siège inchangeable : la ligne est déjà partie en cuisine (409 `line_already_sent`).
    case lineAlreadySent
    case forbidden(String?)
    case notFound(String?)
    case rateLimited(String?)
    case server(status: Int, message: String?)
    case transport(String)
    case decoding(String)

    public var errorDescription: String? {
        switch self {
        case .unauthorized: L10n.string("errors.unauthorized")
        case .deviceNotPaired: L10n.string("errors.device_not_paired")
        case .lineAlreadySent: L10n.string("errors.line_already_sent")
        case .forbidden(let m): m ?? L10n.string("errors.forbidden")
        case .notFound(let m): m ?? L10n.string("errors.not_found")
        case .rateLimited(let m): m ?? L10n.string("errors.rate_limited")
        case .server(let status, let m): m ?? String(format: L10n.string("errors.server"), status)
        case .transport(let m): String(format: L10n.string("errors.transport"), m)
        case .decoding(let m): String(format: L10n.string("errors.decoding"), m)
        }
    }

    public var isNotFound: Bool { if case .notFound = self { true } else { false } }
    public var isUnsupported: Bool { if case let .server(status, _) = self, status == 501 { true } else { false } }
}

/// Contrat de l'API REST `RestaurantPos.Api`. Toute l'app dépend de ce protocole :
/// `HTTPPosAPI` en mode serveur, `LocalPosAPI` (SQLite) en mode autonome, pour les tests UI (`-UITestMode`) et, derrière `SpyPosAPI`, pour les tests des stores.
public protocol PosAPI: Sendable {
    // Auth
    func login(pin: String) async throws -> LoginResponse
    func setToken(_ token: String?) async
    func setDeviceToken(_ token: String?) async
    func pair(code: String) async throws -> PairResponse

    // Catalogue
    func categories() async throws -> [MenuCategory]
    func products() async throws -> [Product]
    func createCategory(name: String, colorHex: String, displayOrder: Int) async throws
    func updateCategory(id: String, name: String, colorHex: String, displayOrder: Int, preparationStationId: String?) async throws
    func createProduct(_ draft: ProductDraft) async throws
    func updateProduct(id: UUID, _ draft: ProductDraft) async throws
    func archiveProduct(id: UUID) async throws
    /// Rupture / remise en vente : tout opérateur connecté. Un produit en rupture refuse l'ajout à une commande (409 `product_unavailable`).
    func setAvailability(productId: UUID, isAvailable: Bool) async throws
    /// Allergènes d'un produit (responsable). `declared` faux = « non renseigné » : le masque est alors remis à 0.
    func setAllergens(productId: UUID, declared: Bool, mask: Int, overridden: Bool) async throws

    // Stock : ingrédients et fiches techniques (responsable)
    func ingredients() async throws -> [Ingredient]
    func createIngredient(_ draft: IngredientDraft) async throws -> Ingredient
    func updateIngredient(id: UUID, _ draft: IngredientDraft) async throws -> Ingredient
    func deleteIngredient(id: UUID) async throws
    /// Fiche d'un produit avec son coût (centimes) et ses allergènes déduits.
    func recipe(productId: UUID) async throws -> Recipe
    /// Remplace la fiche ; les refus sont des `RecipeError`. Les allergènes du produit sont déduits sauf saisie manuelle.
    func setRecipe(productId: UUID, lines: [RecipeLine]) async throws -> Recipe
    func preparationRecipe(id: UUID) async throws -> [RecipeLine]
    /// Remplace la fiche d'une préparation et renvoie la préparation avec son prix recalculé.
    func setPreparationRecipe(id: UUID, lines: [RecipeLine]) async throws -> Ingredient
    // Stock : mouvements et alertes (responsable). Réception : prix moyen pondéré ; inventaire : mouvement égal à l'écart.
    func receiveStock(ingredientId: UUID, quantityMilli: Int64, unitCostMilliCents: Int64, note: String?) async throws -> StockMovement
    func countStock(ingredientId: UUID, countedMilli: Int64, note: String?) async throws -> CountResult
    func recordStockLoss(ingredientId: UUID, quantityMilli: Int64, note: String?) async throws -> StockMovement
    func stockMovements(ingredientId: UUID?, from: Date?, to: Date?) async throws -> [StockMovement]
    func stockAlerts() async throws -> StockAlerts
    func stockSettings() async throws -> StockSettings
    func modifierConsumption(optionId: UUID) async throws -> [ModifierConsumptionItem]
    /// Remplace les ajustements d'une option de modificateur (ingrédients bruts, quantité non nulle, un ingrédient une seule fois).
    func setModifierConsumption(optionId: UUID, items: [ModifierConsumptionItem]) async throws -> [ModifierConsumptionItem]
    func saveStockSettings(_ settings: StockSettings) async throws -> StockSettings

    // Sauvegarde de la base du serveur (responsable) : état et sauvegarde immédiate. Le mode autonome a `LocalPosAPI.backupStatus()`.
    func serverBackupStatus() async throws -> ServerBackupStatus
    func runServerBackup() async throws -> ServerBackupResult

    // Caisse (sessions, mouvements, comptage) et alertes de pilotage ; les refus sont des `CashError`.
    func openCashSession(openingFloatCents: Int) async throws -> CashSession
    /// Session ouverte du poste, ou `nil` : lisible par l'opérateur qui l'a ouverte et par le responsable.
    func currentCashSession() async throws -> CashSession?
    func addCashMovement(sessionId: UUID, kind: String, amountCents: Int, reason: String) async throws -> CashMovement
    /// Compte la session (idempotent). L'écart au-dessus du seuil actif exige `varianceNote`.
    func countCash(sessionId: UUID, countedCents: Int, denominations: [CashDenomination], varianceNote: String?) async throws -> CashCountResult
    func cashSessions(from: Date?, to: Date?) async throws -> [CashSession]
    func alerts(state: String?) async throws -> [PilotAlert]
    func resolveAlert(id: UUID, note: String) async throws -> PilotAlert
    func alertRules() async throws -> [AlertRule]
    func setAlertRule(type: String, threshold: Int, enabled: Bool) async throws -> AlertRule
    func alertSettings() async throws -> AlertSettings
    func saveAlertSettings(_ settings: AlertSettings) async throws -> AlertSettings

    // Tendances du jour et résumé de fin de journée (responsable).
    func insights(tzOffsetMinutes: Int) async throws -> Insights
    /// Résumé du dernier Z du poste ; `nil` s'il n'y en a pas encore.
    func dailySummary(terminalId: String, tzOffsetMinutes: Int) async throws -> DailySummary?

    // Grille tactile
    func gridLayout(categoryId: String, page: Int) async throws -> TouchGridLayout
    func saveGridLayout(_ request: UpdateGridLayoutRequest) async throws -> TouchGridLayout
    func swapGridSlots(layoutId: UUID, from: GridPosition, to: GridPosition) async throws -> TouchGridLayout
    func updateGridDimensions(categoryId: String, columns: Int, rows: Int, applyToAll: Bool) async throws -> [TouchGridLayout]

    // Salle & commandes
    func tables() async throws -> [DiningTable]
    func createTable(number: String, capacity: Int) async throws
    func openTable(number: String, covers: Int, operatorId: UUID?, waiterName: String?) async throws
    func activeOrder(table: String) async throws -> ActiveOrder?
    /// `idempotencyKey` : une par envoi voulu du brouillon, réutilisée telle quelle sur une nouvelle tentative ; le serveur rend alors le
    /// premier succès sans ajouter les lignes une seconde fois (409 si la même clé porte une autre demande). Ignorée en mode autonome.
    func addItems(table: String, items: [OrderItemInput], idempotencyKey: UUID?) async throws -> ActiveOrder
    func dispatch(table: String) async throws
    func fireSuite(table: String) async throws
    func transfer(from: String, to: String, merge: Bool) async throws -> OperationResult
    func setDestination(orderId: UUID, destination: OrderDestination) async throws
    func applyDiscount(orderId: UUID, type: DiscountType, value: Decimal, reason: String, operatorId: UUID?) async throws
    func removeDiscount(orderId: UUID) async throws
    func compItem(orderId: UUID, lineId: UUID, reason: String, operatorId: UUID?) async throws
    /// Remise sur une ligne, en % (`.percentage`) ou en montant TTC (`.fixedAmount`) ; `value == 0` la retire.
    func discountItem(orderId: UUID, lineId: UUID, type: DiscountType, value: Decimal, reason: String, operatorId: UUID?) async throws
    /// Pose (ou retire, `nil`) le siège d'une ligne non envoyée en cuisine ; sinon `APIError.lineAlreadySent`.
    func setLineSeat(orderId: UUID, lineId: UUID, seatNumber: Int?) async throws
    /// Annule `quantity` unités d'une ligne envoyée (manager ou admin, `reason` obligatoire, bon d'annulation en cuisine)
    /// ou corrige une ligne non envoyée (tout opérateur, sans motif ni trace). Refus : 409 si la commande a un reçu non annulé.
    /// `idempotencyKey` (en-tête `Idempotency-Key`) : une par intention, réutilisée telle quelle sur une nouvelle tentative ; le serveur
    /// rejoue alors le premier succès sans nouvel effet (409 si la même clé porte une autre demande). Ignorée en mode autonome.
    func voidLine(orderId: UUID, lineId: UUID, quantity: Int, reason: String?, operatorId: UUID?, idempotencyKey: UUID?) async throws

    // Encaissement
    /// `idempotencyKey` (en-tête `Idempotency-Key`) : une par encaissement voulu, réutilisée telle quelle sur une nouvelle tentative ; le serveur
    /// rend alors le premier succès sans nouveau reçu ni débit TPE (409 si la même clé porte une autre demande). Ignorée en mode autonome.
    func pay(_ request: PaymentRequest, idempotencyKey: UUID?) async throws -> PaymentResult
    /// Montant d'une sélection d'articles (paiement par article), sans rien écrire. Refus : 400 `invalid_selection`, 409 `line_exhausted`.
    func quoteLines(orderId: UUID, lines: [LineSelection]) async throws -> LinesQuote
    func hotelRooms() async throws -> [HotelRoom]
    func chargeRoom(_ request: RoomChargeRequest) async throws -> OperationResult

    // Comptoir & vente à emporter
    func openCounterOrder(terminalId: String, destination: OrderDestination) async throws -> ActiveOrder
    func holdOrder(orderId: UUID, terminalId: String, label: String) async throws
    func heldOrders(terminalId: String) async throws -> [HeldOrder]
    func recallHeldOrder(holdId: UUID) async throws -> ActiveOrder
    func voidHeldOrder(holdId: UUID, supervisorPin: String, reason: String, terminalId: String) async throws
    /// Même clé d'idempotence que `pay`.
    func counterCheckout(_ request: CounterCheckoutRequest, idempotencyKey: UUID?) async throws -> CounterCheckoutResult

    // Cuisine
    func kitchenTickets() async throws -> [KitchenTicket]
    func bumpTicket(id: UUID) async throws

    // Fiscal
    func xReport(terminalId: String) async throws -> FiscalReport
    func latestClosure(terminalId: String) async throws -> FiscalReport?
    func zClosure(terminalId: String, managerId: UUID, managerName: String) async throws -> FiscalReport
    /// Imprime le rapport X ; `true` si mis en file d'impression.
    func printXReport(terminalId: String) async throws -> Bool
    /// Réimprime la dernière clôture Z ; retourne le résultat avec duplicateNumber.
    func reprintLatestClosure(terminalId: String) async throws -> ReprintResult
    /// Réimprime un reçu fiscal ; retourne le résultat avec duplicateNumber.
    func reprintReceipt(receiptIdentifier: String) async throws -> ReprintResult
    /// Annule un reçu par avoir (responsable, poste émetteur). `restock` remet les ingrédients en stock (produit non consommé) ; faux par défaut.
    /// `idempotencyKey` : même règle que `addItems` ; un nouvel essai après une réponse perdue rend le succès au lieu d'un refus « déjà annulé ».
    func voidReceipt(receiptId: UUID, restock: Bool, idempotencyKey: UUID?) async throws -> OperationResult
    /// Export FEC ; `company` (facultatif) n'est que journalisé (`FEC_EXPORTED`), comme le paramètre `company` du .NET.
    func exportFec(from: Date, to: Date, siren: String, company: String?) async throws -> (fileName: String, data: Data)
    /// Ventes en écritures CSV, une par jour (jours locaux de `from` et `to`, inclus).
    func exportSalesCsv(from: Date, to: Date) async throws -> (fileName: String, data: Data)
    func dashboard(from: Date, to: Date) async throws -> FinancialDashboard
    /// Encaissements de la journée [from, to) comparés à la semaine passée ; `tzOffsetMinutes` : décalage local du restaurant (courbe par heure locale).
    /// `compare` : `lastWeek`, `previous` ou nil (défaut selon la durée : un jour contre la semaine passée, plus long contre la période précédente).
    func takings(from: Date, to: Date, tzOffsetMinutes: Int, compare: String?) async throws -> TakingsReport
    /// Reçus de la période, du plus récent au plus ancien (300 au plus).
    func takingsReceipts(from: Date, to: Date) async throws -> [TakingsReceipt]
    /// Journal technique du jour courant seulement.
    func journalToday(tzOffsetMinutes: Int) async throws -> [JournalEntry]
    func verifyChains() async throws -> FiscalVerificationResult
    func periodClosures(terminalId: String?, periodType: FiscalPeriodType?) async throws -> [FiscalPeriodClosure]
    func executePeriodClosure(terminalId: String, periodType: FiscalPeriodType, periodKey: String) async throws -> FiscalPeriodClosure
    func archives() async throws -> [FiscalArchive]
    func createArchive(periodClosureId: UUID) async throws -> FiscalArchive
    func verifyArchive(data: Data, fileName: String) async throws -> ArchiveVerificationResult
    /// Fichier ZIP d'une archive, copié dans un dossier local, pour le partage (`GET /api/fiscal/archives/{id}/file`).
    func archiveFile(id: UUID) async throws -> URL

    // Analyse du menu (responsable) et réservations
    /// `categoryId` : classes recalculées sur les seuls plats de cette famille (nil = toutes).
    func menuAnalysis(from: Date, to: Date, categoryId: String?) async throws -> MenuAnalysisReport
    func reservations(from: Date, to: Date) async throws -> [Reservation]
    func createReservation(_ draft: ReservationDraft) async throws -> Reservation
    func updateReservation(id: UUID, _ draft: ReservationDraft) async throws -> Reservation
    /// Installe le client : ouvre la table (`tableNumber` nil = celle de la réservation) et passe en `seated`.
    func seatReservation(id: UUID, tableNumber: String?, operatorId: UUID?, waiterName: String?) async throws -> Reservation
    func setReservationStatus(id: UUID, status: ReservationStatus) async throws -> Reservation

    // Personnel & imprimantes
    func staff() async throws -> [StaffMember]
    func createStaff(name: String, role: UserRole, pin: String) async throws
    func updateStaff(id: UUID, name: String, role: UserRole, pin: String?, isActive: Bool) async throws
    func deactivateStaff(id: UUID) async throws
    func printers() async throws -> [Printer]
    func savePrinter(_ printer: Printer, isNew: Bool) async throws
    func testPrinter(id: UUID) async throws -> TestPrintResult
    func printerStatuses() async throws -> [PrinterStatus]
    func printJobs(printerId: UUID) async throws -> [PrintJobInfo]
    func retryPrintJob(id: UUID) async throws
    func cancelPrintJob(id: UUID) async throws

    // Happy Hour
    func happyHourStatus(terminalId: String) async throws -> HappyHourStatus
    func happyHourPricing(terminalId: String) async throws -> HappyHourPricingTable
    func activateHappyHourOverride(terminalId: String, pin: String, minutes: Int, reason: String) async throws -> OperationResult
    func stopHappyHourOverride(terminalId: String, pin: String, reason: String) async throws -> OperationResult
    func happyHourSchedules() async throws -> [HappyHourSchedule]
    func createHappyHourSchedule(_ schedule: HappyHourSchedule) async throws -> UUID?
    func deleteHappyHourSchedule(id: UUID) async throws
    func applyHappyHourRules(scheduleId: UUID, _ request: BatchPriceRulesRequest) async throws -> Int
    func deleteHappyHourRules(scheduleId: UUID, ruleIds: [UUID]) async throws

    // Réseau
    func health() async throws -> TimeInterval
    func networkInfo() async throws -> NetworkInfo
    func syncStatus() async throws -> SyncStatus
    func forceSync() async throws

    // Réglages
    func settings() async throws -> RestaurantSettings
    func saveSettings(_ settings: RestaurantSettings) async throws -> RestaurantSettings
}

/// Saisie back-office d'un article.
public struct ProductDraft: Hashable, Sendable {
    public var name: String
    public var categoryId: String
    public var price: Money
    public var taxRatePercent: Decimal
    public var stationId: String?
    public var isQuickKey: Bool
    public var colorHex: String
    public var displayOrder: Int
    public var description: String
    /// Coût de revient HT facultatif ; `nil` avec `hadCost` = effacer le coût, `nil` sans `hadCost` = inchangé.
    public var cost: Money?
    public var hadCost: Bool

    public init(name: String = "", categoryId: String = "", price: Money = .zero, taxRatePercent: Decimal = 10, stationId: String? = nil, isQuickKey: Bool = false, colorHex: String = "#3B82F6", displayOrder: Int = 0, description: String = "", cost: Money? = nil, hadCost: Bool = false) {
        self.name = name
        self.categoryId = categoryId
        self.price = price
        self.taxRatePercent = taxRatePercent
        self.stationId = stationId
        self.isQuickKey = isQuickKey
        self.colorHex = colorHex
        self.displayOrder = displayOrder
        self.description = description
        self.cost = cost
        self.hadCost = hadCost
    }

    public init(product: Product) {
        self.init(
            name: product.name, categoryId: product.categoryId, price: product.price,
            taxRatePercent: product.taxRatePercent, stationId: product.station, isQuickKey: product.isQuickKey,
            colorHex: product.colorHex ?? "#3B82F6", displayOrder: product.displayOrder ?? 0,
            description: product.description ?? "", cost: product.cost, hadCost: product.cost != nil
        )
    }

    public var isValid: Bool { !name.trimmingCharacters(in: .whitespaces).isEmpty && !categoryId.isEmpty && price.cents > 0 }

    public static let stations = ["HOT_KITCHEN", "COLD", "GRILL", "DESSERT", "BAR"]
    public static let vatRates: [Decimal] = [5.5, 10, 20]
}

public extension PosAPI {
    func takings(from: Date, to: Date, tzOffsetMinutes: Int) async throws -> TakingsReport {
        try await takings(from: from, to: to, tzOffsetMinutes: tzOffsetMinutes, compare: nil)
    }

    func menuAnalysis(from: Date, to: Date) async throws -> MenuAnalysisReport {
        try await menuAnalysis(from: from, to: to, categoryId: nil)
    }

    /// Sans clé d'idempotence (comportement d'avant la clé).
    func voidLine(orderId: UUID, lineId: UUID, quantity: Int, reason: String?, operatorId: UUID?) async throws {
        try await voidLine(orderId: orderId, lineId: lineId, quantity: quantity, reason: reason, operatorId: operatorId, idempotencyKey: nil)
    }

    /// Sans clé d'idempotence (comportement d'avant la clé).
    func pay(_ request: PaymentRequest) async throws -> PaymentResult {
        try await pay(request, idempotencyKey: nil)
    }

    func counterCheckout(_ request: CounterCheckoutRequest) async throws -> CounterCheckoutResult {
        try await counterCheckout(request, idempotencyKey: nil)
    }

    func addItems(table: String, items: [OrderItemInput]) async throws -> ActiveOrder {
        try await addItems(table: table, items: items, idempotencyKey: nil)
    }

    func voidReceipt(receiptId: UUID, restock: Bool = false) async throws -> OperationResult {
        try await voidReceipt(receiptId: receiptId, restock: restock, idempotencyKey: nil)
    }

    /// Export FEC sans société.
    func exportFec(from: Date, to: Date, siren: String) async throws -> (fileName: String, data: Data) {
        try await exportFec(from: from, to: to, siren: siren, company: nil)
    }
}
