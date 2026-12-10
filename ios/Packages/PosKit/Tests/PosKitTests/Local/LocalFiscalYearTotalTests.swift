import Foundation
import Testing
@testable import PosKit

/// Miroir de `FiscalYearTotalTests` (.NET) : cumul de l'exercice sur le Z, signé en version 3.
@Suite("Z : cumul de l'exercice")
struct LocalFiscalYearTotalTests {
    @Test(arguments: [(1, 1000), (7, 1700)]) // civil : le Z de décembre 2025 n'est pas compté ; au 1er juillet : il l'est
    func zCarriesTheFiscalYearTotalAndSignsIt(startMonth: Int, expected: Int) throws {
        let db = try SQLiteDatabase(path: ":memory:")
        try LocalMigrator.migrate(db)
        for (sequence, start, ttc) in [(1, "2025-12-20T12:00:00.000Z", 700), (2, "2026-01-05T12:00:00.000Z", 1000)] {
            try db.run(
                """
                INSERT INTO DailyFiscalClosures (Id, TerminalId, ClosureSequence, PeriodStartUtc, PeriodEndUtc, TotalSalesTtc, TotalSalesHt,
                    TaxesSummaryJson, TenderTotalsJson, PerpetualGrandTotalCents, PreviousSignatureHash, SignatureHash, SealedByUserName, SealedByUserId, CreatedAtUtc)
                VALUES (?, 'T01', ?, ?, ?, ?, ?, '{}', '{}', 0, '', '', '', ?, ?)
                """,
                [.uuid(UUID()), .integer(sequence), .text(start), .text(start), .integer(ttc), .integer(ttc), .uuid(UUID()), .text(start)]
            )
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Paris"))
        let repository = LocalFiscalRepository(db: db)

        let z = try repository.insertClosure(
            terminalId: "T01", managerId: UUID(), managerName: "Gérant", fiscalYearStartMonth: startMonth, fiscalYearStartDay: 1,
            calendar: calendar, now: try #require(SQLDate.parse("2026-01-07T12:00:00Z"))
        )

        #expect(z.fiscalYearTotalCents == expected)
        let row = try #require(try db.query("SELECT * FROM DailyFiscalClosures WHERE ClosureSequence = 3").first)
        #expect(row.int("HashVersion") == 3)
        #expect(repository.closureRecord(row)?.fiscalYearTotalCents == expected)
    }
}
