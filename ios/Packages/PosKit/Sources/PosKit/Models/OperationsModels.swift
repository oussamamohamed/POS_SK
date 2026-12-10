import Foundation

// MARK: - Authentification

public struct LoginResponse: Codable, Hashable, Sendable {
    public var success: Bool
    public var operatorId: UUID?
    public var operatorName: String?
    public var role: UserRole?
    public var token: String?
    public var errorMessage: String?

    public init(success: Bool, operatorId: UUID?, operatorName: String?, role: UserRole?, token: String?, errorMessage: String? = nil) {
        self.success = success
        self.operatorId = operatorId
        self.operatorName = operatorName
        self.role = role
        self.token = token
        self.errorMessage = errorMessage
    }
}

public struct Operator: Hashable, Sendable, Codable {
    public var id: UUID
    public var name: String
    public var role: UserRole

    public init(id: UUID, name: String, role: UserRole) {
        self.id = id
        self.name = name
        self.role = role
    }
}

// MARK: - Cuisine (KDS)

public struct KitchenTicketItem: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var productName: String
    public var quantity: Int
    public var modifiersSummary: String?
    public var kitchenComment: String?
    public var status: TicketItemStatus
    /// Unités annulées après l'envoi (l'article est `cancelled` quand elles le sont toutes).
    public var cancelledQuantity: Int
    /// Siège de la ligne ; nil = ligne commune.
    public var seatNumber: Int?

    public init(id: UUID = UUID(), productName: String, quantity: Int, modifiersSummary: String? = nil, kitchenComment: String? = nil, status: TicketItemStatus = .pending, cancelledQuantity: Int = 0, seatNumber: Int? = nil) {
        self.id = id
        self.productName = productName
        self.quantity = quantity
        self.modifiersSummary = modifiersSummary
        self.kitchenComment = kitchenComment
        self.status = status
        self.cancelledQuantity = cancelledQuantity
        self.seatNumber = seatNumber
    }

    enum CodingKeys: String, CodingKey { case id, itemId, productName, quantity, modifiersSummary, kitchenComment, status, cancelledQuantity, seatNumber }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? c.decodeIfPresent(UUID.self, forKey: .itemId) ?? UUID()
        productName = try c.decode(String.self, forKey: .productName)
        quantity = try c.decodeIfPresent(Int.self, forKey: .quantity) ?? 1
        modifiersSummary = try c.decodeIfPresent(String.self, forKey: .modifiersSummary)
        kitchenComment = try c.decodeIfPresent(String.self, forKey: .kitchenComment)
        status = try c.decodeIfPresent(TicketItemStatus.self, forKey: .status) ?? .pending
        cancelledQuantity = try c.decodeIfPresent(Int.self, forKey: .cancelledQuantity) ?? 0
        seatNumber = try c.decodeIfPresent(Int.self, forKey: .seatNumber)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(productName, forKey: .productName)
        try c.encode(quantity, forKey: .quantity)
        try c.encodeIfPresent(modifiersSummary, forKey: .modifiersSummary)
        try c.encodeIfPresent(kitchenComment, forKey: .kitchenComment)
        try c.encode(status, forKey: .status)
        try c.encode(cancelledQuantity, forKey: .cancelledQuantity)
        try c.encodeIfPresent(seatNumber, forKey: .seatNumber)
    }
}

public struct KitchenTicket: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var orderId: UUID?
    public var tableNumber: String
    public var serverName: String?
    public var coversCount: Int?
    public var stationId: String
    public var status: TicketStatus
    public var dispatchedAtUtc: Date?
    /// Heure à laquelle le bon a été servi (nil tant qu'il est en cours).
    public var completedAtUtc: Date?
    public var items: [KitchenTicketItem]

    public init(id: UUID = UUID(), orderId: UUID? = nil, tableNumber: String, serverName: String? = nil, coversCount: Int? = nil, stationId: String, status: TicketStatus = .pending, dispatchedAtUtc: Date? = Date(), completedAtUtc: Date? = nil, items: [KitchenTicketItem]) {
        self.id = id
        self.orderId = orderId
        self.tableNumber = tableNumber
        self.serverName = serverName
        self.coversCount = coversCount
        self.stationId = stationId
        self.status = status
        self.dispatchedAtUtc = dispatchedAtUtc
        self.completedAtUtc = completedAtUtc
        self.items = items
    }

    enum CodingKeys: String, CodingKey { case id, ticketId, orderId, tableNumber, serverName, coversCount, stationId, status, dispatchedAtUtc, completedAtUtc, items }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? c.decode(UUID.self, forKey: .ticketId)
        orderId = try c.decodeIfPresent(UUID.self, forKey: .orderId)
        tableNumber = try c.decodeIfPresent(String.self, forKey: .tableNumber) ?? "?"
        serverName = try c.decodeIfPresent(String.self, forKey: .serverName)
        coversCount = try c.decodeIfPresent(Int.self, forKey: .coversCount)
        stationId = try c.decodeIfPresent(String.self, forKey: .stationId) ?? "HOT_KITCHEN"
        status = try c.decodeIfPresent(TicketStatus.self, forKey: .status) ?? .pending
        dispatchedAtUtc = try c.decodeIfPresent(Date.self, forKey: .dispatchedAtUtc)
        completedAtUtc = try c.decodeIfPresent(Date.self, forKey: .completedAtUtc)
        items = try c.decodeIfPresent([KitchenTicketItem].self, forKey: .items) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encodeIfPresent(orderId, forKey: .orderId)
        try c.encode(tableNumber, forKey: .tableNumber)
        try c.encodeIfPresent(serverName, forKey: .serverName)
        try c.encodeIfPresent(coversCount, forKey: .coversCount)
        try c.encode(stationId, forKey: .stationId)
        try c.encode(status, forKey: .status)
        try c.encodeIfPresent(dispatchedAtUtc, forKey: .dispatchedAtUtc)
        try c.encodeIfPresent(completedAtUtc, forKey: .completedAtUtc)
        try c.encode(items, forKey: .items)
    }
}

