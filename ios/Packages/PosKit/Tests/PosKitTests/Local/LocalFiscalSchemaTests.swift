import Foundation
import Testing
@testable import PosKit

@Suite("Schéma v5 : tables fiscales et immuabilité")
struct LocalFiscalSchemaTests {
    private func makeDB() throws -> SQLiteDatabase {
        let db = try SQLiteDatabase(path: ":memory:")
        try LocalMigrator.migrate(db)
        return db
    }

    static let insertReceipt = """
    INSERT INTO FiscalReceipts (Id, TerminalId, ReceiptNumber, OrderId, SequenceNumber, TotalTtcAmount, TotalHtAmount, TaxBreakdownJson,
        PreviousSignatureHash, SignatureHash, CreatedAtUtc, IsVoid, VoidedReceiptId)
    VALUES ('R1', 'T01', 'T01-000001', 'O1', 1, 1000, 909, '{}', 'GENESIS', 'SIG', '2026-10-10T09:00:00.000Z', 0, NULL)
    """

    @Test func migrationCreatesTheFiscalTables() throws {
        let db = try makeDB()
        #expect(try db.userVersion() == LocalMigrator.steps.count)
        #expect(LocalMigrator.steps.count >= 5)
        let tables = try db.query("SELECT name FROM sqlite_master WHERE type = 'table'").compactMap { $0.string("name") }
        for expected in ["FiscalReceipts", "PaymentTenders", "JournalEntries"] { #expect(tables.contains(expected)) }
    }

    @Test func upgradingAV4DatabaseKeepsItsData() throws {
        let db = try SQLiteDatabase(path: ":memory:")
        for script in [LocalMigrator.schemaV1, LocalMigrator.schemaV2, LocalMigrator.schemaV3, LocalMigrator.schemaV4] { try db.exec(script) }
        try db.exec("PRAGMA user_version = 4")
        try db.run("INSERT INTO LocalCounters (Name, Day, LastSequence) VALUES ('keep', '', 7)")
        try LocalMigrator.migrate(db)
        #expect(try db.userVersion() == LocalMigrator.steps.count)
        #expect(try db.query("SELECT LastSequence FROM LocalCounters WHERE Name = 'keep'").first?.int("LastSequence") == 7)
        #expect(try db.query("SELECT 1 AS x FROM sqlite_master WHERE name = 'FiscalReceipts'").count == 1)
    }

    @Test func upgradingAV5DatabaseAddsTheNullableHtBreakdownColumn() throws {
        let db = try SQLiteDatabase(path: ":memory:")
        for script in [LocalMigrator.schemaV1, LocalMigrator.schemaV2, LocalMigrator.schemaV3, LocalMigrator.schemaV4, LocalMigrator.schemaV5] { try db.exec(script) }
        try db.exec("PRAGMA user_version = 5")
        try db.run(Self.insertReceipt)
        try LocalMigrator.migrate(db)
        #expect(try db.userVersion() == LocalMigrator.steps.count && LocalMigrator.steps.count >= 6)
        let row = try #require(try db.query("SELECT TotalTtcAmount, HtBreakdownJson FROM FiscalReceipts WHERE Id = 'R1'").first)
        #expect(row.int("TotalTtcAmount") == 1000 && row.string("HtBreakdownJson") == nil)
    }

    @Test func theHtBreakdownIsImmutableLikeTheRestOfTheReceipt() throws {
        let db = try makeDB()
        try db.run(Self.insertReceipt)
        #expect(throws: SQLiteError.self) { try db.run("UPDATE FiscalReceipts SET HtBreakdownJson = '{}' WHERE Id = 'R1'") }
    }

    @Test func receiptSequencesAreUniquePerTerminal() throws {
        let db = try makeDB()
        try db.run(Self.insertReceipt)
        #expect(throws: SQLiteError.self) {
            try db.run(Self.insertReceipt.replacingOccurrences(of: "'R1'", with: "'R2'"))
        }
    }

