import Foundation
import Testing
@testable import PosKit

@Suite("Parité de hachage fiscal avec le .NET")
struct FiscalHashingTests {
    struct Reference: Decodable {
        struct Receipt: Decodable {
            let previousHash: String
            let terminalId: String
            let sequence: Int
            let amountCents: Int
            let timestamp: String
            let taxBreakdownJson: String
            let hash: String
        }
        struct Jet: Decodable {
            let previousHash: String
            let chainSequence: Int
            let eventType: String
            let timestamp: String
            let terminalId: String?
            let operatorId: String?
            let payloadJson: String
            let hash: String
        }
        struct Expectation: Decodable {
            let input: String?
            let timestamp: String?
            let expected: String
        }
        struct HashVectors: Decodable {
            let genesisHash: String
            let receipts: [Receipt]
            let jet: [Jet]
            let jsonStrings: [Expectation]
            let dateTimes: [Expectation]
        }
        let hashVectors: HashVectors
    }

    static func reference() throws -> Reference.HashVectors {
        try JSONDecoder().decode(Reference.self, from: ContractDecodingTests.fixture("fiscal_reference")).hashVectors
    }

    /// `2026-10-10T09:00:00.1230000+00:00` → date à la milliseconde.
    static func date(_ text: String) throws -> Date {
        try #require(SQLDate.parse(text.replacingOccurrences(of: "0000+00:00", with: "Z")))
    }

    @Test func genesisHashMatches() throws {
        #expect(FiscalHashing.genesisHash == (try Self.reference()).genesisHash)
    }

    @Test func receiptHashesMatchTheBackend() throws {
        for vector in try Self.reference().receipts {
            let date = try Self.date(vector.timestamp)
            #expect(FiscalHashing.timestampText(date) == vector.timestamp)
            let hash = FiscalHashing.receiptHash(
                previousHash: vector.previousHash, terminalId: vector.terminalId, sequence: vector.sequence,
                amountCents: vector.amountCents, timestamp: FiscalHashing.timestampText(date), taxBreakdownJson: vector.taxBreakdownJson
            )
            #expect(hash == vector.hash)
        }
    }

    @Test func journalHashesMatchTheBackend() throws {
        for vector in try Self.reference().jet {
            let date = try Self.date(vector.timestamp)
            let hash = FiscalHashing.jetHash(
                previousHash: vector.previousHash, chainSequence: vector.chainSequence, eventType: vector.eventType,
                timestamp: FiscalHashing.timestampText(date), terminalId: vector.terminalId,
                operatorId: vector.operatorId.flatMap { UUID(uuidString: $0) }, payloadJson: vector.payloadJson
            )
            #expect(hash == vector.hash)
        }
    }

    @Test func jsonStringsAreEscapedLikeSystemTextJson() throws {
        for vector in try Self.reference().jsonStrings {
            #expect(FiscalJSON.string(try #require(vector.input)) == vector.expected)
        }
    }

    @Test func dateTimesAreWrittenLikeSystemTextJson() throws {
        for vector in try Self.reference().dateTimes {
            #expect(FiscalJSON.dateTime(try Self.date(try #require(vector.timestamp))) == vector.expected)
        }
    }

    @Test func guidsAreLowercaseInSignedJson() {
        let id = UUID(uuidString: "0A1B2C3D-4E5F-6071-8293-A4B5C6D7E8F9")!
        #expect(FiscalHashing.guidText(id) == "0a1b2c3d-4e5f-6071-8293-a4b5c6d7e8f9")
        #expect(FiscalJSON.object([("Id", FiscalJSON.guid(id)), ("N", "3")]) == "{\"Id\":\"0a1b2c3d-4e5f-6071-8293-a4b5c6d7e8f9\",\"N\":3}")
    }