// MARK: - Fiscal NF525

public struct FiscalReport: Codable, Hashable, Sendable {
    public var terminalId: String?
    public var closureSequence: Int?
    public var totalSalesTtc: Money
    public var totalSalesHt: Money
    public var receiptCount: Int
    public var vatBreakdown: [String: Money]
    public var paymentTotals: [String: Money]
    public var perpetualGrandTotal: Money
    /// Cumul de l'exercice (Z signé en version 3) ; absent d'un rapport X, d'un Z plus ancien ou d'un vieux serveur.
    public var fiscalYearTotal: Money?
    public var signatureHash: String?
    public var closedAtUtc: Date?
    public var periodEndUtc: Date?
    /// Présent seulement sur la réponse de `POST /api/fiscal/z-closure` : la Z a-t-elle été mise en file d'impression.
    public var printQueued: Bool?
    /// Comptage de caisse de la période : champs facultatifs, non signés (`cashFloat`, `cashCounted`, `cashVariance` de l'API).
    public var cashFloat: Int?
    public var cashCounted: Int?
    public var cashVariance: Int?
    /// Début de période, responsable de la Z et détail imprimé (articles, pourboires, remises, caisse) : absents d'un vieux serveur.
    public var periodStartUtc: Date?
    public var managerName: String?
    public var details: ReportPrintData?

    /// Comptage de caisse de la période, s'il existe.
    public var cash: CashZSummary? {
        cashCounted.map { CashZSummary(floatCents: cashFloat ?? 0, countedCents: $0, varianceCents: cashVariance ?? 0) }
    }

    public init(terminalId: String?, closureSequence: Int? = nil, totalSalesTtc: Money, totalSalesHt: Money, receiptCount: Int, vatBreakdown: [String: Money], paymentTotals: [String: Money], perpetualGrandTotal: Money, fiscalYearTotal: Money? = nil, signatureHash: String? = nil, closedAtUtc: Date? = nil, periodEndUtc: Date? = nil, printQueued: Bool? = nil, cash: CashZSummary? = nil, periodStartUtc: Date? = nil, managerName: String? = nil, details: ReportPrintData? = nil) {
        self.terminalId = terminalId
        self.periodStartUtc = periodStartUtc
        self.managerName = managerName
        self.details = details
        self.closureSequence = closureSequence
        self.totalSalesTtc = totalSalesTtc
        self.totalSalesHt = totalSalesHt
        self.receiptCount = receiptCount
        self.vatBreakdown = vatBreakdown
        self.paymentTotals = paymentTotals
        self.perpetualGrandTotal = perpetualGrandTotal
        self.fiscalYearTotal = fiscalYearTotal
        self.signatureHash = signatureHash
        self.closedAtUtc = closedAtUtc
        self.periodEndUtc = periodEndUtc
        self.printQueued = printQueued
        self.cashFloat = cash?.floatCents
        self.cashCounted = cash?.countedCents
        self.cashVariance = cash?.varianceCents
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        terminalId = try c.decodeIfPresent(String.self, forKey: .terminalId)
        closureSequence = try c.decodeIfPresent(Int.self, forKey: .closureSequence)
        totalSalesTtc = try c.decodeIfPresent(Money.self, forKey: .totalSalesTtc) ?? .zero
        totalSalesHt = try c.decodeIfPresent(Money.self, forKey: .totalSalesHt) ?? .zero
        receiptCount = try c.decodeIfPresent(Int.self, forKey: .receiptCount) ?? 0
        vatBreakdown = try c.decodeIfPresent([String: Money].self, forKey: .vatBreakdown) ?? [:]
        paymentTotals = try c.decodeIfPresent([String: Money].self, forKey: .paymentTotals) ?? [:]
        perpetualGrandTotal = try c.decodeIfPresent(Money.self, forKey: .perpetualGrandTotal) ?? .zero
        fiscalYearTotal = try c.decodeIfPresent(Money.self, forKey: .fiscalYearTotal)
        signatureHash = try c.decodeIfPresent(String.self, forKey: .signatureHash)
        closedAtUtc = try c.decodeIfPresent(Date.self, forKey: .closedAtUtc)
        periodEndUtc = try c.decodeIfPresent(Date.self, forKey: .periodEndUtc)
        printQueued = try c.decodeIfPresent(Bool.self, forKey: .printQueued)
        cashFloat = try c.decodeIfPresent(Int.self, forKey: .cashFloat)
        cashCounted = try c.decodeIfPresent(Int.self, forKey: .cashCounted)
        cashVariance = try c.decodeIfPresent(Int.self, forKey: .cashVariance)
        periodStartUtc = try c.decodeIfPresent(Date.self, forKey: .periodStartUtc)
        managerName = try c.decodeIfPresent(String.self, forKey: .managerName)
        details = try c.decodeIfPresent(ReportPrintData.self, forKey: .details)
    }

