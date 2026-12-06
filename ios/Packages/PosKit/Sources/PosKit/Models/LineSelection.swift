import Foundation

/// Une ligne choisie pour un paiement par article : `quantity` unités (1 à la quantité de la ligne) partagées entre `sharedBy` convives (1 à 12).
/// Miroir de `ReceiptLineSelection` (.NET) et de `LineSelectionRequest` (API).
public struct LineSelection: Codable, Hashable, Sendable {
    public static let maxSharedBy = 12

    public let orderItemId: UUID
    public let quantity: Int
    public let sharedBy: Int

    public init(orderItemId: UUID, quantity: Int, sharedBy: Int) {
        self.orderItemId = orderItemId
        self.quantity = quantity
        self.sharedBy = sharedBy
    }
}

/// Sélection refusée (`LineSelectionException` .NET) : codes `invalid_selection`, `line_exhausted` (409), `amount_mismatch`.
public enum LineSelectionError: Error, Equatable, Sendable {
    case invalidSelection
    case lineExhausted
    case amountMismatch

    public var code: String {
        switch self {
        case .invalidSelection: "invalid_selection"
        case .lineExhausted: "line_exhausted"
        case .amountMismatch: "amount_mismatch"
        }
    }
}

/// Montant d'une sélection : total et part de chaque ligne (centimes TTC).
public struct SelectionQuote: Equatable, Sendable {
    public let totalCents: Int
    public let amountByItem: [UUID: Int]
}
