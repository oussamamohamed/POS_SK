import Foundation

extension LocalOrderStatus {
    /// Une commande ouverte, envoyée en cuisine ou en attente d'addition peut encore être modifiée ; réglée ou annulée, non.
    var isModifiable: Bool { self == .open || self == .sentToKitchen || self == .billRequested }
}

extension APIError {
    /// Opération refusée parce que la commande est déjà réglée ou annulée.
    static let localOrderClosed = APIError.server(status: 409, message: "Commande déjà réglée ou annulée.")
    /// Encaissement refusé tant que la commande est en attente (elle doit d'abord être rappelée).
    static let localOrderHeld = APIError.server(status: 409, message: "Commande en attente : rappelez-la avant de l'encaisser.")
    /// La note est figée dès qu'un reçu actif existe : ses lignes sont signées (`order_locked_by_receipt` côté .NET).
    static let localOrderLockedByReceipt = APIError.server(status: 409, message: "Un reçu existe déjà sur cette commande : fusion, remise, gratuité et changement sur place / à emporter sont impossibles.")
}

extension LocalOrderRepository {
    func status(of id: UUID) throws -> LocalOrderStatus? {
        try db.query("SELECT Status FROM Orders WHERE Id = ?", [.uuid(id)]).first?.int("Status").flatMap { LocalOrderStatus(rawValue: $0) }
    }

    func tipCents(of id: UUID) throws -> Int {
        try db.query("SELECT TipAmount FROM Orders WHERE Id = ?", [.uuid(id)]).first?.int("TipAmount") ?? 0
    }

    /// Vente comptoir sans opérateur : attribuée à celui qui encaisse (pourboire du rapport), comme `CounterSaleEndpoints` du .NET.
    func claimOperatorIfUnknown(orderId: UUID, operatorId: UUID) throws {
        try db.run("UPDATE Orders SET OperatorId = ? WHERE Id = ? AND OperatorId = ?", [.uuid(operatorId), .uuid(orderId), .uuid(localNoOperator)])
    }

    func setTip(orderId: UUID, cents: Int) throws {
        try db.run("UPDATE Orders SET TipAmount = ? WHERE Id = ?", [.integer(cents), .uuid(orderId)])
    }

    /// Numéro de retrait, bip et destination d'une vente au comptoir.
    func setPickup(orderId: UUID, number: String, buzzer: String?, destination: OrderDestination) throws {
        try db.run(
            "UPDATE Orders SET PickupNumber = ?, PickupBuzzer = ?, Destination = ? WHERE Id = ?",
            [.text(number), .string(buzzer), .integer(destination.rawValue), .uuid(orderId)]
        )
    }

    /// Lignes payables en titres-restaurant (`OrderItems.IsFoodVoucherEligible`).
    func foodVoucherEligibleLineIds(orderId: UUID) throws -> Set<UUID> {
        Set(try db.query("SELECT Id FROM OrderItems WHERE OrderId = ? AND IsFoodVoucherEligible = 1", [.uuid(orderId)]).compactMap { $0.uuid("Id") })
    }
}