    /// Lignes de TVA triées par taux croissant (« 5.5 », « 10.0 », « 20.0 »).
    public var sortedVat: [(rate: String, amount: Money)] {
        vatBreakdown
            .map { (rate: $0.key, amount: $0.value) }
            .sorted { (Double($0.rate) ?? 0) < (Double($1.rate) ?? 0) }
    }

    public var sortedPayments: [(method: String, amount: Money)] {
        paymentTotals
            .map { (method: PaymentMethod.label(forServerName: $0.key), amount: $0.value) }
            .sorted { $0.method < $1.method }
    }
}

public struct FiscalChainBreak: Codable, Hashable, Sendable {
    public var sequenceNumber: Int
    public var reference: String
    public var kind: String

    public init(sequenceNumber: Int, reference: String, kind: String) {
        self.sequenceNumber = sequenceNumber
        self.reference = reference
        self.kind = kind
    }
}

public struct FiscalChainStatus: Codable, Hashable, Sendable {
    public var chain: String
    public var terminalId: String?
    public var checkedCount: Int
    public var legacyCount: Int?
    public var isValid: Bool
    public var `break`: FiscalChainBreak?

    public init(chain: String, terminalId: String? = nil, checkedCount: Int, legacyCount: Int? = nil, isValid: Bool, break: FiscalChainBreak? = nil) {
        self.chain = chain
        self.terminalId = terminalId
        self.checkedCount = checkedCount
        self.legacyCount = legacyCount
        self.isValid = isValid
        self.break = `break`
    }
}

public struct FiscalVerificationResult: Codable, Hashable, Sendable {
    public var isValid: Bool
    public var checkedAtUtc: Date
    public var chains: [FiscalChainStatus]

    public init(isValid: Bool, checkedAtUtc: Date, chains: [FiscalChainStatus]) {
        self.isValid = isValid
        self.checkedAtUtc = checkedAtUtc
        self.chains = chains
    }
}

public enum FiscalPeriodType: String, Codable, Hashable, Sendable, CaseIterable {
    case monthly = "monthly"
    case annual = "annual"

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let intVal = try? container.decode(Int.self) {
            switch intVal {
            case 1: self = .monthly
            case 2: self = .annual
            default: self = .monthly
            }
            return
        }
        let strVal = try container.decode(String.self).lowercased()
        if strVal == "annual" || strVal == "2" {
            self = .annual
        } else {
            self = .monthly
        }
    }
}

public struct FiscalPeriodClosure: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var terminalId: String
    public var periodType: FiscalPeriodType
    public var periodKey: String
    public var closureSequence: Int
    public var periodStartUtc: Date?
    public var periodEndUtc: Date?
    public var totalTtc: Money
    public var totalHt: Money
    public var totalTtcCents: Int?
    public var totalHtCents: Int?
    public var taxesSummaryJson: String?
    public var tenderTotalsJson: String?
    public var perpetualGrandTotal: Money
    public var perpetualGrandTotalCents: Int?
    public var dailyClosureCount: Int
    public var previousSignatureHash: String?
    public var signatureHash: String?
    public var sealedByUserId: UUID?
    public var sealedByUserName: String?
    public var createdAtUtc: Date
    public var printQueued: Bool?

    public init(
        id: UUID,
        terminalId: String,
        periodType: FiscalPeriodType,
        periodKey: String,
        closureSequence: Int,
        periodStartUtc: Date? = nil,
        periodEndUtc: Date? = nil,
        totalTtc: Money,
        totalHt: Money,
        totalTtcCents: Int? = nil,
        totalHtCents: Int? = nil,
        taxesSummaryJson: String? = nil,
        tenderTotalsJson: String? = nil,
        perpetualGrandTotal: Money,
        perpetualGrandTotalCents: Int? = nil,
        dailyClosureCount: Int,
        previousSignatureHash: String? = nil,
        signatureHash: String? = nil,
        sealedByUserId: UUID? = nil,
        sealedByUserName: String? = nil,
        createdAtUtc: Date,
        printQueued: Bool? = nil
    ) {
        self.id = id
        self.terminalId = terminalId
        self.periodType = periodType
        self.periodKey = periodKey
        self.closureSequence = closureSequence
        self.periodStartUtc = periodStartUtc
        self.periodEndUtc = periodEndUtc
        self.totalTtc = totalTtc
        self.totalHt = totalHt
        self.totalTtcCents = totalTtcCents
        self.totalHtCents = totalHtCents
        self.taxesSummaryJson = taxesSummaryJson
        self.tenderTotalsJson = tenderTotalsJson
        self.perpetualGrandTotal = perpetualGrandTotal
        self.perpetualGrandTotalCents = perpetualGrandTotalCents
        self.dailyClosureCount = dailyClosureCount
        self.previousSignatureHash = previousSignatureHash
        self.signatureHash = signatureHash
        self.sealedByUserId = sealedByUserId
        self.sealedByUserName = sealedByUserName
        self.createdAtUtc = createdAtUtc
        self.printQueued = printQueued
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        terminalId = try c.decode(String.self, forKey: .terminalId)
        periodType = try c.decode(FiscalPeriodType.self, forKey: .periodType)
        periodKey = try c.decode(String.self, forKey: .periodKey)
        closureSequence = try c.decode(Int.self, forKey: .closureSequence)
        periodStartUtc = try c.decodeIfPresent(Date.self, forKey: .periodStartUtc)
        periodEndUtc = try c.decodeIfPresent(Date.self, forKey: .periodEndUtc)
        totalTtc = try c.decodeIfPresent(Money.self, forKey: .totalTtc) ?? .zero
        totalHt = try c.decodeIfPresent(Money.self, forKey: .totalHt) ?? .zero
        totalTtcCents = try c.decodeIfPresent(Int.self, forKey: .totalTtcCents)
        totalHtCents = try c.decodeIfPresent(Int.self, forKey: .totalHtCents)
        taxesSummaryJson = try c.decodeIfPresent(String.self, forKey: .taxesSummaryJson)
        tenderTotalsJson = try c.decodeIfPresent(String.self, forKey: .tenderTotalsJson)
        perpetualGrandTotal = try c.decodeIfPresent(Money.self, forKey: .perpetualGrandTotal) ?? .zero
        perpetualGrandTotalCents = try c.decodeIfPresent(Int.self, forKey: .perpetualGrandTotalCents)
        dailyClosureCount = try c.decodeIfPresent(Int.self, forKey: .dailyClosureCount) ?? 0
        previousSignatureHash = try c.decodeIfPresent(String.self, forKey: .previousSignatureHash)
        signatureHash = try c.decodeIfPresent(String.self, forKey: .signatureHash)
        sealedByUserId = try c.decodeIfPresent(UUID.self, forKey: .sealedByUserId)
        sealedByUserName = try c.decodeIfPresent(String.self, forKey: .sealedByUserName)
        createdAtUtc = try c.decode(Date.self, forKey: .createdAtUtc)
        printQueued = try c.decodeIfPresent(Bool.self, forKey: .printQueued)
    }
}