    @Test func fiscalRowsCannotBeUpdatedOrDeleted() throws {
        let db = try makeDB()
        try db.run(Self.insertReceipt)
        try db.run("INSERT INTO PaymentTenders (Id, FiscalReceiptId, Method, Amount, Tendered, ChangeGiven) VALUES ('P1', 'R1', 0, 1000, 1000, 0)")
        try db.run(
            """
            INSERT INTO JournalEntries (Id, LocalSequence, TerminalId, OccurredAtUtc, IdempotencyKey, EventType, PayloadJson, EntryHash, ChainSequence, PreviousHash, OperatorId)
            VALUES ('J1', 1, 'T01', '2026-10-10T09:00:00.000Z', 'k', 'X', '{}', 'h', 1, 'GENESIS', NULL)
            """
        )
        let attempts: [(String, String)] = [
            ("UPDATE FiscalReceipts SET TotalTtcAmount = 1 WHERE Id = 'R1'", "Fiscal receipts are append-only and immutable"),
            ("DELETE FROM FiscalReceipts WHERE Id = 'R1'", "Fiscal receipts are append-only and immutable"),
            ("UPDATE PaymentTenders SET Amount = 1 WHERE Id = 'P1'", "Payment tenders are immutable"),
            ("DELETE FROM PaymentTenders WHERE Id = 'P1'", "Payment tenders are immutable"),
            ("UPDATE JournalEntries SET PayloadJson = '{\"x\":1}' WHERE Id = 'J1'", "Chained journal entries are immutable"),
            ("DELETE FROM JournalEntries WHERE Id = 'J1'", "Chained journal entries are immutable"),
        ]
        for (sql, message) in attempts {
            do {
                try db.run(sql)
                Issue.record("« \(sql) » aurait dû être refusé")
            } catch let error as SQLiteError {
                #expect(error.message.contains("NF525 INV-3") && error.message.contains(message), "\(sql) : \(error.message)")
            }
        }
        #expect(try db.query("SELECT TotalTtcAmount FROM FiscalReceipts").first?.int("TotalTtcAmount") == 1000)
    }

    private static let insertPeriodClosure = """
    INSERT INTO PeriodClosures (Id, TerminalId, PeriodType, PeriodKey, ClosureSequence, PeriodStartUtc, PeriodEndUtc, TotalTtcAmount, TotalHtAmount,
        TaxesSummaryJson, TenderTotalsJson, PerpetualGrandTotalCents, DailyClosureCount, PreviousSignatureHash, SignatureHash, SealedByUserId,
        SealedByUserName, CreatedAtUtc)
    VALUES ('P1', 'T01', 1, '2025-01', 1, '2024-12-31T23:00:00.000Z', '2025-01-31T23:00:00.000Z', 1000, 909, '{}', '{}', 1000, 1, 'GENESIS', 'SIG',
        'U1', 'Chef', '2026-02-01T10:00:00.000Z')
    """

    @Test func migrationV8CreatesThePeriodClosuresTable() throws {
        let db = try makeDB()
        #expect(LocalMigrator.steps.count >= 8)
        #expect(try db.query("SELECT 1 AS x FROM sqlite_master WHERE type = 'table' AND name = 'PeriodClosures'").count == 1)
    }

    @Test func periodClosuresAreAppendOnly() throws {
        let db = try makeDB()
        try db.run(Self.insertPeriodClosure)
        #expect(throws: (any Error).self) { try db.run("UPDATE PeriodClosures SET TotalTtcAmount = 1 WHERE Id = 'P1'") }
        #expect(throws: (any Error).self) { try db.run("DELETE FROM PeriodClosures WHERE Id = 'P1'") }
    }

