import Foundation
import Testing
@testable import PosKit

@Suite("Paiement par article : parité du calcul et des signatures versions 3 et 4 avec le .NET")
struct LocalSelectionReferenceTests {
    struct Reference: Decodable {
        struct Line: Decodable {
            let id: UUID; let name: String; let unitPriceCents: Int; let quantity: Int; let taxRatePercent: String; let isComp: Bool; let discountAmountCents: Int
        }
        struct Choice: Decodable { let item: Int; let quantity: Int; let sharedBy: Int }
        struct Frozen: Decodable {
            let lineNumber: Int; let orderItemId: UUID; let label: String; let details: String; let quantity: Int; let unitPriceCents: Int
            let discountPercent: String; let isComp: Bool; let taxRatePercent: String; let lineTtcCents: Int; let lineHtCents: Int
            let coveredTtcCents: Int; let coveredHtCents: Int; let paidQuantity: Int; let sharedBy: Int; let discountAmountCents: Int
        }
        struct Receipt: Decodable {
            let totalTtcCents: Int; let totalHtCents: Int; let taxBreakdownJson: String; let htBreakdownJson: String; let lines: [Frozen]
        }
        struct Amount: Decodable { let orderItemId: UUID; let cents: Int }
        struct Step: Decodable {
            let selection: [Choice]?; let amountCents: Int?; let error: String?; let quoteTotalCents: Int?; let amountByItem: [Amount]?; let receipt: Receipt?
        }
        struct Scenario: Decodable {
            let name: String; let globalDiscountType: Int?; let globalDiscountValue: String; let lines: [Line]; let steps: [Step]
        }
        struct Tender: Decodable { let method: Int; let amountCents: Int; let tenderedCents: Int; let changeCents: Int }
        struct Signature: Decodable {
            let previousHash: String; let terminalId: String; let sequence: Int; let receiptNumber: String; let orderId: UUID
            let voidedReceiptId: UUID?; let ttcCents: Int; let htCents: Int; let timestamp: String; let taxBreakdownJson: String
            let htBreakdownJson: String?; let contextJson: String; let tenders: [Tender]; let lines: [Frozen]; let hashVersion: Int; let canonical: String
            let hash: String
        }
        let scenarios: [Scenario]
        let signature: Signature
        let signatureV4: Signature
    }

    static func reference() throws -> Reference {
        let url = try #require(Bundle.module.url(forResource: "line_selection_reference", withExtension: "json", subdirectory: "Fixtures"))
        return try JSONDecoder().decode(Reference.self, from: Data(contentsOf: url))
    }

    static func frozen(_ l: Reference.Frozen) throws -> ReceiptLineAmounts {
        ReceiptLineAmounts(
            lineNumber: l.lineNumber, orderItemId: l.orderItemId, label: l.label, details: l.details, quantity: l.quantity,
            unitPriceCents: l.unitPriceCents, discountPercent: try ReceiptV2ReferenceTests.decimal(l.discountPercent), isComp: l.isComp,
            taxRatePercent: try ReceiptV2ReferenceTests.decimal(l.taxRatePercent), lineTtcCents: l.lineTtcCents, lineHtCents: l.lineHtCents,
            coveredTtcCents: l.coveredTtcCents, coveredHtCents: l.coveredHtCents, paidQuantity: l.paidQuantity, sharedBy: l.sharedBy,
            discountAmountCents: l.discountAmountCents
        )
    }

