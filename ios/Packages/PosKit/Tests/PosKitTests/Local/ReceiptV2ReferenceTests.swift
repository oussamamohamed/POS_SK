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
        struct Tender: Decodable { let method: Int; let amountCents: Int; let tenderedCents: Int; let changeCents: Int }
        struct Context: Decodable {
            let tableNumber: String
            let destination: Int
            let operatorName: String
            let companyName: String
            let addressLines: String
            let siret: String
            let vatNumber: String
            let softwareVersion: String
            let certificateNumber: String
            let covers: Int
        }
        struct SignedReceipt: Decodable {
            let previousHash: String
            let terminalId: String
            let sequence: Int
            let receiptNumber: String
            let orderId: UUID
            let voidedReceiptId: UUID?
            let ttcCents: Int
            let htCents: Int
            let timestamp: String
            let taxBreakdownJson: String
            let htBreakdownJson: String?
            let context: Context
            let contextJson: String
            let tenders: [Tender]
            let lines: [Frozen]
            let canonical: String
            let hash: String
        }
        struct SignedClosure: Decodable {
            let previousHash: String
            let terminalId: String
            let sequence: Int
            let periodStart: String
            let periodEnd: String
            let ttcCents: Int
            let htCents: Int
            let perpetualCents: Int
            let taxesJson: String
            let tendersJson: String
            let userId: UUID
            let userName: String
            let canonical: String
            let hash: String
        }
        struct Signatures: Decodable { let receipt: SignedReceipt; let closure: SignedClosure }
        let scenarios: [Scenario]
        let signatures: Signatures
    }

    static func reference() throws -> Reference {
        let url = try #require(Bundle.module.url(forResource: "receipt_v2_reference", withExtension: "json", subdirectory: "Fixtures"))
        return try JSONDecoder().decode(Reference.self, from: Data(contentsOf: url))
    }

    static func frozen(_ l: Reference.Frozen) throws -> ReceiptLineAmounts {
        ReceiptLineAmounts(
            lineNumber: l.lineNumber, orderItemId: l.orderItemId, label: l.label, details: l.details, quantity: l.quantity,
            unitPriceCents: l.unitPriceCents, discountPercent: try decimal(l.discountPercent), isComp: l.isComp,
            taxRatePercent: try decimal(l.taxRatePercent), lineTtcCents: l.lineTtcCents, lineHtCents: l.lineHtCents,
            coveredTtcCents: l.coveredTtcCents, coveredHtCents: l.coveredHtCents
        )
    }

    @Test func receiptSignatureV2MatchesTheBackend() throws {
        let r = try Self.reference().signatures.receipt
        let context = ReceiptContext(
            tableNumber: r.context.tableNumber, destination: r.context.destination, operatorName: r.context.operatorName,
            companyName: r.context.companyName, addressLines: r.context.addressLines, siret: r.context.siret, vatNumber: r.context.vatNumber,
            softwareVersion: r.context.softwareVersion, certificateNumber: r.context.certificateNumber, covers: r.context.covers
        )
        #expect(context.json == r.contextJson)
        let signed = ReceiptSignatureV2(
            previousHash: r.previousHash, terminalId: r.terminalId, sequence: r.sequence, receiptNumber: r.receiptNumber, orderId: r.orderId,
            voidedReceiptId: r.voidedReceiptId, ttcCents: r.ttcCents, htCents: r.htCents, timestamp: r.timestamp,
            taxBreakdownJson: r.taxBreakdownJson, htBreakdownJson: r.htBreakdownJson, contextJson: context.json,
            tenders: r.tenders.map { .init(method: $0.method, amountCents: $0.amountCents, tenderedCents: $0.tenderedCents, changeCents: $0.changeCents) },
            lines: try r.lines.map(Self.frozen)
        )
        #expect(signed.canonical == r.canonical)
        #expect(FiscalHashing.receiptHashV2(signed) == r.hash)
    }

    @Test func closureSignatureV2MatchesTheBackend() throws {
        let c = try Self.reference().signatures.closure
        let signed = ClosureSignatureV2(
            previousHash: c.previousHash, terminalId: c.terminalId, sequence: c.sequence, periodStart: c.periodStart, periodEnd: c.periodEnd,
            ttcCents: c.ttcCents, htCents: c.htCents, perpetualGrandTotalCents: c.perpetualCents, taxesJson: c.taxesJson,
            tendersJson: c.tendersJson, sealedByUserId: c.userId, sealedByUserName: c.userName
        )
        #expect(signed.canonical == c.canonical)
        #expect(FiscalHashing.closureHashV2(signed) == c.hash)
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
        let reference = try Self.reference()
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
                let expected = try receipt.lines.map(Self.frozen)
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