public struct ReprintResult: Codable, Sendable, Equatable {
    public let printQueued: Bool
    public let duplicateNumber: Int

    public init(printQueued: Bool, duplicateNumber: Int) {
        self.printQueued = printQueued
        self.duplicateNumber = duplicateNumber
    }
}

public struct FiscalArchive: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var periodClosureId: UUID
    public var periodType: FiscalPeriodType
    public var periodKey: String
    public var fileName: String
    public var fileSha256: String
    public var fileSizeBytes: Int
    public var archiveSequence: Int
    public var previousSignatureHash: String
    public var signatureHash: String
    public var createdByUserId: UUID
    public var createdAtUtc: Date

    public init(
        id: UUID,
        periodClosureId: UUID,
        periodType: FiscalPeriodType,
        periodKey: String,
        fileName: String,
        fileSha256: String,
        fileSizeBytes: Int,
        archiveSequence: Int,
        previousSignatureHash: String,
        signatureHash: String,
        createdByUserId: UUID,
        createdAtUtc: Date
    ) {
        self.id = id
        self.periodClosureId = periodClosureId
        self.periodType = periodType
        self.periodKey = periodKey
        self.fileName = fileName
        self.fileSha256 = fileSha256
        self.fileSizeBytes = fileSizeBytes
        self.archiveSequence = archiveSequence
        self.previousSignatureHash = previousSignatureHash
        self.signatureHash = signatureHash
        self.createdByUserId = createdByUserId
        self.createdAtUtc = createdAtUtc
    }
}

public struct CreateArchiveRequest: Codable, Sendable {
    public let periodClosureId: UUID
    public init(periodClosureId: UUID) {
        self.periodClosureId = periodClosureId
    }
}

public struct ArchiveVerificationResult: Codable, Hashable, Sendable {
    public let isValid: Bool
    public let archiveId: UUID?
    public let reason: String?

    public init(isValid: Bool, archiveId: UUID? = nil, reason: String? = nil) {
        self.isValid = isValid
        self.archiveId = archiveId
        self.reason = reason
    }
}

// MARK: - Tableau de bord

public struct FinancialDashboard: Codable, Hashable, Sendable {
    public struct Kpis: Codable, Hashable, Sendable {
        public var totalSalesTtc: Money
        public var totalSalesHt: Money
        public var averageOrderTtc: Money
        public var averageCoverTtc: Money
        public var totalOrdersCount: Int
        public var totalCoversCount: Int

        public init(totalSalesTtc: Money = .zero, totalSalesHt: Money = .zero, averageOrderTtc: Money = .zero, averageCoverTtc: Money = .zero, totalOrdersCount: Int = 0, totalCoversCount: Int = 0) {
            self.totalSalesTtc = totalSalesTtc
            self.totalSalesHt = totalSalesHt
            self.averageOrderTtc = averageOrderTtc
            self.averageCoverTtc = averageCoverTtc
            self.totalOrdersCount = totalOrdersCount
            self.totalCoversCount = totalCoversCount
        }
    }

    public struct Service: Codable, Hashable, Sendable, Identifiable {
        public var serviceName: String
        public var salesTtc: Money
        public var ordersCount: Int
        public var coversCount: Int
        public var averageCoverTtc: Money
        public var id: String { serviceName }
    }

    public struct TopProduct: Codable, Hashable, Sendable, Identifiable {
        public var productId: UUID
        public var productName: String
        public var quantitySold: Int
        public var totalSalesTtc: Money
        public var percentageOfTotal: Double
        public var id: UUID { productId }
    }