    @Test func aPeriodCanOnlyBeClosedOncePerTerminalAndType() throws {
        let db = try makeDB()
        try db.run(Self.insertPeriodClosure)
        #expect(throws: (any Error).self) {
            try db.run(Self.insertPeriodClosure.replacingOccurrences(of: "'P1'", with: "'P2'").replacingOccurrences(of: ", 1, '2024-12-31", with: ", 2, '2024-12-31"))
        }
    }

    @Test func upgradingAV7DatabaseAddsThePeriodClosuresTable() throws {
        let older = try SQLiteDatabase(path: ":memory:")
        for script in LocalMigrator.steps.prefix(7) { try older.exec(script) }
        try older.exec("PRAGMA user_version = 7")
        try LocalMigrator.migrate(older)
        #expect(try older.userVersion() == LocalMigrator.steps.count)
        #expect(try older.query("SELECT 1 AS x FROM sqlite_master WHERE name = 'PeriodClosures'").count == 1)
    }

    private static let insertArchive = """
    INSERT INTO FiscalArchives (Id, PeriodClosureId, PeriodType, PeriodKey, FileName, FileSha256, FileSizeBytes, ArchiveSequence,
        PreviousSignatureHash, SignatureHash, CreatedByUserId, CreatedAtUtc)
    VALUES ('A1', 'P1', 1, '2025-01', 'archive-T01-M-2025-01.zip', 'abc', 10, 1, 'GENESIS', 'SIG', 'U1', '2026-02-01T10:00:00.000Z')
    """

    @Test func migrationV9CreatesTheFiscalArchivesTable() throws {
        let db = try makeDB()
        #expect(LocalMigrator.steps.count >= 9)
        #expect(try db.query("SELECT 1 AS x FROM sqlite_master WHERE type = 'table' AND name = 'FiscalArchives'").count == 1)
    }

    @Test func fiscalArchivesAreAppendOnly() throws {
        let db = try makeDB()
        try db.run(Self.insertArchive)
        #expect(throws: (any Error).self) { try db.run("UPDATE FiscalArchives SET FileSha256 = 'x' WHERE Id = 'A1'") }
        #expect(throws: (any Error).self) { try db.run("DELETE FROM FiscalArchives WHERE Id = 'A1'") }
    }

    @Test func oneArchivePerClosureAndOneArchivePerSequenceNumber() throws {
        let db = try makeDB()
        try db.run(Self.insertArchive)
        #expect(throws: (any Error).self) { // même clôture, autre séquence
            try db.run(Self.insertArchive.replacingOccurrences(of: "'A1', 'P1'", with: "'A2', 'P1'").replacingOccurrences(of: ", 10, 1, ", with: ", 10, 2, "))
        }
        #expect(throws: (any Error).self) { // autre clôture, même séquence
            try db.run(Self.insertArchive.replacingOccurrences(of: "'A1', 'P1'", with: "'A3', 'P3'"))
        }
    }

    @Test func upgradingAV8DatabaseAddsTheFiscalArchivesTable() throws {
        let older = try SQLiteDatabase(path: ":memory:")
        for script in LocalMigrator.steps.prefix(8) { try older.exec(script) }
        try older.exec("PRAGMA user_version = 8")
        try LocalMigrator.migrate(older)
        #expect(try older.userVersion() == LocalMigrator.steps.count)
        #expect(try older.query("SELECT 1 AS x FROM sqlite_master WHERE name = 'FiscalArchives'").count == 1)
    }

    @Test func upgradingAV17DatabaseKeepsItsReceiptAsVersion1() throws {
        let older = try SQLiteDatabase(path: ":memory:")
        for script in LocalMigrator.steps.prefix(17) { try older.exec(script) }
        try older.exec("PRAGMA user_version = 17")
        let first = try insertVersion1Receipt(older, orderId: UUID(), sequence: 1, previous: FiscalHashing.genesisHash)
        try LocalMigrator.migrate(older)
        #expect(try older.userVersion() == LocalMigrator.steps.count && LocalMigrator.steps.count >= 18)
        let row = try #require(try older.query("SELECT HashVersion, ContextJson, SignatureHash FROM FiscalReceipts").first)
        #expect(row.int("HashVersion") == 1 && row.string("ContextJson") == nil && row.string("SignatureHash") == first)
        #expect(try LocalFiscalRepository(db: older).verifyChains().isEmpty)
    }

    @Test func upgradingAV18DatabaseAddsDefaultedColumnsAndKeepsItsVersion2ReceiptVerifiable() throws {
        let older = try SQLiteDatabase(path: ":memory:")
        for script in LocalMigrator.steps.prefix(18) { try older.exec(script) }
        try older.exec("PRAGMA user_version = 18")
        let at = Date(timeIntervalSince1970: 1_760_087_880.123)
        let orderId = UUID(), receiptId = UUID(), itemId = UUID()
        let line = ReceiptLineAmounts(
            lineNumber: 1, orderItemId: itemId, label: "Plat", details: "", quantity: 1, unitPriceCents: 500, discountPercent: 0, isComp: false,
            taxRatePercent: 10, lineTtcCents: 500, lineHtCents: 455, coveredTtcCents: 500, coveredHtCents: 455
        )
        let signature = FiscalHashing.receiptHashV2(ReceiptSignatureV2(
            version: 2, previousHash: FiscalHashing.genesisHash, terminalId: "T01", sequence: 1, receiptNumber: "T01-000001", orderId: orderId,
            voidedReceiptId: nil, ttcCents: 500, htCents: 455, timestamp: FiscalHashing.timestampText(FiscalHashing.roundedToMilliseconds(at)),
            taxBreakdownJson: "{\"10\":45}", htBreakdownJson: "{\"10\":455}", contextJson: "{}",
            tenders: [.init(method: 0, amountCents: 500, tenderedCents: 500, changeCents: 0)], lines: [line]
        ))
        try older.run(
            """
            INSERT INTO FiscalReceipts (Id, TerminalId, ReceiptNumber, OrderId, SequenceNumber, TotalTtcAmount, TotalHtAmount, TaxBreakdownJson,
                PreviousSignatureHash, SignatureHash, CreatedAtUtc, IsVoid, HtBreakdownJson, HashVersion, ContextJson)
            VALUES (?, 'T01', 'T01-000001', ?, 1, 500, 455, '{"10":45}', ?, ?, ?, 0, '{"10":455}', 2, '{}')
            """,
            [.uuid(receiptId), .uuid(orderId), .text(FiscalHashing.genesisHash), .text(signature), .text(FiscalHashing.storedText(at))]
        )
        try older.run("INSERT INTO PaymentTenders (Id, FiscalReceiptId, Method, Amount, Tendered, ChangeGiven) VALUES (?, ?, 0, 500, 500, 0)", [.uuid(UUID()), .uuid(receiptId)])
        try older.run(
            """
            INSERT INTO FiscalReceiptLines (Id, ReceiptId, LineNumber, OrderItemId, Label, Details, Quantity, UnitPriceCents, DiscountPercent, IsComp,
                TaxRatePercent, LineTtcCents, LineHtCents, CoveredTtcCents, CoveredHtCents)
            VALUES (?, ?, 1, ?, 'Plat', '', 1, 500, '0', 0, '10', 500, 455, 500, 455)
            """,
            [.uuid(UUID()), .uuid(receiptId), .uuid(itemId)]
        )
        try LocalMigrator.migrate(older)
        #expect(try older.userVersion() == LocalMigrator.steps.count && LocalMigrator.steps.count >= 19)
        let row = try #require(try older.query("SELECT PaidQuantity, SharedBy FROM FiscalReceiptLines").first)
        #expect(row.int("PaidQuantity") == 0 && row.int("SharedBy") == 1)
        #expect(try LocalFiscalRepository(db: older).verifyChains().isEmpty)
    }

    @Test func upgradingAV19DatabaseAddsTheAmountDiscountColumnsAndKeepsItsVersion3ReceiptVerifiable() throws {
        let older = try SQLiteDatabase(path: ":memory:")
        for script in LocalMigrator.steps.prefix(19) { try older.exec(script) }
        try older.exec("PRAGMA user_version = 19")
        let at = Date(timeIntervalSince1970: 1_760_087_880.123)
        let orderId = UUID(), receiptId = UUID(), itemId = UUID()
        let line = ReceiptLineAmounts(
            lineNumber: 1, orderItemId: itemId, label: "Plat", details: "", quantity: 2, unitPriceCents: 500, discountPercent: 0, isComp: false,
            taxRatePercent: 10, lineTtcCents: 1000, lineHtCents: 909, coveredTtcCents: 500, coveredHtCents: 455, paidQuantity: 1, sharedBy: 1
        )
        let signature = FiscalHashing.receiptHashV2(ReceiptSignatureV2(
            version: 3, previousHash: FiscalHashing.genesisHash, terminalId: "T01", sequence: 1, receiptNumber: "T01-000001", orderId: orderId,
            voidedReceiptId: nil, ttcCents: 500, htCents: 455, timestamp: FiscalHashing.timestampText(FiscalHashing.roundedToMilliseconds(at)),
            taxBreakdownJson: "{\"10\":45}", htBreakdownJson: "{\"10\":455}", contextJson: "{}",
            tenders: [.init(method: 0, amountCents: 500, tenderedCents: 500, changeCents: 0)], lines: [line]
        ))
        try older.run(
            """
            INSERT INTO FiscalReceipts (Id, TerminalId, ReceiptNumber, OrderId, SequenceNumber, TotalTtcAmount, TotalHtAmount, TaxBreakdownJson,
                PreviousSignatureHash, SignatureHash, CreatedAtUtc, IsVoid, HtBreakdownJson, HashVersion, ContextJson)
            VALUES (?, 'T01', 'T01-000001', ?, 1, 500, 455, '{"10":45}', ?, ?, ?, 0, '{"10":455}', 3, '{}')
            """,
            [.uuid(receiptId), .uuid(orderId), .text(FiscalHashing.genesisHash), .text(signature), .text(FiscalHashing.storedText(at))]
        )
        try older.run("INSERT INTO PaymentTenders (Id, FiscalReceiptId, Method, Amount, Tendered, ChangeGiven) VALUES (?, ?, 0, 500, 500, 0)", [.uuid(UUID()), .uuid(receiptId)])
        try older.run(
            """
            INSERT INTO FiscalReceiptLines (Id, ReceiptId, LineNumber, OrderItemId, Label, Details, Quantity, UnitPriceCents, DiscountPercent, IsComp,
                TaxRatePercent, LineTtcCents, LineHtCents, CoveredTtcCents, CoveredHtCents, PaidQuantity, SharedBy)
            VALUES (?, ?, 1, ?, 'Plat', '', 2, 500, '0', 0, '10', 1000, 909, 500, 455, 1, 1)
            """,
            [.uuid(UUID()), .uuid(receiptId), .uuid(itemId)]
        )
        try LocalMigrator.migrate(older)
        #expect(try older.userVersion() == LocalMigrator.steps.count && LocalMigrator.steps.count >= 20)
        #expect(try older.query("SELECT DiscountAmountCents FROM FiscalReceiptLines").first?.int("DiscountAmountCents") == 0)
        #expect(try older.query("SELECT DiscountAmountCents FROM OrderItems").isEmpty)
        let receipt = try #require(try older.query("SELECT HashVersion, SignatureHash FROM FiscalReceipts").first)
        #expect(receipt.int("HashVersion") == 3 && receipt.string("SignatureHash") == signature)
        #expect(try LocalFiscalRepository(db: older).verifyChains().isEmpty)
    }

    @Test(arguments: ["UPDATE FiscalReceiptLines SET Label = 'x'", "DELETE FROM FiscalReceiptLines"])
    func receiptLinesCannotBeUpdatedOrDeleted(sql: String) async throws {
        let (api, db) = try await makeLocalAPIWithDatabase()
        let order = try await seatTwoBurgers(api)
        _ = try await api.pay(localPayment(order, table: "T1", tenders: [localTender(.creditCard, 3900)]))
        do {
            try db.run(sql)
            Issue.record("« \(sql) » aurait dû être refusé")
        } catch let error as SQLiteError {
            #expect(error.message.contains("NF525 INV-3: Fiscal receipt lines are immutable"), "\(error.message)")
        }
        #expect(try db.query("SELECT COUNT(*) AS n FROM FiscalReceiptLines").first?.int("n") == 2)
    }
}

