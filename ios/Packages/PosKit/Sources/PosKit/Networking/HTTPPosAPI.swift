import Foundation

/// Implémentation réseau du contrat `PosAPI` au-dessus de `URLSession`.
public actor HTTPPosAPI: PosAPI {
    public nonisolated let baseURL: URL
    private let session: URLSession
    private var token: String?
    private var deviceToken: String?
    private let decoder = PosJSON.makeDecoder()
    private let encoder = PosJSON.makeEncoder()

    public init(baseURL: URL, token: String? = nil, deviceToken: String? = nil, session: URLSession? = nil) {
        self.baseURL = baseURL
        self.token = token
        self.deviceToken = deviceToken
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 10
            config.waitsForConnectivity = false
            config.httpCookieStorage = nil
            config.httpShouldSetCookies = false
            self.session = URLSession(configuration: config)
        }
    }

    public func setToken(_ token: String?) { self.token = token }
    public func setDeviceToken(_ token: String?) { deviceToken = token }

    // MARK: - Transport

    struct Empty: Codable {}

    private func makeRequest(_ method: String, _ path: String, query: [String: String] = [:], body: Data? = nil, contentType: String? = nil) throws -> URLRequest {
        var components = URLComponents(url: baseURL.appendingPathComponent("api").appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        // `appendingPathComponent` encode déjà les segments ; on force l'encodage des espaces/accents.
        if !query.isEmpty {
            // Encodage strict (non réservés seulement) : `URLQueryItem` laisse `+`, que ASP.NET lit comme une espace, et `&`/`=` passent.
            let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
            func encode(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? "" }
            components.percentEncodedQuery = query.sorted { $0.key < $1.key }.map { "\(encode($0.key))=\(encode($0.value))" }.joined(separator: "&")
        }
        guard let url = components.url else { throw APIError.transport(L10n.string("errors.invalid_url")) }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(Self.acceptLanguage, forHTTPHeaderField: "Accept-Language")
        if let body {
            request.httpBody = body
            request.setValue(contentType ?? "application/json", forHTTPHeaderField: "Content-Type")
        }
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let deviceToken { request.setValue(deviceToken, forHTTPHeaderField: "X-Device-Token") }
        return request
    }

    private func upload<Response: Decodable>(_ method: String, _ path: String, body: Data, contentType: String, as type: Response.Type = Response.self) async throws -> Response {
        let (data, _) = try await send(makeRequest(method, path, body: body, contentType: contentType))
        return try decode(data)
    }

    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw APIError.transport(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else { throw APIError.transport(L10n.string("errors.non_http_response")) }
        guard (200..<300).contains(http.statusCode) else {
            let message = Self.extractMessage(from: data)
            if http.statusCode == 400 || http.statusCode == 409, let code = Self.errorCode(in: data),
               let refusal = RecipeError(code: code, products: Self.stringList("products", in: data)) { throw refusal }
            if http.statusCode == 400 || http.statusCode == 409, let code = Self.errorCode(in: data), let refusal = CashError(code: code) { throw refusal }
            if http.statusCode == 409, Self.errorCode(in: data) == "line_already_sent" { throw APIError.lineAlreadySent }
            switch http.statusCode {
            case 401: throw Self.errorCode(in: data) == "device_not_paired" ? APIError.deviceNotPaired : APIError.unauthorized
            case 403: throw APIError.forbidden(message)
            case 404: throw APIError.notFound(message)
            case 429: throw APIError.rateLimited(message)
            default: throw APIError.server(status: http.statusCode, message: message)
            }
        }
        return (data, http)
    }

    static func extractMessage(from data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return (object["message"] ?? object["errorMessage"] ?? object["Message"]) as? String
    }

    static func stringList(_ key: String, in data: Data) -> [String] {
        ((try? JSONSerialization.jsonObject(with: data) as? [String: Any])?[key] as? [String]) ?? []
    }

    static func errorCode(in data: Data) -> String? {
        (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["code"] as? String
    }

    /// Langue de l'app choisie par iOS parmi celles qu'elle déclare (réglage par app).
    static var acceptLanguage: String {
        let lang = Bundle.main.preferredLocalizations.first.map { String($0.prefix(2)) } ?? "en"
        return ["en", "fr", "ar"].contains(lang) ? lang : "en"
    }

    private func call<Response: Decodable>(_ method: String, _ path: String, query: [String: String] = [:], as type: Response.Type = Response.self) async throws -> Response {
        let (data, _) = try await send(makeRequest(method, path, query: query))
        return try decode(data)
    }

    private func call<Body: Encodable, Response: Decodable>(_ method: String, _ path: String, body: Body, query: [String: String] = [:], timeout: TimeInterval? = nil, idempotencyKey: UUID? = nil, as type: Response.Type = Response.self) async throws -> Response {
        let payload = try encoder.encode(body)
        var request = try makeRequest(method, path, query: query, body: payload)
        if let timeout { request.timeoutInterval = timeout }
        if let idempotencyKey { request.setValue(idempotencyKey.uuidString.lowercased(), forHTTPHeaderField: "Idempotency-Key") }
        let (data, _) = try await send(request)
        return try decode(data)
    }

    /// Un paiement par carte attend la décision du TPE (60 s au plus côté serveur) : le délai de 10 s des autres appels le couperait.
    private static let cardPaymentTimeout: TimeInterval = 90

    private func perform(_ method: String, _ path: String, query: [String: String] = [:]) async throws {
        _ = try await send(makeRequest(method, path, query: query))
    }

    private func perform<Body: Encodable>(_ method: String, _ path: String, body: Body) async throws {
        _ = try await send(makeRequest(method, path, body: try encoder.encode(body)))
    }

    private func decode<T: Decodable>(_ data: Data) throws -> T {
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw APIError.decoding(String(describing: error))
        }
    }

    private static func iso(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: date)
    }

    // MARK: - Auth

    public func login(pin: String) async throws -> LoginResponse {
        var request = try makeRequest("POST", "auth/login", body: try encoder.encode(["pin": pin]))
        request.setValue(nil, forHTTPHeaderField: "Authorization")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw APIError.transport(error.localizedDescription)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 429 { throw APIError.rateLimited(Self.extractMessage(from: data)) }
        if status >= 500 { throw APIError.server(status: status, message: Self.extractMessage(from: data)) }
        let result: LoginResponse = try decode(data)
        if result.success { token = result.token }
        return result
    }

    /// Échange un code d'appairage du back-office contre l'identité du poste. Sans jeton opérateur.
    public func pair(code: String) async throws -> PairResponse {
        var request = try makeRequest("POST", "devices/pair", body: try encoder.encode(["code": code]))
        request.setValue(nil, forHTTPHeaderField: "Authorization")
        let (data, _) = try await send(request)
        return try decode(data)
    }

    // MARK: - Catalogue

    public func categories() async throws -> [MenuCategory] { try await call("GET", "catalog/categories") }
    public func products() async throws -> [Product] { try await call("GET", "catalog/products") }

    struct CategoryBody: Encodable { let name: String; let colorHex: String; let displayOrder: Int; let iconName: String?; let isActive: Bool?; let preparationStationId: String? }

    public func createCategory(name: String, colorHex: String, displayOrder: Int) async throws {
        try await perform("POST", "catalog/categories", body: CategoryBody(name: name, colorHex: colorHex, displayOrder: displayOrder, iconName: "utensils", isActive: nil, preparationStationId: nil))
    }

    /// `preparationStationId` : nil = inchangé (clé omise), `""` = effacé, valeur = défini (sémantique du serveur).
    public func updateCategory(id: String, name: String, colorHex: String, displayOrder: Int, preparationStationId: String?) async throws {
        try await perform("PUT", "catalog/categories/\(id)", body: CategoryBody(name: name, colorHex: colorHex, displayOrder: displayOrder, iconName: nil, isActive: true, preparationStationId: preparationStationId))
    }

    struct ProductBody: Encodable {
        let name: String, categoryId: String, price: Money, taxRatePercent: Decimal, description: String, colorHex: String
        let displayOrder: Int, isQuickKey: Bool, stationId: String?, isActive: Bool?
        let cost: Money?, clearCost: Bool?
        init(_ d: ProductDraft, update: Bool) {
            name = d.name; categoryId = d.categoryId; price = d.price; taxRatePercent = d.taxRatePercent
            description = d.description; colorHex = d.colorHex; displayOrder = d.displayOrder
            isQuickKey = d.isQuickKey; stationId = d.stationId
            // `isAvailable` n'est jamais envoyé : modifier un produit ne lève pas sa rupture (route dédiée).
            isActive = update ? true : nil
            cost = d.cost; clearCost = update && d.hadCost && d.cost == nil ? true : nil
        }
    }

    public func createProduct(_ draft: ProductDraft) async throws {
        try await perform("POST", "catalog/products", body: ProductBody(draft, update: false))
    }

    public func updateProduct(id: UUID, _ draft: ProductDraft) async throws {
        try await perform("PUT", "catalog/products/\(id.uuidString.lowercased())", body: ProductBody(draft, update: true))
    }

    public func archiveProduct(id: UUID) async throws {
        try await perform("DELETE", "catalog/products/\(id.uuidString.lowercased())")
    }

    public func setAvailability(productId: UUID, isAvailable: Bool) async throws {
        try await perform("PUT", "catalog/products/\(productId.uuidString.lowercased())/availability", body: ["isAvailable": isAvailable])
    }

    struct AllergensBody: Encodable { let declared: Bool, mask: Int, overridden: Bool }

    public func setAllergens(productId: UUID, declared: Bool, mask: Int, overridden: Bool) async throws {
        try await perform("PUT", "catalog/products/\(productId.uuidString.lowercased())/allergens", body: AllergensBody(declared: declared, mask: mask, overridden: overridden))
    }

    // MARK: - Tendances et résumé

    public func insights(tzOffsetMinutes: Int) async throws -> Insights { try await call("GET", "dashboard/insights", query: ["tzOffsetMinutes": String(tzOffsetMinutes)]) }

    public func dailySummary(terminalId: String, tzOffsetMinutes: Int) async throws -> DailySummary? {
        do { return try await call("GET", "dashboard/daily-summary", query: ["terminalId": terminalId, "tzOffsetMinutes": String(tzOffsetMinutes)]) }
        catch let error as APIError where error.isNotFound { return nil }
    }

    // MARK: - Caisse et alertes

    struct OpenCashBody: Encodable { let openingFloatCents: Int }
    struct CashMovementBody: Encodable { let kind: String, amountCents: Int, reason: String }
    struct CashCountBody: Encodable { let countedCents: Int, denominations: [CashDenomination], varianceNote: String? }
    struct AlertNoteBody: Encodable { let note: String }
    struct AlertRuleBody: Encodable { let threshold: Int, enabled: Bool }

    public func openCashSession(openingFloatCents: Int) async throws -> CashSession { try await call("POST", "cash/sessions", body: OpenCashBody(openingFloatCents: openingFloatCents)) }

    public func currentCashSession() async throws -> CashSession? {
        let (data, http) = try await send(makeRequest("GET", "cash/sessions/current"))
        return http.statusCode == 204 || data.isEmpty ? nil : try decode(data)
    }

    public func addCashMovement(sessionId: UUID, kind: String, amountCents: Int, reason: String) async throws -> CashMovement {
        try await call("POST", "cash/sessions/\(sessionId.uuidString.lowercased())/movements", body: CashMovementBody(kind: kind, amountCents: amountCents, reason: reason))
    }

    public func countCash(sessionId: UUID, countedCents: Int, denominations: [CashDenomination], varianceNote: String?) async throws -> CashCountResult {
        try await call("POST", "cash/sessions/\(sessionId.uuidString.lowercased())/count", body: CashCountBody(countedCents: countedCents, denominations: denominations, varianceNote: varianceNote))
    }

    public func cashSessions(from: Date?, to: Date?) async throws -> [CashSession] {
        var query: [String: String] = [:]
        if let from { query["from"] = Self.iso(from) }
        if let to { query["to"] = Self.iso(to) }
        return try await call("GET", "cash/sessions", query: query)
    }

    public func alerts(state: String?) async throws -> [PilotAlert] { try await call("GET", "alerts", query: state.map { ["state": $0] } ?? [:]) }

    public func resolveAlert(id: UUID, note: String) async throws -> PilotAlert {
        try await call("POST", "alerts/\(id.uuidString.lowercased())/resolve", body: AlertNoteBody(note: note))
    }

    public func alertRules() async throws -> [AlertRule] { try await call("GET", "alerts/rules") }

    public func setAlertRule(type: String, threshold: Int, enabled: Bool) async throws -> AlertRule {
        try await call("PUT", "alerts/rules/\(type)", body: AlertRuleBody(threshold: threshold, enabled: enabled))
    }

    public func alertSettings() async throws -> AlertSettings { try await call("GET", "alerts/settings") }

    public func saveAlertSettings(_ settings: AlertSettings) async throws -> AlertSettings { try await call("PUT", "alerts/settings", body: settings) }

    // MARK: - Stock

    public func ingredients() async throws -> [Ingredient] { try await call("GET", "stock/ingredients") }

    public func createIngredient(_ draft: IngredientDraft) async throws -> Ingredient { try await call("POST", "stock/ingredients", body: draft) }

    public func updateIngredient(id: UUID, _ draft: IngredientDraft) async throws -> Ingredient {
        try await call("PUT", "stock/ingredients/\(id.uuidString.lowercased())", body: draft)
    }

    public func deleteIngredient(id: UUID) async throws { try await perform("DELETE", "stock/ingredients/\(id.uuidString.lowercased())") }

    struct RecipeBody: Encodable { let lines: [RecipeLine] }
    struct LinesResponse: Decodable { let lines: [RecipeLine] }

    public func recipe(productId: UUID) async throws -> Recipe { try await call("GET", "catalog/products/\(productId.uuidString.lowercased())/recipe") }

    public func setRecipe(productId: UUID, lines: [RecipeLine]) async throws -> Recipe {
        try await call("PUT", "catalog/products/\(productId.uuidString.lowercased())/recipe", body: RecipeBody(lines: lines))
    }

    public func preparationRecipe(id: UUID) async throws -> [RecipeLine] {
        (try await call("GET", "stock/ingredients/\(id.uuidString.lowercased())/recipe", as: LinesResponse.self)).lines
    }

    public func setPreparationRecipe(id: UUID, lines: [RecipeLine]) async throws -> Ingredient {
        try await call("PUT", "stock/ingredients/\(id.uuidString.lowercased())/recipe", body: RecipeBody(lines: lines))
    }

    struct ReceiptBody: Encodable { let ingredientId: UUID, quantityMilli: Int64, unitCostMilliCents: Int64, note: String? }
    struct CountBody: Encodable { let ingredientId: UUID, countedMilli: Int64, note: String? }
    struct LossBody: Encodable { let ingredientId: UUID, quantityMilli: Int64, note: String? }

    public func receiveStock(ingredientId: UUID, quantityMilli: Int64, unitCostMilliCents: Int64, note: String?) async throws -> StockMovement {
        try await call("POST", "stock/receipts", body: ReceiptBody(ingredientId: ingredientId, quantityMilli: quantityMilli, unitCostMilliCents: unitCostMilliCents, note: note))
    }

    public func countStock(ingredientId: UUID, countedMilli: Int64, note: String?) async throws -> CountResult {
        try await call("POST", "stock/counts", body: CountBody(ingredientId: ingredientId, countedMilli: countedMilli, note: note))
    }

    public func recordStockLoss(ingredientId: UUID, quantityMilli: Int64, note: String?) async throws -> StockMovement {
        try await call("POST", "stock/losses", body: LossBody(ingredientId: ingredientId, quantityMilli: quantityMilli, note: note))
    }

    public func stockMovements(ingredientId: UUID?, from: Date?, to: Date?) async throws -> [StockMovement] {
        var query: [String: String] = [:]
        if let ingredientId { query["ingredientId"] = ingredientId.uuidString.lowercased() }
        if let from { query["from"] = Self.iso(from) }
        if let to { query["to"] = Self.iso(to) }
        return try await call("GET", "stock/movements", query: query)
    }

    struct ConsumptionBody: Encodable { let items: [ModifierConsumptionItem] }

    public func modifierConsumption(optionId: UUID) async throws -> [ModifierConsumptionItem] {
        try await call("GET", "catalog/modifier-options/\(optionId.uuidString.lowercased())/consumption")
    }

    public func setModifierConsumption(optionId: UUID, items: [ModifierConsumptionItem]) async throws -> [ModifierConsumptionItem] {
        try await call("PUT", "catalog/modifier-options/\(optionId.uuidString.lowercased())/consumption", body: ConsumptionBody(items: items))
    }

    public func stockAlerts() async throws -> StockAlerts { try await call("GET", "stock/alerts") }

    public func stockSettings() async throws -> StockSettings { try await call("GET", "stock/settings") }

    public func saveStockSettings(_ settings: StockSettings) async throws -> StockSettings { try await call("PUT", "stock/settings", body: settings) }

    public func serverBackupStatus() async throws -> ServerBackupStatus { try await call("GET", "backup/status") }

    public func runServerBackup() async throws -> ServerBackupResult { try await call("POST", "backup/run") }

    // MARK: - Analyse du menu et réservations

    public func menuAnalysis(from: Date, to: Date, categoryId: String?) async throws -> MenuAnalysisReport {
        var query = ["from": Self.iso(from), "to": Self.iso(to)]
        if let categoryId { query["categoryId"] = categoryId }
        return try await call("GET", "menu-analysis", query: query)
    }

    public func reservations(from: Date, to: Date) async throws -> [Reservation] {
        try await call("GET", "reservations", query: ["from": Self.iso(from), "to": Self.iso(to)])
    }

    struct ReservationBody: Encodable {
        let guestName: String, covers: Int, startsAtUtc: Date, durationMinutes: Int
        let tableNumber: String?, note: String?, phone: String?, isWaitlist: Bool, quoteMinutes: Int?
        init(_ d: ReservationDraft) {
            guestName = d.guestName; covers = d.covers; startsAtUtc = d.startsAt; durationMinutes = d.durationMinutes
            tableNumber = d.tableNumber; note = d.note; phone = d.phone; isWaitlist = d.isWaitlist; quoteMinutes = d.quoteMinutes
        }
    }

    public func createReservation(_ draft: ReservationDraft) async throws -> Reservation {
        try await call("POST", "reservations", body: ReservationBody(draft))
    }

    public func updateReservation(id: UUID, _ draft: ReservationDraft) async throws -> Reservation {
        try await call("PUT", "reservations/\(id.uuidString.lowercased())", body: ReservationBody(draft))
    }

    struct SeatBody: Encodable { let tableNumber: String?; let operatorId: UUID?; let waiterName: String? }

    public func seatReservation(id: UUID, tableNumber: String?, operatorId: UUID?, waiterName: String?) async throws -> Reservation {
        try await call("POST", "reservations/\(id.uuidString.lowercased())/seat", body: SeatBody(tableNumber: tableNumber, operatorId: operatorId, waiterName: waiterName))
    }

    struct StatusBody: Encodable { let status: Int }

    public func setReservationStatus(id: UUID, status: ReservationStatus) async throws -> Reservation {
        try await call("POST", "reservations/\(id.uuidString.lowercased())/status", body: StatusBody(status: status.rawValue))
    }

    // MARK: - Grille

    public func gridLayout(categoryId: String, page: Int) async throws -> TouchGridLayout {
        try await call("GET", "grid-layouts/\(categoryId)", query: ["page": "\(page)"])
    }

    public func saveGridLayout(_ request: UpdateGridLayoutRequest) async throws -> TouchGridLayout {
        try await call("POST", "grid-layouts", body: request)
    }

    struct SwapBody: Encodable { let layoutId: UUID; let sourceRow: Int; let sourceCol: Int; let targetRow: Int; let targetCol: Int }

    public func swapGridSlots(layoutId: UUID, from: GridPosition, to: GridPosition) async throws -> TouchGridLayout {
        try await call("POST", "grid-layouts/swap", body: SwapBody(layoutId: layoutId, sourceRow: from.row, sourceCol: from.column, targetRow: to.row, targetCol: to.column))
    }

    struct DimensionsBody: Encodable { let categoryId: String; let columnsCount: Int; let rowsCount: Int; let applyToAllCategories: Bool }

    public func updateGridDimensions(categoryId: String, columns: Int, rows: Int, applyToAll: Bool) async throws -> [TouchGridLayout] {
        try await call("POST", "grid-layouts/dimensions", body: DimensionsBody(categoryId: categoryId, columnsCount: columns, rowsCount: rows, applyToAllCategories: applyToAll))
    }

    // MARK: - Salle & commandes

    public func tables() async throws -> [DiningTable] { try await call("GET", "tables") }

    struct CreateTableBody: Encodable { let tableNumber: String; let capacity: Int }
    public func createTable(number: String, capacity: Int) async throws {
        try await perform("POST", "tables", body: CreateTableBody(tableNumber: number, capacity: capacity))
    }

    struct OpenTableBody: Encodable { let waiterName: String?; let coversCount: Int; let operatorId: UUID? }
    public func openTable(number: String, covers: Int, operatorId: UUID?, waiterName: String?) async throws {
        try await perform("POST", "tables/\(number)/open", body: OpenTableBody(waiterName: waiterName, coversCount: covers, operatorId: operatorId))
    }

    public func activeOrder(table: String) async throws -> ActiveOrder? {
        do {
            return try await call("GET", "tables/\(table)/order")
        } catch let error as APIError where error.isNotFound {
            return nil
        }
    }

    struct ItemsBody: Encodable { let items: [OrderItemInput] }
    public func addItems(table: String, items: [OrderItemInput], idempotencyKey: UUID?) async throws -> ActiveOrder {
        try await call("POST", "tables/\(table)/items", body: ItemsBody(items: items), idempotencyKey: idempotencyKey)
    }

    public func dispatch(table: String) async throws { try await perform("POST", "tables/\(table)/dispatch") }
    public func fireSuite(table: String) async throws { try await perform("POST", "tables/\(table)/fire-suite") }

    struct TargetBody: Encodable { let targetTableNumber: String }
    public func transfer(from: String, to: String, merge: Bool) async throws -> OperationResult {
        try await call("POST", "tables/\(from)/\(merge ? "merge" : "transfer")", body: TargetBody(targetTableNumber: to))
    }

    struct DestinationBody: Encodable { let destination: OrderDestination }
    public func setDestination(orderId: UUID, destination: OrderDestination) async throws {
        try await perform("POST", "orders/\(orderId.uuidString.lowercased())/destination", body: DestinationBody(destination: destination))
    }

    struct DiscountBody: Encodable { let type: DiscountType; let value: Decimal; let reason: String; let operatorId: UUID? }
    public func applyDiscount(orderId: UUID, type: DiscountType, value: Decimal, reason: String, operatorId: UUID?) async throws {
        try await perform("POST", "orders/\(orderId.uuidString.lowercased())/discount", body: DiscountBody(type: type, value: value, reason: reason, operatorId: operatorId))
    }

    public func removeDiscount(orderId: UUID) async throws {
        try await perform("DELETE", "orders/\(orderId.uuidString.lowercased())/discount")
    }

    struct CompBody: Encodable { let reason: String; let operatorId: UUID? }
    public func compItem(orderId: UUID, lineId: UUID, reason: String, operatorId: UUID?) async throws {
        try await perform("POST", "orders/\(orderId.uuidString.lowercased())/items/\(lineId.uuidString.lowercased())/comp", body: CompBody(reason: reason, operatorId: operatorId))
    }

    /// `percent` n'est envoyé que pour un pourcentage (les anciens serveurs ne lisent que lui) ; absent pour un montant.
    struct LineDiscountBody: Encodable { let type: DiscountType; let value: Decimal; let percent: Decimal?; let reason: String; let operatorId: UUID? }
    public func discountItem(orderId: UUID, lineId: UUID, type: DiscountType, value: Decimal, reason: String, operatorId: UUID?) async throws {
        try await perform("POST", "orders/\(orderId.uuidString.lowercased())/items/\(lineId.uuidString.lowercased())/discount", body: LineDiscountBody(type: type, value: value, percent: type == .percentage ? value : nil, reason: reason, operatorId: operatorId))
    }

    /// `seatNumber` nil est encodé en `null` explicite (retire le siège).
    struct LineSeatBody: Encodable {
        let seatNumber: Int?
        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(seatNumber, forKey: .seatNumber)
        }
        enum CodingKeys: String, CodingKey { case seatNumber }
    }
    public func setLineSeat(orderId: UUID, lineId: UUID, seatNumber: Int?) async throws {
        try await perform("POST", "orders/\(orderId.uuidString.lowercased())/items/\(lineId.uuidString.lowercased())/seat", body: LineSeatBody(seatNumber: seatNumber))
    }

    /// L'opérateur vient du JWT : `operatorId` n'est pas envoyé.
    struct VoidLineBody: Encodable { let quantity: Int; let reason: String }
    public func voidLine(orderId: UUID, lineId: UUID, quantity: Int, reason: String?, operatorId: UUID?, idempotencyKey: UUID?) async throws {
        var request = try makeRequest("POST", "orders/\(orderId.uuidString.lowercased())/items/\(lineId.uuidString.lowercased())/void",
                                      body: try encoder.encode(VoidLineBody(quantity: quantity, reason: reason ?? "")))
        if let idempotencyKey { request.setValue(idempotencyKey.uuidString.lowercased(), forHTTPHeaderField: "Idempotency-Key") }
        _ = try await send(request)
    }

    // MARK: - Encaissement

    public func pay(_ request: PaymentRequest, idempotencyKey: UUID?) async throws -> PaymentResult {
        try await call("POST", "checkout/pay", body: request, timeout: Self.cardPaymentTimeout, idempotencyKey: idempotencyKey)
    }
    public func quoteLines(orderId: UUID, lines: [LineSelection]) async throws -> LinesQuote {
        try await call("POST", "checkout/lines-quote", body: LineQuoteRequest(orderId: orderId, lines: lines))
    }
    public func hotelRooms() async throws -> [HotelRoom] { try await call("GET", "hotel/rooms") }
    public func chargeRoom(_ request: RoomChargeRequest) async throws -> OperationResult { try await call("POST", "hotel/room-charge", body: request) }

    // MARK: - Comptoir

    struct CounterOpenBody: Encodable { let terminalId: String; let destination: OrderDestination }
    public func openCounterOrder(terminalId: String, destination: OrderDestination) async throws -> ActiveOrder {
        try await call("POST", "orders/counter/direct", body: CounterOpenBody(terminalId: terminalId, destination: destination))
    }

    struct HoldBody: Encodable { let orderId: UUID; let terminalId: String; let customerLabel: String }
    public func holdOrder(orderId: UUID, terminalId: String, label: String) async throws {
        try await perform("POST", "orders/counter/hold", body: HoldBody(orderId: orderId, terminalId: terminalId, customerLabel: label))
    }

    public func heldOrders(terminalId: String) async throws -> [HeldOrder] {
        try await call("GET", "orders/counter/held", query: ["terminalId": terminalId])
    }

    public func recallHeldOrder(holdId: UUID) async throws -> ActiveOrder {
        try await call("POST", "orders/counter/held/\(holdId.uuidString.lowercased())/recall", body: Empty())
    }

    struct VoidBody: Encodable { let supervisorPin: String; let voidReason: String; let terminalId: String }
    public func voidHeldOrder(holdId: UUID, supervisorPin: String, reason: String, terminalId: String) async throws {
        try await perform("POST", "orders/counter/held/\(holdId.uuidString.lowercased())/void", body: VoidBody(supervisorPin: supervisorPin, voidReason: reason, terminalId: terminalId))
    }

    public func counterCheckout(_ request: CounterCheckoutRequest, idempotencyKey: UUID?) async throws -> CounterCheckoutResult {
        try await call("POST", "orders/counter/checkout", body: request, timeout: Self.cardPaymentTimeout, idempotencyKey: idempotencyKey)
    }

    // MARK: - Cuisine

    public func kitchenTickets() async throws -> [KitchenTicket] { try await call("GET", "kds/tickets") }
    public func bumpTicket(id: UUID) async throws { try await perform("POST", "kds/tickets/\(id.uuidString.lowercased())/bump") }

    // MARK: - Fiscal

    public func xReport(terminalId: String) async throws -> FiscalReport {
        try await call("GET", "fiscal/x-report", query: ["terminalId": terminalId])
    }

    public func latestClosure(terminalId: String) async throws -> FiscalReport? {
        do {
            return try await call("GET", "fiscal/latest-closure", query: ["terminalId": terminalId])
        } catch let error as APIError where error.isNotFound {
            return nil
        }
    }

    struct ZBody: Encodable { let terminalId: String; let managerId: UUID; let managerName: String }
    public func zClosure(terminalId: String, managerId: UUID, managerName: String) async throws -> FiscalReport {
        try await call("POST", "fiscal/z-closure", body: ZBody(terminalId: terminalId, managerId: managerId, managerName: managerName))
    }

    private struct PrintQueuedResponse: Decodable { let printQueued: Bool }

    public func printXReport(terminalId: String) async throws -> Bool {
        try await call("POST", "fiscal/x-report/print", query: ["terminalId": terminalId], as: PrintQueuedResponse.self).printQueued
    }

    public func reprintLatestClosure(terminalId: String) async throws -> ReprintResult {
        try await call("POST", "fiscal/latest-closure/print", query: ["terminalId": terminalId], as: ReprintResult.self)
    }

    public func reprintReceipt(receiptIdentifier: String) async throws -> ReprintResult {
        try await call("POST", "checkout/receipts/\(receiptIdentifier)/reprint", as: ReprintResult.self)
    }

    struct VoidReceiptBody: Encodable { let terminalId: String, operatorId: UUID, restock: Bool }
    struct VoidResponse: Decodable { let receiptNumber: String? }

    public func voidReceipt(receiptId: UUID, restock: Bool, idempotencyKey: UUID?) async throws -> OperationResult {
        // Le serveur prend l'opérateur du jeton et le poste de l'appareil appairé.
        let r: VoidResponse = try await call("POST", "checkout/void/\(receiptId.uuidString.lowercased())", body: VoidReceiptBody(terminalId: "", operatorId: UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)), restock: restock), idempotencyKey: idempotencyKey)
        return OperationResult(success: true, message: r.receiptNumber)
    }

    public func exportFec(from: Date, to: Date, siren: String, company: String?) async throws -> (fileName: String, data: Data) {
        var query = ["from": Self.iso(from), "to": Self.iso(to), "siren": siren]
        if let company, !company.isEmpty { query["company"] = company }
        let (data, response) = try await send(makeRequest("GET", "fiscal/fec", query: query))
        return (Self.attachmentName(response) ?? "\(siren)FEC.txt", data)
    }

    public func exportSalesCsv(from: Date, to: Date) async throws -> (fileName: String, data: Data) {
        let query = ["from": LocalFecFormat.day(from, timeZone: .current), "to": LocalFecFormat.day(to, timeZone: .current)]
        let (data, response) = try await send(makeRequest("GET", "fiscal/sales-csv", query: query))
        return (Self.attachmentName(response) ?? "ventes.csv", data)
    }

    /// `filename=` de l'en-tête `Content-Disposition` (`Results.File` du .NET), sans guillemets ; `nil` si absent.
    static func attachmentName(_ response: HTTPURLResponse) -> String? {
        guard let disposition = response.value(forHTTPHeaderField: "Content-Disposition"), let range = disposition.range(of: "filename=") else {
            return nil
        }
        return disposition[range.upperBound...].split(separator: ";").first.map(String.init)?
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
    }

    public func dashboard(from: Date, to: Date) async throws -> FinancialDashboard {
        try await call("GET", "dashboard/financial", query: ["from": Self.iso(from), "to": Self.iso(to)])
    }

    public func takings(from: Date, to: Date, tzOffsetMinutes: Int, compare: String?) async throws -> TakingsReport {
        var query = ["from": Self.iso(from), "to": Self.iso(to), "tzOffsetMinutes": "\(tzOffsetMinutes)"]
        if let compare { query["compare"] = compare }
        return try await call("GET", "dashboard/takings", query: query)
    }

    public func takingsReceipts(from: Date, to: Date) async throws -> [TakingsReceipt] {
        try await call("GET", "dashboard/receipts", query: ["from": Self.iso(from), "to": Self.iso(to)])
    }

    public func journalToday(tzOffsetMinutes: Int) async throws -> [JournalEntry] {
        try await call("GET", "dashboard/journal", query: ["tzOffsetMinutes": "\(tzOffsetMinutes)"])
    }

    public func verifyChains() async throws -> FiscalVerificationResult {
        try await call("POST", "fiscal/verify")
    }

    public func periodClosures(terminalId: String? = nil, periodType: FiscalPeriodType? = nil) async throws -> [FiscalPeriodClosure] {
        var query: [String: String] = [:]
        if let terminalId { query["terminalId"] = terminalId }
        if let periodType { query["periodType"] = periodType.rawValue }
        return try await call("GET", "fiscal/period-closures", query: query)
    }

    struct PeriodClosureBody: Encodable {
        let terminalId: String
        let periodType: String
        let periodKey: String
    }

    public func executePeriodClosure(terminalId: String, periodType: FiscalPeriodType, periodKey: String) async throws -> FiscalPeriodClosure {
        try await call(
            "POST",
            "fiscal/period-closures",
            body: PeriodClosureBody(terminalId: terminalId, periodType: periodType.rawValue, periodKey: periodKey)
        )
    }

    public func archives() async throws -> [FiscalArchive] {
        try await call("GET", "fiscal/archives")
    }

    struct CreateArchiveBody: Encodable {
        let periodClosureId: UUID
    }

    public func createArchive(periodClosureId: UUID) async throws -> FiscalArchive {
        try await call("POST", "fiscal/archives", body: CreateArchiveBody(periodClosureId: periodClosureId))
    }

    public func verifyArchive(data: Data, fileName: String) async throws -> ArchiveVerificationResult {
        let boundary = "Boundary-\(UUID().uuidString)"
        var body = Data()
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"\(fileName)\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: application/zip\r\n\r\n".data(using: .utf8)!)
        body.append(data)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)

        return try await upload("POST", "fiscal/archives/verify", body: body, contentType: "multipart/form-data; boundary=\(boundary)")
    }

    public func archiveFile(id: UUID) async throws -> URL {
        let identifier = id.uuidString.lowercased()
        let (data, response) = try await send(makeRequest("GET", "fiscal/archives/\(identifier)/file"))
        let name = SafeFileName.sanitized(Self.attachmentName(response) ?? "", fallback: "archive-\(identifier).zip")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try data.write(to: url, options: .atomic)
        return url
    }

    // MARK: - Personnel & imprimantes

    public func staff() async throws -> [StaffMember] { try await call("GET", "staff/operators") }

    struct StaffBody: Encodable { let name: String; let role: String; let pin: String?; let isActive: Bool? }
    public func createStaff(name: String, role: UserRole, pin: String) async throws {
        try await perform("POST", "staff", body: StaffBody(name: name, role: role.rawValue, pin: pin, isActive: nil))
    }

    public func updateStaff(id: UUID, name: String, role: UserRole, pin: String?, isActive: Bool) async throws {
        try await perform("PUT", "staff/\(id.uuidString.lowercased())", body: StaffBody(name: name, role: role.rawValue, pin: pin?.isEmpty == false ? pin : nil, isActive: isActive))
    }

    public func deactivateStaff(id: UUID) async throws {
        try await perform("DELETE", "staff/\(id.uuidString.lowercased())")
    }

    public func printers() async throws -> [Printer] { try await call("GET", "printers") }

    struct PrinterCreateBody: Encodable { let name: String; let ipAddress: String; let port: Int; let paperWidthMm: Int; let openCashDrawerOnReceipt: Bool; let assignedStationIds: [String]; let textMode: Bool }
    struct PrinterUpdateBody: Encodable { let name: String; let ipAddress: String; let port: Int; let paperWidthMm: Int; let hasCashDrawer: Bool; let targetStations: [String]; let isActive: Bool; let textMode: Bool }

    public func savePrinter(_ p: Printer, isNew: Bool) async throws {
        if isNew {
            try await perform("POST", "printers", body: PrinterCreateBody(name: p.name, ipAddress: p.ipAddress, port: p.port, paperWidthMm: p.paperWidthMm, openCashDrawerOnReceipt: p.openCashDrawerOnReceipt, assignedStationIds: p.assignedStationIds, textMode: p.textMode))
        } else {
            try await perform("PUT", "printers/\(p.id.uuidString.lowercased())", body: PrinterUpdateBody(name: p.name, ipAddress: p.ipAddress, port: p.port, paperWidthMm: p.paperWidthMm, hasCashDrawer: p.openCashDrawerOnReceipt, targetStations: p.assignedStationIds, isActive: p.isActive, textMode: p.textMode))
        }
    }

    public func testPrinter(id: UUID) async throws -> TestPrintResult {
        try await call("POST", "printers/\(id.uuidString.lowercased())/test", body: Empty())
    }

    public func printerStatuses() async throws -> [PrinterStatus] { try await call("GET", "printers/status") }

    /// Impressions ouvertes (En attente / Échec), défaut serveur : ce sont les seules réessayables ou annulables.
    public func printJobs(printerId: UUID) async throws -> [PrintJobInfo] {
        try await call("GET", "printers/\(printerId.uuidString.lowercased())/jobs")
    }

    public func retryPrintJob(id: UUID) async throws { try await perform("POST", "print-jobs/\(id.uuidString.lowercased())/retry") }
    public func cancelPrintJob(id: UUID) async throws { try await perform("POST", "print-jobs/\(id.uuidString.lowercased())/cancel") }

    // MARK: - Happy Hour

    public func happyHourStatus(terminalId: String) async throws -> HappyHourStatus {
        try await call("GET", "happy-hour/status", query: ["terminalId": terminalId])
    }

    public func happyHourPricing(terminalId: String) async throws -> HappyHourPricingTable {
        try await call("GET", "happy-hour/pricing-table", query: ["terminalId": terminalId])
    }

    struct OverrideBody: Encodable { let terminalId: String; let supervisorPin: String; let durationMinutes: Int?; let reason: String }
    public func activateHappyHourOverride(terminalId: String, pin: String, minutes: Int, reason: String) async throws -> OperationResult {
        try await call("POST", "happy-hour/override/activate", body: OverrideBody(terminalId: terminalId, supervisorPin: pin, durationMinutes: minutes, reason: reason))
    }

    public func stopHappyHourOverride(terminalId: String, pin: String, reason: String) async throws -> OperationResult {
        try await call("POST", "happy-hour/override/stop", body: OverrideBody(terminalId: terminalId, supervisorPin: pin, durationMinutes: nil, reason: reason))
    }

    public func happyHourSchedules() async throws -> [HappyHourSchedule] { try await call("GET", "happy-hour/schedules") }

    struct CreatedId: Decodable { let id: UUID? }
    public func createHappyHourSchedule(_ schedule: HappyHourSchedule) async throws -> UUID? {
        let created: CreatedId = try await call("POST", "happy-hour/schedules", body: schedule)
        return created.id
    }

    public func deleteHappyHourSchedule(id: UUID) async throws {
        try await perform("DELETE", "happy-hour/schedules/\(id.uuidString.lowercased())")
    }

    struct AppliedCount: Decodable { let appliedCount: Int? }
    public func applyHappyHourRules(scheduleId: UUID, _ request: BatchPriceRulesRequest) async throws -> Int {
        let result: AppliedCount = try await call("POST", "happy-hour/schedules/\(scheduleId.uuidString.lowercased())/rules/batch", body: request)
        return result.appliedCount ?? request.targetIds.count
    }

    struct RuleIdsBody: Encodable { let ruleIds: [UUID] }
    public func deleteHappyHourRules(scheduleId: UUID, ruleIds: [UUID]) async throws {
        try await perform("DELETE", "happy-hour/schedules/\(scheduleId.uuidString.lowercased())/rules/batch", body: RuleIdsBody(ruleIds: ruleIds))
    }

    // MARK: - Réseau

    public func health() async throws -> TimeInterval {
        let start = Date()
        try await perform("GET", "health")
        return Date().timeIntervalSince(start)
    }

    public func networkInfo() async throws -> NetworkInfo { try await call("GET", "network/info") }
    public func syncStatus() async throws -> SyncStatus { try await call("GET", "sync/status") }

    struct SyncBody: Encodable { let messages: [String] }
    public func forceSync() async throws { try await perform("POST", "sync/batch", body: SyncBody(messages: [])) }

    // MARK: - Réglages

    public func settings() async throws -> RestaurantSettings { try await call("GET", "settings") }
    public func saveSettings(_ s: RestaurantSettings) async throws -> RestaurantSettings { try await call("PUT", "settings", body: s) }
}