    public struct StaffPerformance: Codable, Hashable, Sendable, Identifiable {
        public var serverName: String
        public var tablesServedCount: Int
        public var totalSalesTtc: Money
        public var averageTableTtc: Money
        public var id: String { serverName }
    }

    public struct PaymentShare: Codable, Hashable, Sendable, Identifiable {
        public var methodName: String
        public var totalAmount: Money
        public var transactionsCount: Int
        public var percentageOfTotal: Double
        public var id: String { methodName }
    }

    public var kpis: Kpis
    public var services: [Service]
    public var topProducts: [TopProduct]
    public var staffPerformance: [StaffPerformance]
    public var paymentMethods: [PaymentShare]

    public init(kpis: Kpis = Kpis(), services: [Service] = [], topProducts: [TopProduct] = [], staffPerformance: [StaffPerformance] = [], paymentMethods: [PaymentShare] = []) {
        self.kpis = kpis
        self.services = services
        self.topProducts = topProducts
        self.staffPerformance = staffPerformance
        self.paymentMethods = paymentMethods
    }
}

/// Un point de la courbe : une heure locale (période d'un jour, `label` = « 12 ») ou un jour (« 10-29 »).
public struct TakingsPoint: Codable, Hashable, Sendable, Identifiable {
    public var label: String
    public var current: Money
    public var compare: Money
    public var id: String { label }

    public init(label: String, current: Money, compare: Money) {
        self.label = label
        self.current = current
        self.compare = compare
    }
}

public struct CategoryTaking: Codable, Hashable, Sendable, Identifiable {
    public var name: String
    public var quantity: Int
    public var salesTtc: Money
    public var share: Double
    public var id: String { name }
}

public struct TakingsVatLine: Codable, Hashable, Sendable, Identifiable {
    public var ratePercent: Decimal
    public var baseHt: Money
    public var vat: Money
    public var id: Decimal { ratePercent }
}

public struct ServerTip: Codable, Hashable, Sendable, Identifiable {
    public var serverName: String
    public var tipsTtc: Money
    public var id: String { serverName }
}

/// Miroir de `TakingsReportDto` : encaissements d'une période comparés à une période de référence.
public struct TakingsReport: Codable, Hashable, Sendable {
    public var fromUtc: Date
    public var toUtc: Date
    /// `hour` (période d'un jour) ou `day`.
    public var granularity: String
    /// `lastWeek` ou `previous` : période de référence effectivement utilisée.
    public var compare: String
    public var totalTtc: Money
    public var compareTotalTtc: Money
    /// Période de référence cumulée jusqu'à la même heure.
    public var compareByNowTtc: Money
    public var covers: Int
    public var tablesTurned: Int
    public var spendPerCover: Money
    public var series: [TakingsPoint]
    public var paymentMethods: [FinancialDashboard.PaymentShare]
    public var staffPerformance: [FinancialDashboard.StaffPerformance]
    public var tipsTotalTtc: Money
    public var tipsByServer: [ServerTip]
    public var discountsTtc: Money
    public var compsTtc: Money
    public var voidsCount: Int
    public var voidsTtc: Money
    public var categories: [CategoryTaking]
    public var topProducts: [FinancialDashboard.TopProduct]
    public var vat: [TakingsVatLine]

    public init(fromUtc: Date, toUtc: Date, granularity: String = "hour", compare: String = "lastWeek", totalTtc: Money, compareTotalTtc: Money, compareByNowTtc: Money, covers: Int, tablesTurned: Int, spendPerCover: Money, series: [TakingsPoint], paymentMethods: [FinancialDashboard.PaymentShare] = [], staffPerformance: [FinancialDashboard.StaffPerformance] = [], tipsTotalTtc: Money = .zero, tipsByServer: [ServerTip] = [], discountsTtc: Money = .zero, compsTtc: Money = .zero, voidsCount: Int = 0, voidsTtc: Money = .zero, categories: [CategoryTaking] = [], topProducts: [FinancialDashboard.TopProduct] = [], vat: [TakingsVatLine] = []) {
        self.fromUtc = fromUtc
        self.toUtc = toUtc
        self.granularity = granularity
        self.compare = compare
        self.totalTtc = totalTtc
        self.compareTotalTtc = compareTotalTtc
        self.compareByNowTtc = compareByNowTtc
        self.covers = covers
        self.tablesTurned = tablesTurned
        self.spendPerCover = spendPerCover
        self.series = series
        self.paymentMethods = paymentMethods
        self.staffPerformance = staffPerformance
        self.tipsTotalTtc = tipsTotalTtc
        self.tipsByServer = tipsByServer
        self.discountsTtc = discountsTtc
        self.compsTtc = compsTtc
        self.voidsCount = voidsCount
        self.voidsTtc = voidsTtc
        self.categories = categories
        self.topProducts = topProducts
        self.vat = vat
    }

    /// Écart en % avec la période de référence à la même heure ; nil sans comparaison possible.
    public var deltaPercent: Int? {
        compareByNowTtc.cents > 0 ? Int(((Double(totalTtc.cents) / Double(compareByNowTtc.cents) - 1) * 100).rounded()) : nil
    }

    public var isHourly: Bool { granularity == "hour" }
}

