import Foundation

// Entrées des constructeurs de tickets. Les membres (camelCase) reprennent les `input`
// de la fixture `ticket_document_reference.json`, générée par le .NET.

struct TicketSettings: Codable, Equatable, Sendable {
    var companyName: String
    var addressLines: String
    var siret: String
    var vatNumber: String
    var certificateNumber: String?
}

struct TicketOrderItem: Codable, Equatable, Sendable {
    var quantity: Int
    var productName: String
    var productId: UUID?
    var totalTtcCents: Int
    var selectedModifiers: [String]
    var course: CourseType
}

struct TicketOrder: Codable, Equatable, Sendable {
    var destination: OrderDestination
    var tableNumber: String
    var pickupNumber: String?
    var pickupBuzzer: String?
    var items: [TicketOrderItem]
}

struct TicketReceipt: Codable, Equatable, Sendable {
    var receiptNumber: String
    var createdAtUtc: Date
    var terminalId: String
    var totalTtcCents: Int
    var totalHtCents: Int
    var taxBreakdownJson: String
    var signatureHash: String
    /// Version 2 : en-tête (`ReceiptContext`) et lignes figés à l'encaissement ; absents d'un reçu version 1.
    var hashVersion: Int?
    var contextJson: String?
    var lines: [TicketReceiptLine]?
    /// HT par taux (`{"10":909}`) ; absent des premiers reçus : la ventilation n'imprime alors que la TVA.
    var htBreakdownJson: String? = nil
    var tenders: [TicketTender]? = nil

    var context: ReceiptContext? { contextJson.flatMap { try? JSONDecoder().decode(ReceiptContext.self, from: Data($0.utf8)) } }
}

/// Règlement imprimé (`PaymentTenders`) ; `method` = valeur de `PaymentMethod`.
struct TicketTender: Codable, Equatable, Sendable {
    var method: Int
    var amountCents: Int
    var changeCents: Int
}

/// Ligne figée imprimée ; le taux est une chaîne décimale.
struct TicketReceiptLine: Codable, Equatable, Sendable {
    var lineNumber: Int
    var label: String
    var details: String
    var quantity: Int
    var unitPriceCents: Int
    var taxRatePercent: String
    var lineTtcCents: Int
    var coveredTtcCents: Int
    /// Paiement par article (version 3) : unités choisies (0 sinon) et convives qui les partagent.
    var paidQuantity = 0
    var sharedBy = 1
    /// Remise figée de la ligne : pourcentage (chaîne décimale), montant TTC, offert.
    var discountPercent = "0"
    var discountAmountCents = 0
    var isComp = false
}

struct TicketKitchenItem: Codable, Equatable, Sendable {
    var quantity: Int
    var productName: String
    var productId: UUID?
    var modifiersSummary: String?
    var kitchenComment: String?
    var seatNumber: Int?
}

/// Allergènes d'un plat tels que déclarés au catalogue ; `declared` faux = « non renseignés » (≠ « aucun »).
struct TicketProductAllergens: Codable, Equatable, Sendable {
    var declared: Bool
    var mask: Int
}

/// Option « allergènes sur le ticket de cuisine » : par produit (identifiant en texte, comme le JSON du .NET) et mention légale facultative.
struct TicketKitchenAllergens: Codable, Equatable, Sendable {
    var byProduct: [String: TicketProductAllergens]
    var disclaimer: String?
}

/// Ligne envoyée en cuisine puis annulée (copie de l'`OrderLineVoid` du .NET utile au bon d'annulation).
struct TicketVoidLine: Codable, Equatable, Sendable {
    var productName: String
    var quantity: Int
    var modifiersSummary: String?
    var kitchenComment: String?
    var reason: String
    var serverName: String
    var tableNumber: String
    var voidedAtUtc: Date
}

struct TicketKitchen: Codable, Equatable, Sendable {
    var serverName: String
    var coversCount: Int
    var dispatchedAtUtc: Date
    var items: [TicketKitchenItem]
}

