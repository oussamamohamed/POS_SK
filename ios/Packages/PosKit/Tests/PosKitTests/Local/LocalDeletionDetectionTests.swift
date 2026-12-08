import Foundation
import Testing
@testable import PosKit

/// Miroir de `DeletionDetectionTests.cs`. Les triggers sont retirés pour imiter une modification directe du fichier.
@Suite("LocalPosAPI : détection des suppressions")
struct LocalDeletionDetectionTests {
    private func sell(_ api: LocalPosAPI, table: String) async throws {
        let burger = try await localProduct(api, "Burger Gourmet Rossini")
        try await seatTable(api, table, items: [localInput(burger)])
        let order = try #require(try await api.activeOrder(table: table))
        _ = try await api.pay(localPayment(order, table: table, tenders: [localTender(.cash, order.totalTtcAmount?.cents ?? 1_950)]))
    }

    /// Deux ventes, une Z, une troisième vente non clôturée.
    private func seededDay() async throws -> (LocalPosAPI, SQLiteDatabase) {
        let (api, db) = try await makeLocalAPIWithDatabase()
        try await sell(api, table: "S1")
        try await sell(api, table: "S2")
        _ = try await api.zClosure(terminalId: "T01", managerId: UUID(), managerName: "Chef")
        try await Task.sleep(for: .milliseconds(20))
        try await sell(api, table: "S3")
        for table in ["FiscalReceipts", "FiscalReceiptLines", "PaymentTenders", "JournalEntries", "DailyFiscalClosures"] {
            try db.exec("DROP TRIGGER TR_\(table)_NoDelete")
        }
        return (api, db)
    }

    private func kind(_ result: FiscalVerificationResult, _ chain: String) -> String? {
        result.chains.first { $0.chain == chain && !$0.isValid }?.break?.kind
    }

    private func deleteReceipt(_ db: SQLiteDatabase, sequence: String) throws {
        let ids = "(SELECT Id FROM FiscalReceipts WHERE SequenceNumber = \(sequence))"
        try db.exec("DELETE FROM FiscalReceiptLines WHERE ReceiptId IN \(ids)")
        try db.exec("DELETE FROM PaymentTenders WHERE FiscalReceiptId IN \(ids)")
        try db.exec("DELETE FROM FiscalReceipts WHERE SequenceNumber = \(sequence)")
    }

    @Test func everyReceiptIsJournaledWithTheDotNetPayloadAndHiddenFromTheDailyJournal() async throws {
        let (api, db) = try await seededDay()
        let payloads = try db.query("SELECT PayloadJson FROM JournalEntries WHERE EventType = 'RECEIPT_ISSUED' ORDER BY ChainSequence")
            .compactMap { $0.string("PayloadJson") }
        let receipt = try #require(try db.query("SELECT * FROM FiscalReceipts WHERE SequenceNumber = 1").first)
        let id = try #require(receipt.uuid("Id")).uuidString.lowercased()
        let signature = try #require(receipt.string("SignatureHash"))
        #expect(payloads.count == 3)
        #expect(payloads.first == "{\"ReceiptId\":\"\(id)\",\"ReceiptNumber\":\"T01-000001\",\"TerminalId\":\"T01\",\"SequenceNumber\":1,\"SignatureHash\":\"\(signature)\"}")
        #expect(try await api.verifyChains().isValid)
        #expect(try await api.journalToday(tzOffsetMinutes: 0).allSatisfy { $0.eventType != "RECEIPT_ISSUED" })
    }

    @Test func aDeletedLastReceiptIsDetected() async throws {
        let (api, db) = try await seededDay()
        try deleteReceipt(db, sequence: "3")
        #expect(kind(try await api.verifyChains(), "receipts") == "missing_receipt")
        #expect(try LocalFiscalRepository(db: db).verifyChains().contains { $0.hasSuffix("missing_receipt") })
    }

    @Test func deletedZClosuresAreDetected() async throws {
        let (api, db) = try await seededDay()
        try db.exec("DELETE FROM DailyFiscalClosures")
        #expect(kind(try await api.verifyChains(), "z_closures") == "missing_closure")
    }

    @Test func aDeletedLastJournalEntryIsDetected() async throws {
        let (api, db) = try await seededDay()
        try db.exec("DELETE FROM JournalEntries WHERE ChainSequence = (SELECT MAX(ChainSequence) FROM JournalEntries)")
        #expect(kind(try await api.verifyChains(), "journal") == "missing_journal_entry")
    }

    @Test func aClosedReceiptDeletedWithoutItsJournalEntriesBreaksTheZTotal() async throws {
        let (api, db) = try await seededDay()
        try db.exec("DELETE FROM JournalEntries WHERE EventType = 'RECEIPT_ISSUED'")
        try deleteReceipt(db, sequence: "2")
        #expect(kind(try await api.verifyChains(), "z_closures") == "total_mismatch")
    }
}