/// Un reçu de la période. `isCredit` : avoir (annulation) ; `isCancelled` : reçu d'origine annulé par un avoir.
public struct TakingsReceipt: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var receiptNumber: String
    public var atUtc: Date
    public var tableNumber: String?
    public var serverName: String
    public var methods: [String]
    public var totalTtc: Money
    public var isCredit: Bool
    public var isCancelled: Bool

    public init(id: UUID = UUID(), receiptNumber: String, atUtc: Date, tableNumber: String? = nil, serverName: String, methods: [String] = [], totalTtc: Money, isCredit: Bool = false, isCancelled: Bool = false) {
        self.id = id
        self.receiptNumber = receiptNumber
        self.atUtc = atUtc
        self.tableNumber = tableNumber
        self.serverName = serverName
        self.methods = methods
        self.totalTtc = totalTtc
        self.isCredit = isCredit
        self.isCancelled = isCancelled
    }
}

/// Une écriture du journal technique (JET) du jour courant.
public struct JournalEntry: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var atUtc: Date
    public var eventType: String
    public var terminalId: String?
    public var operatorName: String?
    public var payloadJson: String

    public init(id: UUID = UUID(), atUtc: Date, eventType: String, terminalId: String? = nil, operatorName: String? = nil, payloadJson: String = "{}") {
        self.id = id
        self.atUtc = atUtc
        self.eventType = eventType
        self.terminalId = terminalId
        self.operatorName = operatorName
        self.payloadJson = payloadJson
    }

    /// Résumé court : opérateur, poste et premiers champs simples de la charge utile. `translate` rend le libellé d'une clé
    /// (`journal.field.<clé>`, `journal.doc.<valeur>`) ou nil ; l'opérateur et le poste, déjà en tête, ne sont pas répétés.
    public func summary(translate: (String) -> String? = { _ in nil }) -> String {
        var parts: [String] = []
        if let operatorName { parts.append(operatorName) }
        if let terminalId { parts.append(terminalId) }
        if let data = payloadJson.data(using: .utf8), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for (key, value) in object.sorted(by: { $0.key < $1.key }) where parts.count < 5 {
                let name = key.prefix(1).lowercased() + key.dropFirst()
                if value is NSNull || value is [Any] || value is [String: Any] || ["operatorName", "operatorId", "terminalId"].contains(name) { continue }
                let text = name == "documentType" ? translate("journal.doc.\(value)") ?? "\(value)" : "\(value)"
                parts.append("\(translate("journal.field.\(name)") ?? key) : \(text)")
            }
        }
        return parts.joined(separator: " · ")
    }
}

public enum DashboardRange: String, CaseIterable, Identifiable, Sendable {
    case today, yesterday, week, month
    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .today: L10n.string("admin.dash_today")
        case .yesterday: L10n.string("admin.dash_yesterday")
        case .week: L10n.string("admin.dash_week")
        case .month: L10n.string("admin.dash_month")
        }
    }

    public func interval(now: Date = Date(), calendar: Calendar = .current) -> (from: Date, to: Date) {
        let startOfToday = calendar.startOfDay(for: now)
        switch self {
        case .today:
            return (startOfToday, now)
        case .yesterday:
            let start = calendar.date(byAdding: .day, value: -1, to: startOfToday)!
            return (start, startOfToday.addingTimeInterval(-0.001))
        case .week:
            return (calendar.date(byAdding: .day, value: -7, to: startOfToday)!, now)
        case .month:
            return (calendar.date(byAdding: .day, value: -30, to: startOfToday)!, now)
        }
    }
}

// MARK: - Personnel & imprimantes

public struct StaffMember: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var role: UserRole
    public var isActive: Bool

    public init(id: UUID = UUID(), name: String, role: UserRole, isActive: Bool = true) {
        self.id = id
        self.name = name
        self.role = role
        self.isActive = isActive
    }
}

/// Transport d'une imprimante du mode autonome ; le serveur .NET ne connaît que `lan`.
public enum PrinterTransportKind: String, Codable, Sendable { case lan, star, epson }

public struct Printer: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var ipAddress: String
    public var port: Int
    public var paperWidthMm: Int
    public var openCashDrawerOnReceipt: Bool
    public var assignedStationIds: [String]
    public var isActive: Bool
    public var textMode: Bool
    public var transport: PrinterTransportKind
    public var deviceIdentifier: String?

    enum CodingKeys: String, CodingKey {
        case id, name, ipAddress, port, paperWidthMm, openCashDrawerOnReceipt, assignedStationIds, isActive, textMode, transport, deviceIdentifier
    }

    public init(id: UUID = UUID(), name: String, ipAddress: String, port: Int = 9100, paperWidthMm: Int = 80, openCashDrawerOnReceipt: Bool = false, assignedStationIds: [String] = [], isActive: Bool = true, textMode: Bool = false, transport: PrinterTransportKind = .lan, deviceIdentifier: String? = nil) {
        self.id = id
        self.name = name
        self.ipAddress = ipAddress
        self.port = port
        self.paperWidthMm = paperWidthMm
        self.openCashDrawerOnReceipt = openCashDrawerOnReceipt
        self.assignedStationIds = assignedStationIds
        self.isActive = isActive
        self.textMode = textMode
        self.transport = transport
        self.deviceIdentifier = deviceIdentifier
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        ipAddress = try c.decode(String.self, forKey: .ipAddress)
        port = try c.decode(Int.self, forKey: .port)
        paperWidthMm = try c.decode(Int.self, forKey: .paperWidthMm)
        openCashDrawerOnReceipt = try c.decode(Bool.self, forKey: .openCashDrawerOnReceipt)
        assignedStationIds = try c.decode([String].self, forKey: .assignedStationIds)
        isActive = try c.decode(Bool.self, forKey: .isActive)
        textMode = try c.decodeIfPresent(Bool.self, forKey: .textMode) ?? false
        transport = try c.decodeIfPresent(PrinterTransportKind.self, forKey: .transport) ?? .lan
        deviceIdentifier = try c.decodeIfPresent(String.self, forKey: .deviceIdentifier)
    }

    /// `transport` et `deviceIdentifier` ne sont écrits que s'ils ne sont pas par défaut : le corps envoyé au serveur .NET reste inchangé.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(ipAddress, forKey: .ipAddress)
        try c.encode(port, forKey: .port)
        try c.encode(paperWidthMm, forKey: .paperWidthMm)
        try c.encode(openCashDrawerOnReceipt, forKey: .openCashDrawerOnReceipt)
        try c.encode(assignedStationIds, forKey: .assignedStationIds)
        try c.encode(isActive, forKey: .isActive)
        try c.encode(textMode, forKey: .textMode)
        if transport != .lan { try c.encode(transport, forKey: .transport) }
        try c.encodeIfPresent(deviceIdentifier, forKey: .deviceIdentifier)
    }
}