    static func order(_ s: Reference.Scenario) throws -> ActiveOrder {
        let lines = try s.lines.map { l in
            OrderLine(
                lineId: l.id, productId: UUID(), productName: l.name, quantity: l.quantity, unitPrice: Money(cents: l.unitPriceCents),
                taxRatePercent: try ReceiptV2ReferenceTests.decimal(l.taxRatePercent), isDispatched: true, isComp: l.isComp,
                discountAmount: Money(cents: l.discountAmountCents)
            )
        }
        return ActiveOrder(
            tableNumber: "T1", lines: lines, globalDiscountType: try s.globalDiscountType.map { try #require(DiscountType(rawValue: $0)) },
            globalDiscountValue: try ReceiptV2ReferenceTests.decimal(s.globalDiscountValue), destination: .eatIn
        )
    }

    static func selection(_ s: Reference.Scenario, _ choices: [Reference.Choice]) -> [LineSelection] {
        choices.map { c in
            // Indice hors commande : identifiant inconnu (le .NET utilise ...00ff).
            let id = c.item < s.lines.count ? s.lines[c.item].id : UUID(uuidString: "00000000-0000-0000-0000-0000000000ff")!
            return LineSelection(orderItemId: id, quantity: c.quantity, sharedBy: c.sharedBy)
        }
    }

    @Test func selectionReplaysLikeTheBackend() throws {
        let reference = try Self.reference()
        #expect(reference.scenarios.count == 9)
        for s in reference.scenarios {
            let order = try Self.order(s)
            var covered: [UUID: Int] = [:]
            var prior = 0
            for (index, step) in s.steps.enumerated() {
                let label = "\(s.name)[\(index)]"
                let amounts: FiscalReceiptAmounts
                do {
                    if let choices = step.selection {
                        let picked = Self.selection(s, choices)
                        let quote = try FiscalReceiptMath.quote(order: order, selection: picked, coveredByItem: covered)
                        #expect(quote.totalCents == step.quoteTotalCents, "\(label) devis")
                        let expected = Dictionary(uniqueKeysWithValues: (step.amountByItem ?? []).map { ($0.orderItemId, $0.cents) })
                        #expect(quote.amountByItem == expected, "\(label) montants par ligne")
                        amounts = try FiscalReceiptMath.amounts(
                            order: order, totalPaidCents: quote.totalCents, tipCents: 0, priorFiscalTtcCents: prior, coveredByItem: covered, selection: picked
                        )
                    } else {
                        amounts = FiscalReceiptMath.amounts(
                            order: order, totalPaidCents: try #require(step.amountCents), tipCents: 0, priorFiscalTtcCents: prior, coveredByItem: covered
                        )
                    }
                } catch let error as LineSelectionError {
                    #expect(error.code == step.error, "\(label) erreur")
                    #expect(step.receipt == nil, "\(label) aucun reçu")
                    continue
                }
                #expect(step.error == nil, "\(label) aucune erreur attendue")
                let receipt = try #require(step.receipt, "\(label) reçu")
                #expect(amounts.ttcCents == receipt.totalTtcCents && amounts.htCents == receipt.totalHtCents, "\(label) montants")
                #expect(amounts.taxBreakdownJson == receipt.taxBreakdownJson && amounts.htBreakdownJson == receipt.htBreakdownJson, "\(label) TVA")
                #expect(amounts.lines == (try receipt.lines.map(Self.frozen)), "\(label) lignes")
                for line in amounts.lines { covered[line.orderItemId, default: 0] += line.coveredTtcCents }
                prior += amounts.ttcCents
            }
        }
    }

    @Test func amountMismatchIsRefused() throws {
        let order = try Self.order(try #require(Self.reference().scenarios.first))
        let pick = [LineSelection(orderItemId: order.lines[0].lineId, quantity: 1, sharedBy: 3)]
        #expect(throws: LineSelectionError.amountMismatch) {
            try FiscalReceiptMath.amounts(order: order, totalPaidCents: 700, tipCents: 0, priorFiscalTtcCents: 0, selection: pick)
        }
    }

    static func signed(_ r: Reference.Signature) throws -> ReceiptSignatureV2 {
        ReceiptSignatureV2(
            version: r.hashVersion, previousHash: r.previousHash, terminalId: r.terminalId, sequence: r.sequence, receiptNumber: r.receiptNumber,
            orderId: r.orderId, voidedReceiptId: r.voidedReceiptId, ttcCents: r.ttcCents, htCents: r.htCents, timestamp: r.timestamp,
            taxBreakdownJson: r.taxBreakdownJson, htBreakdownJson: r.htBreakdownJson, contextJson: r.contextJson,
            tenders: r.tenders.map { .init(method: $0.method, amountCents: $0.amountCents, tenderedCents: $0.tenderedCents, changeCents: $0.changeCents) },
            lines: try r.lines.map(Self.frozen)
        )
    }

    /// Le vecteur version 3 porte une remise en montant (200) sur la ligne 2 : la version 3 ne la signe pas.
    @Test func receiptHashV3MatchesTheBackendAndIgnoresTheAmountDiscount() throws {
        let r = try Self.reference().signature
        #expect(r.hashVersion == 3)
        let signed = try Self.signed(r)
        #expect(signed.canonical == r.canonical)
        #expect(FiscalHashing.receiptHashV2(signed) == r.hash)
        #expect(r.lines.contains { $0.sharedBy == 12 && $0.paidQuantity == -1 })
        #expect(signed.lines.contains { $0.discountAmountCents == 200 } && !r.canonical.contains("3:200"))
    }

    @Test func receiptHashV4MatchesTheBackend() throws {
        let r = try Self.reference().signatureV4
        #expect(r.hashVersion == 4 && r.lines.count == 3)
        let signed = try Self.signed(r)
        #expect(signed.canonical == r.canonical)
        #expect(FiscalHashing.receiptHashV2(signed) == r.hash)
        #expect(r.lines.contains { $0.discountAmountCents == 200 && $0.lineTtcCents < 0 })
    }
}
