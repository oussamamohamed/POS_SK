import Foundation
import Testing
@testable import PosKit

/// Miroir de `SimulationReceiptTests.cs` : un reçu figé marqué « simulation » par le serveur l'imprime.
@Suite("Ticket : mention de simulation")
struct TicketSimulationTests {
    private func banner(context: String) -> Bool {
        let receipt = TicketReceipt(
            receiptNumber: "T01-000001", createdAtUtc: Date(timeIntervalSince1970: 0), terminalId: "T01", totalTtcCents: 1000, totalHtCents: 909,
            taxBreakdownJson: "{}", signatureHash: "abc", hashVersion: 4, contextJson: context,
            lines: [TicketReceiptLine(lineNumber: 1, label: "Plat", details: "", quantity: 1, unitPriceCents: 1000, taxRatePercent: "10",
                                      lineTtcCents: 1000, coveredTtcCents: 1000)])
        let order = TicketOrder(destination: .eatIn, tableNumber: "T1", items: [])
        let document = TicketBuilder.receipt(receipt, order: order, language: "fr", settings: nil, duplicateNumber: nil, context: TicketContext(timeZone: .gmt, softwareVersion: "1"))
        return document.lines.contains(TicketLine.text("SIMULATION — TICKET FACTICE", align: TicketAlign.center, bold: true, large: true))
    }

    private let context = #"{"tableNumber":"T1","destination":1,"operatorName":"","companyName":"","addressLines":"","siret":"","vatNumber":"","softwareVersion":"1","certificateNumber":""}"#

    @Test func onlyASimulatedReceiptCarriesTheMention() {
        #expect(banner(context: String(context.dropLast()) + #","simulation":true}"#))
        #expect(!banner(context: context))
    }
}