/// Le taux est une chaîne décimale dans le JSON (`{"rate":"5.5","cents":123}`).
struct TicketRateAmount: Codable, Equatable, Sendable {
    var rate: Decimal
    var cents: Int

    init(rate: Decimal, cents: Int) {
        self.rate = rate
        self.cents = cents
    }

    private enum Keys: String, CodingKey { case rate, cents }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        let text = try c.decode(String.self, forKey: .rate)
        guard let value = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")) else {
            throw DecodingError.dataCorruptedError(forKey: .rate, in: c, debugDescription: "Taux invalide : \(text)")
        }
        rate = value
        cents = try c.decode(Int.self, forKey: .cents)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(rate.description, forKey: .rate)
        try c.encode(cents, forKey: .cents)
    }
}

struct TicketMethodAmount: Codable, Equatable, Sendable {
    var method: Int
    var cents: Int
}

struct TicketReportSummary: Codable, Equatable, Sendable {
    var terminalId: String
    var periodStartUtc: Date?
    var periodEndUtc: Date
    var totalSalesTtcCents: Int
    var totalSalesHtCents: Int
    var receiptCount: Int
    var vatBreakdownCents: [TicketRateAmount]
    var paymentTotalsCents: [TicketMethodAmount]
    var perpetualGrandTotalCents: Int
}

struct TicketDailyClosure: Codable, Equatable, Sendable {
    var terminalId: String
    var closureSequence: Int
    var totalSalesTtcCents: Int
    var totalSalesHtCents: Int
    var receiptCount: Int
    var vatBreakdownCents: [TicketRateAmount]
    var paymentTotalsCents: [TicketMethodAmount]
    var perpetualGrandTotalCents: Int
    var signatureHash: String
    var closedAtUtc: Date
    var periodStartUtc: Date?
    var sealedByUserName: String
    var fiscalYearTotalCents: Int?
}

struct TicketPeriodClosure: Codable, Equatable, Sendable {
    var terminalId: String
    var isMonthly: Bool
    var periodKey: String
    var closureSequence: Int
    var periodStartUtc: Date?
    var periodEndUtc: Date
    var totalTtcCents: Int
    var totalHtCents: Int
    var taxesSummaryJson: String
    var tenderTotalsJson: String
    var perpetualGrandTotalCents: Int
    var dailyClosureCount: Int
    var signatureHash: String
    var sealedByUserName: String
}

public struct ReportItemLine: Codable, Hashable, Sendable {
    public var productName: String
    public var quantity: Int
    public var totalTtcCents: Int
}

public struct ReportCategoryGroup: Codable, Hashable, Sendable {
    public var categoryName: String?
    public var items: [ReportItemLine]
    public var subtotalTtcCents: Int
}

public struct ReportTipLine: Codable, Hashable, Sendable {
    public var serverName: String?
    public var tipCents: Int
}

/// Remises, offerts et annulations (avoirs) de la période ; informatif, comme le reste de `ReportPrintData`.
public struct ReportActivity: Codable, Hashable, Sendable {
    public var discountsCents: Int
    public var compsCents: Int
    public var voidCount: Int
    public var voidCents: Int
    /// Ventes au paiement fictif (TPE simulateur, compte de test), comprises dans les totaux ; `nil` = serveur antérieur.
    public var simulationCount: Int?
    public var simulationCents: Int?
}

/// Dernier comptage de caisse de la période (fond, compté, écart).
public struct ReportCash: Codable, Hashable, Sendable {
    public var floatCents: Int
    public var countedCents: Int
    public var varianceCents: Int
}

public struct ReportPrintData: Codable, Hashable, Sendable {
    public var categories: [ReportCategoryGroup]
    public var tips: [ReportTipLine]
    public var totalTipsCents: Int
    public var hasGlobalDiscount: Bool
    public var activity: ReportActivity?
    public var cash: ReportCash?
    public static let empty = ReportPrintData(categories: [], tips: [], totalTipsCents: 0, hasGlobalDiscount: false)
}