/// État d'une imprimante (`GET /api/printers/status`). `isOnline` nil = aucun envoi depuis le démarrage du serveur.
public struct PrinterStatus: Codable, Identifiable, Hashable, Sendable {
    public var printerId: UUID
    public var name: String
    public var isActive: Bool
    public var isOnline: Bool?
    public var sinceUtc: Date?
    public var pendingCount: Int
    public var failedCount: Int
    public var id: UUID { printerId }

    public init(printerId: UUID, name: String, isActive: Bool = true, isOnline: Bool? = nil, sinceUtc: Date? = nil, pendingCount: Int = 0, failedCount: Int = 0) {
        self.printerId = printerId
        self.name = name
        self.isActive = isActive
        self.isOnline = isOnline
        self.sinceUtc = sinceUtc
        self.pendingCount = pendingCount
        self.failedCount = failedCount
    }
}

/// Impression en file (`GET /api/printers/{id}/jobs`). `kind` : PickupVoucher/Receipt/KitchenTicket ; `status` : Pending/Sent/Failed/Cancelled.
public struct PrintJobInfo: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var printerId: UUID
    public var kind: String
    public var status: String
    public var attempts: Int
    public var createdAtUtc: Date
    public var sentAtUtc: Date?
    public var lastError: String?
    /// Duplicata n°N d'un document déjà imprimé (nil pour une impression d'origine).
    public var duplicateNumber: Int?
    public var duplicateOfDocumentId: UUID?

    public init(id: UUID = UUID(), printerId: UUID, kind: String, status: String, attempts: Int = 0, createdAtUtc: Date = Date(), sentAtUtc: Date? = nil, lastError: String? = nil, duplicateNumber: Int? = nil, duplicateOfDocumentId: UUID? = nil) {
        self.id = id
        self.printerId = printerId
        self.kind = kind
        self.status = status
        self.attempts = attempts
        self.createdAtUtc = createdAtUtc
        self.sentAtUtc = sentAtUtc
        self.lastError = lastError
        self.duplicateNumber = duplicateNumber
        self.duplicateOfDocumentId = duplicateOfDocumentId
    }
}

public struct TestPrintResult: Codable, Hashable, Sendable {
    public var success: Bool
    public var message: String
}

// MARK: - Réseau

public struct NetworkInfo: Codable, Hashable, Sendable {
    public var hostName: String?
    public var primaryIp: String?
    public var ipAddresses: [String]?
    public var port: Int?
    public var serverName: String?
    public var status: String?
    public var version: String?
}

public struct SyncStatus: Codable, Hashable, Sendable {
    public var totalMessages: Int
    public var completedMessages: Int
    public var pendingMessages: Int
    public var status: String?
    public var lastSyncUtc: Date?
}

/// Réglages restaurant (`GET/PUT /api/settings`), gérés par le back-office. `receiptLanguage` : `en`/`fr`/`ar`.
public struct RestaurantSettings: Codable, Hashable, Sendable {
    public var receiptLanguage: String
    public var kitchenTicketLanguage: String
    public var companyName: String?
    public var addressLines: String?
    public var siret: String?
    public var vatNumber: String?
    public var certificateNumber: String?
    public var fiscalYearStartMonth: Int?
    public var fiscalYearStartDay: Int?

    public init(
        receiptLanguage: String,
        kitchenTicketLanguage: String? = nil,
        companyName: String? = nil,
        addressLines: String? = nil,
        siret: String? = nil,
        vatNumber: String? = nil,
        certificateNumber: String? = nil,
        fiscalYearStartMonth: Int? = nil,
        fiscalYearStartDay: Int? = nil
    ) {
        self.receiptLanguage = receiptLanguage
        self.kitchenTicketLanguage = kitchenTicketLanguage ?? receiptLanguage
        self.companyName = companyName
        self.addressLines = addressLines
        self.siret = siret
        self.vatNumber = vatNumber
        self.certificateNumber = certificateNumber
        self.fiscalYearStartMonth = fiscalYearStartMonth
        self.fiscalYearStartDay = fiscalYearStartDay
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        receiptLanguage = try c.decode(String.self, forKey: .receiptLanguage)
        kitchenTicketLanguage = try c.decodeIfPresent(String.self, forKey: .kitchenTicketLanguage) ?? receiptLanguage
        companyName = try c.decodeIfPresent(String.self, forKey: .companyName)
        addressLines = try c.decodeIfPresent(String.self, forKey: .addressLines)
        siret = try c.decodeIfPresent(String.self, forKey: .siret)
        vatNumber = try c.decodeIfPresent(String.self, forKey: .vatNumber)
        certificateNumber = try c.decodeIfPresent(String.self, forKey: .certificateNumber)
        fiscalYearStartMonth = try c.decodeIfPresent(Int.self, forKey: .fiscalYearStartMonth)
        fiscalYearStartDay = try c.decodeIfPresent(Int.self, forKey: .fiscalYearStartDay)
    }
}