    @Test func storedDatesRecomputeTheSignedTimestampExactly() throws {
        var dates: [Date] = [
            Date(timeIntervalSince1970: 1_760_087_880.002 - 1e-9), Date(timeIntervalSince1970: 1_760_087_880.123),
            Date(timeIntervalSince1970: 1_760_087_880.999), Date(timeIntervalSince1970: 1_760_087_880),
            Date(timeIntervalSince1970: 1_700_000_000.5), Date(timeIntervalSince1970: 1_500_000_000.0005),
        ]
        var state: UInt64 = 42
        for _ in 0..<5000 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            dates.append(Date(timeIntervalSince1970: 1_700_000_000 + Double(state >> 33) / Double(1 << 31) * 100_000_000))
        }
        for d in dates {
            let stored = try #require(SQLDate.parse(FiscalHashing.storedText(d)))
            #expect(FiscalHashing.timestampText(stored) == FiscalHashing.timestampText(d))
            let rounded = FiscalHashing.roundedToMilliseconds(d)
            #expect(FiscalHashing.timestampText(rounded) == FiscalHashing.timestampText(d))
            #expect(FiscalHashing.roundedToMilliseconds(rounded) == rounded)
        }
    }

    @Test func periodClosureHashJoinsTheFieldsLikeTheDotNet() {
        let end = SQLDate.parse("2025-01-31T23:00:00.000Z")!
        let hash = FiscalHashing.periodClosureHash(
            previousHash: FiscalHashing.genesisHash, terminalId: "T01", periodType: 1, periodKey: "2025-01",
            totalTtcCents: 10000, totalHtCents: 9091, taxesJson: "{\"10\":909}", tendersJson: "{\"Cash\":10000}",
            perpetualGrandTotalCents: 10000, periodEnd: end
        )
        let raw = "\(FiscalHashing.genesisHash)|T01|1|2025-01|10000|9091|{\"10\":909}|{\"Cash\":10000}|10000|2025-01-31T23:00:00.0000000+00:00"
        #expect(hash == FiscalHashing.sha256(raw, lowercase: true))
        #expect(hash == hash.lowercased() && hash.count == 64)
    }

    @Test func archiveHashMatchesTheDotNetVectors() throws {
        struct Vectors: Decodable {
            struct Vector: Decodable {
                var previousHash: String
                var periodType: Int
                var periodKey: String
                var fileSha256: String
                var createdAtUtc: String
                var signatureHash: String
            }
            var signatureVectors: [Vector]
        }
        let vectors = try JSONDecoder().decode(Vectors.self, from: ContractDecodingTests.fixture("archive_reference")).signatureVectors
        #expect(vectors.count == 2)
        for v in vectors {
            let createdAt = try #require(SQLDate.parse(v.createdAtUtc))
            #expect(FiscalHashing.archiveHash(
                previousHash: v.previousHash, periodType: v.periodType, periodKey: v.periodKey, fileSha256: v.fileSha256, createdAt: createdAt
            ) == v.signatureHash)
        }
    }

    @Test func archiveHashJoinsTheFieldsLikeTheDotNet() {
        let createdAt = SQLDate.parse("2026-01-05T09:00:01.120Z")!
        let raw = "\(FiscalHashing.genesisHash)|2|2025|abc|2026-01-05T09:00:01.1200000+00:00"
        #expect(FiscalHashing.archiveHash(previousHash: FiscalHashing.genesisHash, periodType: 2, periodKey: "2025", fileSha256: "abc", createdAt: createdAt)
            == FiscalHashing.sha256(raw, lowercase: true))
    }

    /// Version 4 : `DiscountAmountCents` termine le bloc de CHAQUE ligne (pas un seul champ après la boucle) ; la version 3 l'ignore.
    @Test func version4EndsEachLineWithItsAmountDiscount() throws {
        let first = UUID(), second = UUID()
        func line(_ number: Int, _ id: UUID, discount: Int) -> ReceiptLineAmounts {
            ReceiptLineAmounts(
                lineNumber: number, orderItemId: id, label: "L\(number)", details: "", quantity: 1, unitPriceCents: 500, discountPercent: 0,
                isComp: false, taxRatePercent: 10, lineTtcCents: 500 - discount, lineHtCents: 400, coveredTtcCents: 500 - discount,
                coveredHtCents: 400, discountAmountCents: discount
            )
        }
        func signature(_ version: Int) -> ReceiptSignatureV2 {
            ReceiptSignatureV2(
                version: version, previousHash: FiscalHashing.genesisHash, terminalId: "T01", sequence: 1, receiptNumber: "T01-000001",
                orderId: UUID(uuidString: "11111111-2222-3333-4444-555555555555")!, voidedReceiptId: nil, ttcCents: 667, htCents: 800,
                timestamp: "2026-12-07T10:00:00.0000000+00:00", taxBreakdownJson: "{}", htBreakdownJson: nil, contextJson: "{}", tenders: [],
                lines: [line(2, second, discount: 222), line(1, first, discount: 111)]
            )
        }
        let v3 = signature(3).canonical
        let secondBlock = try #require(v3.range(of: "1:236:" + FiscalHashing.guidText(second)))
        var expected = v3
        expected.insert(contentsOf: "3:111", at: secondBlock.lowerBound)
        expected = "1:4" + expected.dropFirst(3) + "3:222"
        #expect(v3.hasPrefix("1:3") && !v3.contains("3:111") && !v3.contains("3:222"))
        #expect(signature(4).canonical == expected)
    }

    @Test func sha256HexIsLowercase() {
        #expect(FiscalHashing.sha256Hex(Data("abc".utf8)) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }
}