/// Table T1 avec deux lignes à 19,50 € (39,00 €).
func seatTwoBurgers(_ api: LocalPosAPI) async throws -> ActiveOrder {
    let burger = try await localProduct(api, "Burger Gourmet Rossini")
    try await seatTable(api, "T1", items: [localInput(burger), localInput(burger, modifiers: ["Bleu"])])
    return try #require(try await api.activeOrder(table: "T1"))
}

/// Reçu version 1 signé comme avant V18, inséré tel quel ; renvoie sa signature.
@discardableResult
func insertVersion1Receipt(_ db: SQLiteDatabase, orderId: UUID, sequence: Int, previous: String) throws -> String {
    let at = Date(timeIntervalSince1970: 1_760_087_880.123)
    let signature = FiscalHashing.receiptHash(
        previousHash: previous, terminalId: "T01", sequence: sequence, amountCents: 500,
        timestamp: FiscalHashing.timestampText(FiscalHashing.roundedToMilliseconds(at)), taxBreakdownJson: "{\"10\":45}"
    )
    let id = UUID()
    try db.run(
        """
        INSERT INTO FiscalReceipts (Id, TerminalId, ReceiptNumber, OrderId, SequenceNumber, TotalTtcAmount, TotalHtAmount, TaxBreakdownJson,
            PreviousSignatureHash, SignatureHash, CreatedAtUtc, IsVoid) VALUES (?, 'T01', ?, ?, ?, 500, 455, '{"10":45}', ?, ?, ?, 0)
        """,
        [.uuid(id), .text("T01-" + String(format: "%06d", sequence)), .uuid(orderId), .integer(sequence), .text(previous), .text(signature),
         .text(FiscalHashing.storedText(at))]
    )
    try db.run("INSERT INTO PaymentTenders (Id, FiscalReceiptId, Method, Amount, Tendered, ChangeGiven) VALUES (?, ?, 0, 500, 500, 0)", [.uuid(UUID()), .uuid(id)])
    return signature
}