// MARK: - Happy Hour

public struct HappyHourWindow: Codable, Hashable, Sendable {
    public var startTime: String?
    public var endTime: String?
    public var remainingMinutes: Int
}

public struct HappyHourStatus: Codable, Hashable, Sendable {
    public var isActive: Bool
    public var isOverride: Bool
    public var activeScheduleName: String?
    public var activeScheduleId: UUID?
    public var appliesToTakeaway: Bool
    public var currentWindow: HappyHourWindow?

    public init(isActive: Bool = false, isOverride: Bool = false, activeScheduleName: String? = nil, activeScheduleId: UUID? = nil, appliesToTakeaway: Bool = false, currentWindow: HappyHourWindow? = nil) {
        self.isActive = isActive
        self.isOverride = isOverride
        self.activeScheduleName = activeScheduleName
        self.activeScheduleId = activeScheduleId
        self.appliesToTakeaway = appliesToTakeaway
        self.currentWindow = currentWindow
    }

    public static let inactive = HappyHourStatus()
}

public struct HappyHourPrice: Codable, Hashable, Sendable {
    public var productId: UUID
    public var productName: String?
    public var standardPrice: Money
    public var happyHourPrice: Money
    public var ruleType: String?

    public init(productId: UUID, productName: String? = nil, standardPrice: Money, happyHourPrice: Money, ruleType: String? = nil) {
        self.productId = productId
        self.productName = productName
        self.standardPrice = standardPrice
        self.happyHourPrice = happyHourPrice
        self.ruleType = ruleType
    }
}

public struct HappyHourPricingTable: Codable, Hashable, Sendable {
    public var isActive: Bool
    public var items: [HappyHourPrice]

    public init(isActive: Bool, items: [HappyHourPrice]) {
        self.isActive = isActive
        self.items = items
    }
}

public struct HappyHourRule: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID?
    public var targetType: HappyHourTargetType
    public var targetId: String
    public var targetName: String
    public var pricingMode: HappyHourPricingMode
    public var fixedPrice: Money?
    public var discountPercent: Decimal?

    public init(id: UUID? = UUID(), targetType: HappyHourTargetType, targetId: String, targetName: String, pricingMode: HappyHourPricingMode, fixedPrice: Money? = nil, discountPercent: Decimal? = nil) {
        self.id = id
        self.targetType = targetType
        self.targetId = targetId
        self.targetName = targetName
        self.pricingMode = pricingMode
        self.fixedPrice = fixedPrice
        self.discountPercent = discountPercent
    }

    public var valueLabel: String {
        if let fixedPrice { return fixedPrice.formatted }
        if let discountPercent { return "-\(discountPercent)%" }
        return "—"
    }
}

public struct HappyHourSchedule: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID?
    public var name: String
    /// 0 = dimanche … 6 = samedi (`System.DayOfWeek`).
    public var daysOfWeek: [Int]
    public var startTime: String
    public var endTime: String
    public var isActive: Bool
    public var appliesToTakeaway: Bool
    public var priority: Int
    public var priceRules: [HappyHourRule]

    public init(id: UUID? = nil, name: String, daysOfWeek: [Int], startTime: String, endTime: String, isActive: Bool = true, appliesToTakeaway: Bool = false, priority: Int = 1, priceRules: [HappyHourRule] = []) {
        self.id = id
        self.name = name
        self.daysOfWeek = daysOfWeek
        self.startTime = startTime
        self.endTime = endTime
        self.isActive = isActive
        self.appliesToTakeaway = appliesToTakeaway
        self.priority = priority
        self.priceRules = priceRules
    }

    public static let dayLabels = ["Dim", "Lun", "Mar", "Mer", "Jeu", "Ven", "Sam"]

    public var daysLabel: String {
        daysOfWeek.sorted { ($0 + 6) % 7 < ($1 + 6) % 7 }
            .map { HappyHourSchedule.dayLabels[safe: $0] ?? "\($0)" }
            .joined(separator: ", ")
    }
}

public struct BatchPriceRulesRequest: Codable, Hashable, Sendable {
    public var targetType: HappyHourTargetType
    public var targetIds: [String]
    public var pricingMode: HappyHourPricingMode
    public var fixedPrice: Money?
    public var discountPercent: Decimal?

    public init(targetType: HappyHourTargetType, targetIds: [String], pricingMode: HappyHourPricingMode, fixedPrice: Money?, discountPercent: Decimal?) {
        self.targetType = targetType
        self.targetIds = targetIds
        self.pricingMode = pricingMode
        self.fixedPrice = fixedPrice
        self.discountPercent = discountPercent
    }
}

public extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
