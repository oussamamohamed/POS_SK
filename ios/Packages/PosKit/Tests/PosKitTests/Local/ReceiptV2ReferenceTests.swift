import Foundation
import Testing
@testable import PosKit

@Suite("Reçu version 2 : parité des lignes figées avec ReceiptTaxCalculator (.NET)")
struct ReceiptV2ReferenceTests {
    struct Reference: Decodable {
        struct Line: Decodable {
            let id: UUID
            let name: String
            let unitPriceCents: Int
            let quantity: Int
            let taxRatePercent: String
            let takeawayRatePercent: String?
            let discountPercent: String
            let isComp: Bool
            let modifiersExtraCents: Int
            let modifiers: [String]
        }
        struct Frozen: Decodable {
            let lineNumber: Int
            let orderItemId: UUID
            let label: String
            let details: String
            let quantity: Int
            let unitPriceCents: Int
            let discountPercent: String
            let isComp: Bool
            let taxRatePercent: String
            let lineTtcCents: Int
            let lineHtCents: Int
            let coveredTtcCents: Int
            let coveredHtCents: Int
        }
        struct Receipt: Decodable {
            let paidCents: Int
            let totalTtcCents: Int
            let totalHtCents: Int
            let taxBreakdownJson: String
            let htBreakdownJson: String
            let lines: [Frozen]
        }
        struct Scenario: Decodable {
            let name: String
            let destination: Int
            let globalDiscountType: Int?
            let globalDiscountValue: String
            let lines: [Line]
            let receipts: [Receipt]
        }
        let scenarios: [Scenario]
    }

    static func decimal(_ text: String) throws -> Decimal {
        try #require(Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")))
    }

    static func order(_ s: Reference.Scenario) throws -> ActiveOrder {
        let lines = try s.lines.map { l in
            OrderLine(
                lineId: l.id, productId: UUID(), productName: l.name, quantity: l.quantity, unitPrice: Money(cents: l.unitPriceCents),
                taxRatePercent: try decimal(l.taxRatePercent), isDispatched: true, modifiersSummary: l.modifiers, isComp: l.isComp,
                discountPercent: try decimal(l.discountPercent), modifiersPriceExtra: Money(cents: l.modifiersExtraCents),
                taxRateTakeawayPercent: try l.takeawayRatePercent.map(decimal)
            )
        }
        return ActiveOrder(
            tableNumber: "T1", lines: lines, globalDiscountType: try s.globalDiscountType.map { try #require(DiscountType(rawValue: $0)) },
            globalDiscountValue: try decimal(s.globalDiscountValue), destination: try #require(OrderDestination(rawValue: s.destination))
        )
    }

    @Test func everyReceiptLineMatchesTheBackend() throws {
        let url = try #require(Bundle.module.url(forResource: "receipt_v2_reference", withExtension: "json", subdirectory: "Fixtures"))
        let reference = try JSONDecoder().decode(Reference.self, from: Data(contentsOf: url))
        #expect(reference.scenarios.count == 5)
        for s in reference.scenarios {
            let order = try Self.order(s)
            var covered: [UUID: Int] = [:]
            var prior = 0
            for (index, receipt) in s.receipts.enumerated() {
                let amounts = FiscalReceiptMath.amounts(
                    order: order, totalPaidCents: receipt.paidCents, tipCents: 0, priorFiscalTtcCents: prior, coveredByItem: covered
                )
                let label = "\(s.name)[\(index)]"
                #expect(amounts.ttcCents == receipt.totalTtcCents && amounts.htCents == receipt.totalHtCents, "\(label) montants")
                #expect(amounts.taxBreakdownJson == receipt.taxBreakdownJson, "\(label) TVA")
                #expect(amounts.htBreakdownJson == receipt.htBreakdownJson, "\(label) HT par taux")
                let expected = try receipt.lines.map {
                    ReceiptLineAmounts(
                        lineNumber: $0.lineNumber, orderItemId: $0.orderItemId, label: $0.label, details: $0.details, quantity: $0.quantity,
                        unitPriceCents: $0.unitPriceCents, discountPercent: try Self.decimal($0.discountPercent), isComp: $0.isComp,
                        taxRatePercent: try Self.decimal($0.taxRatePercent), lineTtcCents: $0.lineTtcCents, lineHtCents: $0.lineHtCents,
                        coveredTtcCents: $0.coveredTtcCents, coveredHtCents: $0.coveredHtCents
                    )
                }
                #expect(amounts.lines == expected, "\(label) lignes")
                for line in amounts.lines { covered[line.orderItemId, default: 0] += line.coveredTtcCents }
                prior += amounts.ttcCents
            }
        }
    }

    @Test func priorCoverageBeyondTheRemainderStillCoversTheWholeReceipt() {
        let id = UUID()
        let line = OrderLine(lineId: id, productId: UUID(), productName: "A", quantity: 1, unitPrice: Money(cents: 1000), taxRatePercent: 10)
        let order = ActiveOrder(tableNumber: "T1", lines: [line], destination: .eatIn)
        let amounts = FiscalReceiptMath.amounts(order: order, totalPaidCents: 600, tipCents: 0, priorFiscalTtcCents: 0, coveredByItem: [id: 900])
        #expect(amounts.ttcCents == 600 && amounts.lines.map(\.coveredTtcCents) == [600])
    }
}
