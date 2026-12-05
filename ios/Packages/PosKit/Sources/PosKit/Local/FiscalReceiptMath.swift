import Foundation

struct FiscalReceiptAmounts: Equatable {
    let ttcCents: Int
    let htCents: Int
    let taxBreakdownJson: String
    /// HT par taux en centimes, mêmes clés et même ordre que `taxBreakdownJson`. Colonne `HtBreakdownJson`, NON signée (hors hash).
    let htBreakdownJson: String?
    /// Toutes les lignes de la commande, avec la part payée par ce reçu : Σ couverts = TTC et HT du reçu.
    var lines: [ReceiptLineAmounts] = []
}

/// Ligne figée d'un reçu (`ReceiptLineDraft` .NET). `line*` : net de la ligne entière ; `covered*` : part de ce reçu.
struct ReceiptLineAmounts: Equatable {
    let lineNumber: Int
    let orderItemId: UUID
    let label: String
    let details: String
    let quantity: Int
    let unitPriceCents: Int
    let discountPercent: Decimal
    let isComp: Bool
    let taxRatePercent: Decimal
    let lineTtcCents: Int
    let lineHtCents: Int
    let coveredTtcCents: Int
    let coveredHtCents: Int

    /// Ligne d'un reçu d'annulation : quantités et montants changent de signe, le prix unitaire reste.
    var negated: ReceiptLineAmounts {
        ReceiptLineAmounts(
            lineNumber: lineNumber, orderItemId: orderItemId, label: label, details: details, quantity: -quantity, unitPriceCents: unitPriceCents,
            discountPercent: discountPercent, isComp: isComp, taxRatePercent: taxRatePercent, lineTtcCents: -lineTtcCents,
            lineHtCents: -lineHtCents, coveredTtcCents: -coveredTtcCents, coveredHtCents: -coveredHtCents
        )
    }
}

/// Montants d'un reçu : même règle que `ReceiptTaxCalculator` (.NET). La TVA et le HT viennent de la ventilation de la commande par
/// taux effectif (`OrderMath.totals`) ; la part de chaque taux est répartie sur ses lignes, puis le montant du reçu sur ce qui reste à
/// couvrir de chaque ligne (plus fort reste) ; les taux se déduisent des lignes.
/// Le HT par taux (`HtBreakdownJson`) vient de la même répartition : Σ HT par taux = HT du reçu.
/// Corriger une de ces règles se fait des deux côtés (voir `CLAUDE.md`).
enum FiscalReceiptMath {
    /// - Parameters:
    ///   - totalPaidCents: somme des règlements de ce reçu (pourboire compris, rendu monnaie exclu).
    ///   - tipCents: pourboire enregistré sur la commande.
    ///   - priorFiscalTtcCents: TTC des reçus antérieurs de la commande, hors annulations et hors reçus annulés.
    ///   - coveredByItem: TTC déjà couvert par ligne de commande, sur les reçus actifs.
    static func amounts(
        order: ActiveOrder, totalPaidCents: Int, tipCents: Int, priorFiscalTtcCents: Int, coveredByItem: [UUID: Int] = [:]
    ) -> FiscalReceiptAmounts {
        let cart = order.lines.map(CartLine.init(serverLine:))
        let totals = OrderMath.totals(lines: cart, destination: order.destination, discount: order.globalDiscount)
        let orderTtc = totals.totalTtc.cents
        let hasTip = tipCents > 0
        // Montant fiscal du reçu : jamais le pourboire ; avec pourboire il est borné au TTC restant après les reçus antérieurs.
        let fiscalPaid = hasTip ? min(totalPaidCents, max(0, orderTtc - priorFiscalTtcCents)) : totalPaidCents
        let paid = min(max(fiscalPaid, 0), orderTtc)
        let rates = cart.map { OrderMath.effectiveTaxRate($0, destination: order.destination) }
        let byRate = totals.vatLines.map { vatLine in cart.indices.filter { rates[$0] == vatLine.ratePercent } }

        var nets = [Int](repeating: 0, count: cart.count)
        for (vatLine, members) in zip(totals.vatLines, byRate) {
            spread(into: &nets, members, total: vatLine.ttc.cents, weights: members.map { OrderMath.lineTotal(cart[$0]).cents })
        }
        let remaining = cart.indices.map { max(0, nets[$0] - (coveredByItem[order.lines[$0].lineId] ?? 0)) }
        var covered = OrderMath.allocate(total: paid, weights: remaining)
        // Couverture antérieure supérieure au reste : le reçu reste entièrement porté par des lignes.
        let shortfall = paid - covered.reduce(0, +)
        if shortfall > 0 {
            for (index, extra) in OrderMath.allocate(total: shortfall, weights: nets).enumerated() { covered[index] += extra }
        }

        var htCents = 0
        var coveredHt = [Int](repeating: 0, count: cart.count)
        var entries: [String] = []
        var htEntries: [String] = []
        for (line, members) in zip(totals.vatLines, byRate) {
            let share = members.reduce(0) { $0 + covered[$1] }
            let parts = OrderMath.split(ttc: Money(cents: share), ratePercent: line.ratePercent)
            spread(into: &coveredHt, members, total: parts.ht.cents, weights: members.map { covered[$0] })
            htCents += parts.ht.cents
            entries.append("\"\(line.ratePercent)\":\(parts.vat.cents)")
            htEntries.append("\"\(line.ratePercent)\":\(parts.ht.cents)")
        }
        let lines = cart.indices.map { index in
            let item = order.lines[index]
            return ReceiptLineAmounts(
                lineNumber: index + 1, orderItemId: item.lineId, label: item.productName,
                details: item.modifiersSummary.joined(separator: ", "), quantity: item.quantity,
                unitPriceCents: cart[index].effectiveUnitPrice.cents, discountPercent: item.discountPercent, isComp: item.isComp,
                taxRatePercent: rates[index], lineTtcCents: nets[index],
                lineHtCents: OrderMath.split(ttc: Money(cents: nets[index]), ratePercent: rates[index]).ht.cents,
                coveredTtcCents: covered[index], coveredHtCents: coveredHt[index]
            )
        }
        return FiscalReceiptAmounts(
            ttcCents: paid, htCents: htCents, taxBreakdownJson: "{" + entries.joined(separator: ",") + "}",
            htBreakdownJson: "{" + htEntries.joined(separator: ",") + "}", lines: lines
        )
    }

    private static func spread(into target: inout [Int], _ indices: [Int], total: Int, weights: [Int]) {
        for (index, share) in zip(indices, OrderMath.allocate(total: total, weights: weights)) { target[index] = share }
    }

    /// Annulation : toutes les valeurs du JSON de TVA (ou de HT par taux) changent de signe, clés et ordre inchangés.
    static func negatedTaxJson(_ json: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: "\"([^\"]+)\":(-?[0-9]+)") else { return json }
        let range = NSRange(json.startIndex..., in: json)
        let pairs = regex.matches(in: json, range: range).compactMap { match -> String? in
            guard let keyRange = Range(match.range(at: 1), in: json), let valueRange = Range(match.range(at: 2), in: json),
                  let value = Int(json[valueRange]) else { return nil }
            return "\"\(json[keyRange])\":\(-value)"
        }
        return "{" + pairs.joined(separator: ",") + "}"
    }
}
