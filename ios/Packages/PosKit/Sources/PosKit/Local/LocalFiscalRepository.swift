import Foundation

struct FiscalTenderInput {
    let method: PaymentMethod
    let amount: Int
    let tendered: Int
    let change: Int
}

struct FiscalReceiptRecord: Equatable {
    let id: UUID
    let orderId: UUID
    let terminalId: String
    let receiptNumber: String
    let sequence: Int
    let ttcCents: Int
    let htCents: Int
    let taxBreakdownJson: String
    let htBreakdownJson: String?
    let signature: String
    let createdAtUtc: Date
    var hashVersion = 1
    var contextJson: String? = nil
}

struct DailyFiscalClosureRecord: Equatable {
    let id: UUID
    let terminalId: String
    let sequence: Int
    let periodStartUtc: Date
    let periodEndUtc: Date
    let totalSalesTtcCents: Int
    let totalSalesHtCents: Int
    let taxesSummaryJson: String
    let tenderTotalsJson: String
    let perpetualGrandTotalCents: Int
    let previousSignatureHash: String
    let signatureHash: String
    let sealedByUserName: String
    let sealedByUserId: UUID
    let createdAtUtc: Date
    /// Cumul de l'exercice ; `nil` pour un Z signé avant la version 3.
    var fiscalYearTotalCents: Int? = nil
}

/// Écrit la chaîne fiscale NF525 (reçus par terminal, journal global). **Aucune méthode n'ouvre de transaction** : l'appelant (`LocalPosAPI`)
/// enveloppe la vente, le reçu et le journal dans un seul `db.transaction`, ce qui sérialise aussi la lecture de fin de chaîne.
struct LocalFiscalRepository {
    let db: SQLiteDatabase

    // MARK: Règlements

    /// Réglé sur la commande : somme nette des règlements (les annulations sont négatives).
    func paidCents(orderId: UUID) throws -> Int {
        try db.query(
            "SELECT COALESCE(SUM(t.Amount), 0) AS total FROM PaymentTenders t JOIN FiscalReceipts r ON r.Id = t.FiscalReceiptId WHERE r.OrderId = ?",
            [.uuid(orderId)]
        ).first?.int("total") ?? 0
    }

    /// TTC des reçus de la commande, hors annulations et hors reçus annulés (`priorFiscalTtcCents` du .NET).
    func priorFiscalTtcCents(orderId: UUID) throws -> Int {
        try db.query(
            """
            SELECT COALESCE(SUM(TotalTtcAmount), 0) AS total FROM FiscalReceipts
            WHERE OrderId = ? AND VoidedReceiptId IS NULL AND Id NOT IN (SELECT VoidedReceiptId FROM FiscalReceipts WHERE VoidedReceiptId IS NOT NULL)
            """,
            [.uuid(orderId)]
        ).first?.int("total") ?? 0
    }

    private static let activeReceipt =
        "r.OrderId = ? AND r.VoidedReceiptId IS NULL AND r.Id NOT IN (SELECT VoidedReceiptId FROM FiscalReceipts WHERE VoidedReceiptId IS NOT NULL)"

    /// TTC déjà couvert par ligne de commande, sur les reçus actifs.
    func coveredByItem(orderId: UUID) throws -> [UUID: Int] {
        let rows = try db.query(
            "SELECT l.OrderItemId, SUM(l.CoveredTtcCents) AS total FROM FiscalReceiptLines l JOIN FiscalReceipts r ON r.Id = l.ReceiptId WHERE \(Self.activeReceipt) GROUP BY l.OrderItemId",
            [.uuid(orderId)]
        )
        return Dictionary(uniqueKeysWithValues: rows.compactMap { row in row.uuid("OrderItemId").map { ($0, row.int("total") ?? 0) } })
    }

    /// La commande a-t-elle un reçu de vente ni annulé ni d'annulation ?
    func hasActiveReceipt(orderId: UUID) throws -> Bool {
        try !db.query("SELECT 1 AS x FROM FiscalReceipts r WHERE \(Self.activeReceipt) LIMIT 1", [.uuid(orderId)]).isEmpty
    }

    /// Règlements d'un reçu dans l'ordre d'écriture.
    func tenders(receiptId: UUID) throws -> [FiscalTenderInput] {
        try db.query("SELECT * FROM PaymentTenders WHERE FiscalReceiptId = ? ORDER BY rowid", [.uuid(receiptId)]).map {
            FiscalTenderInput(
                method: PaymentMethod(rawValue: $0.int("Method") ?? 0) ?? .cash,
                amount: $0.int("Amount") ?? 0, tendered: $0.int("Tendered") ?? 0, change: $0.int("ChangeGiven") ?? 0
            )
        }
    }

    func lines(receiptId: UUID) throws -> [ReceiptLineAmounts] {
        let posix = Locale(identifier: "en_US_POSIX")
        return try db.query("SELECT * FROM FiscalReceiptLines WHERE ReceiptId = ? ORDER BY LineNumber", [.uuid(receiptId)]).map { row in
            ReceiptLineAmounts(
                lineNumber: row.int("LineNumber") ?? 0, orderItemId: row.uuid("OrderItemId") ?? UUID(), label: row.string("Label") ?? "",
                details: row.string("Details") ?? "", quantity: row.int("Quantity") ?? 0, unitPriceCents: row.int("UnitPriceCents") ?? 0,
                discountPercent: Decimal(string: row.string("DiscountPercent") ?? "", locale: posix) ?? 0, isComp: row.bool("IsComp"),
                taxRatePercent: Decimal(string: row.string("TaxRatePercent") ?? "", locale: posix) ?? 0,
                lineTtcCents: row.int("LineTtcCents") ?? 0, lineHtCents: row.int("LineHtCents") ?? 0,
                coveredTtcCents: row.int("CoveredTtcCents") ?? 0, coveredHtCents: row.int("CoveredHtCents") ?? 0,
                paidQuantity: row.int("PaidQuantity") ?? 0, sharedBy: row.int("SharedBy") ?? 1,
                discountAmountCents: row.int("DiscountAmountCents") ?? 0
            )
        }
    }

    /// En-tête à figer (`ReceiptContextBuilder`) : réglages tels que stockés, opérateur de la commande et couverts de sa table ; `nil` si la commande est inconnue.
    func receiptContext(orderId: UUID) throws -> ReceiptContext? {
        guard let order = try db.query(
            "SELECT o.TableNumber, o.Destination, u.Name FROM Orders o LEFT JOIN Users u ON u.Id = o.OperatorId WHERE o.Id = ?", [.uuid(orderId)]
        ).first else { return nil }
        let settings = try db.query("SELECT CompanyName, AddressLines, Siret, VatNumber, CertificateNumber FROM RestaurantSettings WHERE Id = 1").first
        let covers = try db.query("SELECT CoversCount FROM DiningTables WHERE ActiveOrderId = ? LIMIT 1", [.uuid(orderId)]).first?.int("CoversCount") ?? 0
        return ReceiptContext(
            tableNumber: order.string("TableNumber") ?? "", destination: order.int("Destination") ?? 0, operatorName: order.string("Name") ?? "",
            companyName: settings?.string("CompanyName") ?? "", addressLines: settings?.string("AddressLines") ?? "",
            siret: settings?.string("Siret") ?? "", vatNumber: settings?.string("VatNumber") ?? "",
            softwareVersion: LocalPosAPI.softwareVersion, certificateNumber: settings?.string("CertificateNumber") ?? "",
            covers: max(0, covers)
        )
    }

    // MARK: Reçus

    @discardableResult
    func appendReceipt(orderId: UUID, terminalId: String, amounts: FiscalReceiptAmounts, tenders: [FiscalTenderInput], context: ReceiptContext, now: Date) throws -> FiscalReceiptRecord {
        try insertReceipt(orderId: orderId, terminalId: terminalId, amounts: amounts, tenders: tenders, contextJson: context.json, voidedReceiptId: nil, now: now)
    }

    /// Contre-passation. Renvoie `nil` sans rien écrire si le reçu est inconnu, d'un autre terminal, lui-même une annulation ou déjà annulé.
    func voidReceipt(originalId: UUID, terminalId: String, operatorId: UUID, now: Date) throws -> FiscalReceiptRecord? {
        guard let original = try receipt(id: originalId), original.terminalId == terminalId,
              try db.query("SELECT VoidedReceiptId FROM FiscalReceipts WHERE Id = ?", [.uuid(originalId)]).first?.uuid("VoidedReceiptId") == nil,
              try db.query("SELECT 1 AS x FROM FiscalReceipts WHERE VoidedReceiptId = ?", [.uuid(originalId)]).isEmpty
        else { return nil }
        let tenders = try tenders(receiptId: originalId).map {
            FiscalTenderInput(method: $0.method, amount: -$0.amount, tendered: -$0.tendered, change: -$0.change)
        }
        let amounts = FiscalReceiptAmounts(
            ttcCents: -original.ttcCents, htCents: -original.htCents, taxBreakdownJson: FiscalReceiptMath.negatedTaxJson(original.taxBreakdownJson),
            htBreakdownJson: original.htBreakdownJson.map(FiscalReceiptMath.negatedTaxJson),
            lines: try lines(receiptId: originalId).map(\.negated)
        )
        // En-tête de l'original ; un reçu version 1 n'en a pas, il est alors tiré de la commande.
        let contextJson = try db.query("SELECT ContextJson FROM FiscalReceipts WHERE Id = ?", [.uuid(originalId)]).first?.string("ContextJson")
            ?? receiptContext(orderId: original.orderId)?.json
        let voided = try insertReceipt(
            orderId: original.orderId, terminalId: terminalId, amounts: amounts, tenders: tenders, contextJson: contextJson, voidedReceiptId: originalId, operatorId: operatorId, now: now
        )
        try appendJournal(
            eventType: LocalJournalEvents.receiptVoided,
            payloadJson: FiscalJSON.object([
                ("OriginalReceiptId", FiscalJSON.guid(original.id)),
                ("OriginalReceiptNumber", FiscalJSON.string(original.receiptNumber)),
                ("VoidReceiptId", FiscalJSON.guid(voided.id)),
                ("VoidReceiptNumber", FiscalJSON.string(voided.receiptNumber)),
                ("TotalTtcCents", "\(original.ttcCents)"),
            ]),
            terminalId: terminalId, operatorId: operatorId, now: now
        )
        return voided
    }

    /// Le reçu appartient-il à une période déjà clôturée (Z) de son poste ? Miroir de `IsInClosedPeriodAsync` : seule la Z du poste émetteur compte.
    func isInClosedPeriod(receiptId: UUID) throws -> Bool {
        try !db.query(
            """
            SELECT 1 AS x FROM FiscalReceipts r
            WHERE r.Id = ? AND EXISTS (SELECT 1 FROM DailyFiscalClosures c WHERE c.TerminalId = r.TerminalId AND r.CreatedAtUtc <= c.PeriodEndUtc)
            """, [.uuid(receiptId)]
        ).isEmpty
    }

    func receipt(id: UUID) throws -> FiscalReceiptRecord? {
        try db.query("SELECT * FROM FiscalReceipts WHERE Id = ?", [.uuid(id)]).first.flatMap(record)
    }

    /// Identifiant (GUID) ou numéro de reçu (`T01-000001`), comme `POST /api/checkout/receipts/{receiptId}/reprint`.
    func receipt(identifier: String) throws -> FiscalReceiptRecord? {
        if let id = UUID(uuidString: identifier), let found = try receipt(id: id) { return found }
        return try db.query("SELECT * FROM FiscalReceipts WHERE ReceiptNumber = ?", [.text(identifier)]).first.flatMap(record)
    }

    private func insertReceipt(orderId: UUID, terminalId: String, amounts: FiscalReceiptAmounts, tenders: [FiscalTenderInput], contextJson: String?, voidedReceiptId: UUID?, operatorId: UUID? = nil, now: Date) throws -> FiscalReceiptRecord {
        let tail = try db.query(
            "SELECT SequenceNumber, SignatureHash FROM FiscalReceipts WHERE TerminalId = ? ORDER BY SequenceNumber DESC LIMIT 1", [.text(terminalId)]
        ).first
        let sequence = (tail?.int("SequenceNumber") ?? 0) + 1
        let previousHash = tail?.string("SignatureHash") ?? FiscalHashing.genesisHash
        let timestamp = FiscalHashing.roundedToMilliseconds(now)
        let number = (voidedReceiptId == nil ? "\(terminalId)-" : "\(terminalId)-VOID-") + String(format: "%06d", sequence)
        let signature = FiscalHashing.receiptHashV2(ReceiptSignatureV2(
            version: 4, previousHash: previousHash, terminalId: terminalId, sequence: sequence, receiptNumber: number, orderId: orderId,
            voidedReceiptId: voidedReceiptId, ttcCents: amounts.ttcCents, htCents: amounts.htCents,
            timestamp: FiscalHashing.timestampText(timestamp), taxBreakdownJson: amounts.taxBreakdownJson,
            htBreakdownJson: amounts.htBreakdownJson, contextJson: contextJson,
            tenders: tenders.map { .init(method: $0.method.rawValue, amountCents: $0.amount, tenderedCents: $0.tendered, changeCents: $0.change) },
            lines: amounts.lines
        ))
        let id = UUID()
        try db.run(
            """
            INSERT INTO FiscalReceipts (Id, TerminalId, ReceiptNumber, OrderId, SequenceNumber, TotalTtcAmount, TotalHtAmount, TaxBreakdownJson,
                PreviousSignatureHash, SignatureHash, CreatedAtUtc, IsVoid, VoidedReceiptId, HtBreakdownJson, HashVersion, ContextJson)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0, ?, ?, 4, ?)
            """,
            [.uuid(id), .text(terminalId), .text(number), .uuid(orderId), .integer(sequence), .integer(amounts.ttcCents), .integer(amounts.htCents),
             .text(amounts.taxBreakdownJson), .text(previousHash), .text(signature), .text(FiscalHashing.storedText(timestamp)), .uuid(voidedReceiptId),
             amounts.htBreakdownJson.map { .text($0) } ?? .null, .string(contextJson)]
        )
        for line in amounts.lines {
            try db.run(
                """
                INSERT INTO FiscalReceiptLines (Id, ReceiptId, LineNumber, OrderItemId, Label, Details, Quantity, UnitPriceCents, DiscountPercent,
                    IsComp, TaxRatePercent, LineTtcCents, LineHtCents, CoveredTtcCents, CoveredHtCents, PaidQuantity, SharedBy, DiscountAmountCents)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                [.uuid(UUID()), .uuid(id), .integer(line.lineNumber), .uuid(line.orderItemId), .text(line.label), .text(line.details),
                 .integer(line.quantity), .integer(line.unitPriceCents), .text("\(line.discountPercent)"), .integer(line.isComp ? 1 : 0),
                 .text("\(line.taxRatePercent)"), .integer(line.lineTtcCents), .integer(line.lineHtCents), .integer(line.coveredTtcCents),
                 .integer(line.coveredHtCents), .integer(line.paidQuantity), .integer(line.sharedBy), .integer(line.discountAmountCents)]
            )
        }
        for tender in tenders {
            try db.run(
                "INSERT INTO PaymentTenders (Id, FiscalReceiptId, Method, Amount, Tendered, ChangeGiven) VALUES (?, ?, ?, ?, ?, ?)",
                [.uuid(UUID()), .uuid(id), .integer(tender.method.rawValue), .integer(tender.amount), .integer(tender.tendered), .integer(tender.change)]
            )
        }
        // Un par reçu, comme le serveur : permet de voir qu'un reçu a disparu de la base.
        try appendJournal(
            eventType: LocalJournalEvents.receiptIssued,
            payloadJson: FiscalJSON.object([
                ("ReceiptId", FiscalJSON.guid(id)),
                ("ReceiptNumber", FiscalJSON.string(number)),
                ("TerminalId", FiscalJSON.string(terminalId)),
                ("SequenceNumber", "\(sequence)"),
                ("SignatureHash", FiscalJSON.string(signature)),
            ]),
            terminalId: terminalId, operatorId: operatorId, now: now
        )
        return FiscalReceiptRecord(
            id: id, orderId: orderId, terminalId: terminalId, receiptNumber: number, sequence: sequence, ttcCents: amounts.ttcCents,
            htCents: amounts.htCents, taxBreakdownJson: amounts.taxBreakdownJson, htBreakdownJson: amounts.htBreakdownJson, signature: signature,
            createdAtUtc: timestamp, hashVersion: 4, contextJson: contextJson
        )
    }

    private func record(_ row: SQLRow) -> FiscalReceiptRecord? {
        guard let id = row.uuid("Id"), let orderId = row.uuid("OrderId") else { return nil }
        return FiscalReceiptRecord(
            id: id, orderId: orderId, terminalId: row.string("TerminalId") ?? "", receiptNumber: row.string("ReceiptNumber") ?? "",
            sequence: row.int("SequenceNumber") ?? 0, ttcCents: row.int("TotalTtcAmount") ?? 0, htCents: row.int("TotalHtAmount") ?? 0,
            taxBreakdownJson: row.string("TaxBreakdownJson") ?? "{}", htBreakdownJson: row.string("HtBreakdownJson"),
            signature: row.string("SignatureHash") ?? "", createdAtUtc: row.date("CreatedAtUtc") ?? Date(timeIntervalSince1970: 0),
            hashVersion: row.int("HashVersion") ?? 1, contextJson: row.string("ContextJson")
        )
    }

    // MARK: Journal technique (JET)

    func appendJournal(eventType: String, payloadJson: String, terminalId: String?, operatorId: UUID?, now: Date) throws {
        let tail = try db.query("SELECT ChainSequence, EntryHash FROM JournalEntries WHERE ChainSequence IS NOT NULL ORDER BY ChainSequence DESC LIMIT 1").first
        let sequence = (tail?.int("ChainSequence") ?? 0) + 1
        let previousHash = tail?.string("EntryHash") ?? FiscalHashing.genesisHash
        let timestamp = FiscalHashing.roundedToMilliseconds(now)
        let hash = FiscalHashing.jetHash(
            previousHash: previousHash, chainSequence: sequence, eventType: eventType, timestamp: FiscalHashing.timestampText(timestamp),
            terminalId: terminalId, operatorId: operatorId, payloadJson: payloadJson
        )
        try db.run(
            """
            INSERT INTO JournalEntries (Id, LocalSequence, TerminalId, OccurredAtUtc, IdempotencyKey, EventType, PayloadJson, EntryHash, ChainSequence, PreviousHash, OperatorId)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            [.uuid(UUID()), .integer(sequence), .string(terminalId), .text(FiscalHashing.storedText(timestamp)), .text(UUID().uuidString.lowercased()), .text(eventType),
             .text(payloadJson), .text(hash), .integer(sequence), .text(previousHash), .uuid(operatorId)]
        )
    }

    func lastJournalDate(eventType: String) throws -> Date? {
        try db.query("SELECT OccurredAtUtc FROM JournalEntries WHERE EventType = ? ORDER BY ChainSequence DESC LIMIT 1", [.text(eventType)]).first?.date("OccurredAtUtc")
    }

    // MARK: Duplicata

    /// Prochain n° de duplicata du document : le JET fait foi (`DuplicateNumbering.NextAsync` du .NET).
    func nextDuplicateNumber(documentId: UUID) throws -> Int {
        let needle = "%" + FiscalHashing.guidText(documentId) + "%"
        let count = try db.query(
            "SELECT COUNT(*) AS n FROM JournalEntries WHERE EventType = ? AND PayloadJson LIKE ?", [.text(LocalJournalEvents.duplicatePrinted), .text(needle)]
        ).first?.int("n") ?? 0
        let fromJobs = try db.query("SELECT MAX(DuplicateNumber) AS n FROM PrintJobs WHERE DuplicateOfDocumentId = ?", [.uuid(documentId)]).first?.int("n") ?? 0
        return max(count, fromJobs) + 1
    }

    /// Consigne un duplicata de reçu et renvoie son numéro. `printQueued` : un job d'impression l'accompagne dans la même transaction.
    @discardableResult
    func recordDuplicate(of receipt: FiscalReceiptRecord, operatorId: UUID?, now: Date, printQueued: Bool = false) throws -> Int {
        let number = try nextDuplicateNumber(documentId: receipt.id)
        try appendJournal(
            eventType: LocalJournalEvents.duplicatePrinted,
            payloadJson: FiscalJSON.object([
                ("documentId", FiscalJSON.guid(receipt.id)),
                ("documentType", FiscalJSON.string("receipt")),
                ("receiptNumber", FiscalJSON.string(receipt.receiptNumber)),
                ("duplicateNumber", "\(number)"),
                ("printQueued", printQueued ? "true" : "false"),
                ("terminalId", FiscalJSON.string(receipt.terminalId)),
            ]),
            terminalId: receipt.terminalId, operatorId: operatorId, now: now
        )
        return number
    }

    /// Consigne un duplicata de clôture Z et renvoie son numéro (`documentType` « closure », comme le .NET).
    @discardableResult
    func recordClosureDuplicate(of closure: DailyFiscalClosureRecord, operatorId: UUID?, now: Date, printQueued: Bool = false) throws -> Int {
        let number = try nextDuplicateNumber(documentId: closure.id)
        try appendJournal(
            eventType: LocalJournalEvents.duplicatePrinted,
            payloadJson: FiscalJSON.object([
                ("documentId", FiscalJSON.guid(closure.id)),
                ("documentType", FiscalJSON.string("closure")),
                ("closureSequence", "\(closure.sequence)"),
                ("duplicateNumber", "\(number)"),
                ("printQueued", printQueued ? "true" : "false"),
                ("terminalId", FiscalJSON.string(closure.terminalId)),
            ]),
            terminalId: closure.terminalId, operatorId: operatorId, now: now
        )
        return number
    }

    // MARK: Clôtures Z & Rapport X

    struct FiscalSummary {
        let periodStartUtc: Date
        let periodEndUtc: Date
        let totalSalesTtcCents: Int
        let totalSalesHtCents: Int
        let receiptCount: Int
        let vatBreakdown: [String: Money]
        let paymentTotals: [String: Money]
        let perpetualGrandTotalCents: Int
        let taxesSummaryJson: String
        let tenderTotalsJson: String
    }

    func latestClosure(terminalId: String) throws -> DailyFiscalClosureRecord? {
        try db.query(
            "SELECT * FROM DailyFiscalClosures WHERE TerminalId = ? ORDER BY ClosureSequence DESC LIMIT 1",
            [.text(terminalId)]
        ).first.flatMap(closureRecord)
    }

    func receiptCountForClosure(terminalId: String, sequence: Int, periodStartUtc: Date, periodEndUtc: Date) throws -> Int {
        if sequence == 1 {
            return try db.query(
                "SELECT COUNT(*) AS n FROM FiscalReceipts WHERE TerminalId = ? AND CreatedAtUtc <= ?",
                [.text(terminalId), .text(FiscalHashing.storedText(periodEndUtc))]
            ).first?.int("n") ?? 0
        } else {
            return try db.query(
                "SELECT COUNT(*) AS n FROM FiscalReceipts WHERE TerminalId = ? AND CreatedAtUtc > ? AND CreatedAtUtc <= ?",
                [.text(terminalId), .text(FiscalHashing.storedText(periodStartUtc)), .text(FiscalHashing.storedText(periodEndUtc))]
            ).first?.int("n") ?? 0
        }
    }

    func summary(terminalId: String, now: Date) throws -> FiscalSummary {
        let lastClosure = try latestClosure(terminalId: terminalId)
        let periodEnd = now
        // Début de période : fin du dernier Z de tout type (même vide), sinon premier reçu du poste, sinon maintenant (parité .NET).
        let periodStart: Date
        if let lastClosure {
            periodStart = lastClosure.periodEndUtc
        } else if let first = try db.query(
            "SELECT MIN(CreatedAtUtc) AS first FROM FiscalReceipts WHERE TerminalId = ?",
            [.text(terminalId)]
        ).first?.date("first") {
            periodStart = first
        } else {
            periodStart = periodEnd
        }

        let receiptsQuery: String
        let receiptsParams: [SQLValue]
        if lastClosure != nil {
            receiptsQuery = "SELECT * FROM FiscalReceipts WHERE TerminalId = ? AND CreatedAtUtc > ? ORDER BY SequenceNumber"
            receiptsParams = [.text(terminalId), .text(FiscalHashing.storedText(periodStart))]
        } else {
            receiptsQuery = "SELECT * FROM FiscalReceipts WHERE TerminalId = ? ORDER BY SequenceNumber"
            receiptsParams = [.text(terminalId)]
        }
        let receiptRows = try db.query(receiptsQuery, receiptsParams)
        let receipts = receiptRows.compactMap(record)

        let totalTtc = receipts.reduce(0) { $0 + $1.ttcCents }
        let totalHt = receipts.reduce(0) { $0 + $1.htCents }

        var vatCents: [String: Int] = [:]
        for r in receipts {
            let data = Data(r.taxBreakdownJson.utf8)
            if let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                for (rate, val) in dict {
                    let cents: Int = (val as? Int) ?? Int((val as? Double) ?? 0)
                    vatCents[rate, default: 0] += cents
                }
            }
        }
        let vatMoney = vatCents.mapValues { Money(cents: $0) }

        var paymentCents: [String: Int] = [:]
        var paymentMoney: [String: Money] = [:]
        let tenderQuery: String
        let tenderParams: [SQLValue]
        if lastClosure != nil {
            tenderQuery = """
            SELECT t.Method, SUM(t.Amount) AS Total
            FROM PaymentTenders t
            JOIN FiscalReceipts r ON r.Id = t.FiscalReceiptId
            WHERE r.TerminalId = ? AND r.CreatedAtUtc > ?
            GROUP BY t.Method
            """
            tenderParams = [.text(terminalId), .text(FiscalHashing.storedText(periodStart))]
        } else {
            tenderQuery = """
            SELECT t.Method, SUM(t.Amount) AS Total
            FROM PaymentTenders t
            JOIN FiscalReceipts r ON r.Id = t.FiscalReceiptId
            WHERE r.TerminalId = ?
            GROUP BY t.Method
            """
            tenderParams = [.text(terminalId)]
        }
        for row in try db.query(tenderQuery, tenderParams) {
            let rawMethod = row.int("Method") ?? 0
            let method = PaymentMethod(rawValue: rawMethod) ?? .cash
            let serverName: String
            switch method {
            case .cash: serverName = "Cash"
            case .creditCard: serverName = "CreditCard"
            case .mealVoucher: serverName = "MealVoucher"
            case .giftCard: serverName = "GiftCard"
            case .roomCharge: serverName = "RoomCharge"
            }
            let amt = row.int("Total") ?? 0
            paymentCents[serverName, default: 0] += amt
            paymentMoney[serverName, default: .zero] += Money(cents: amt)
        }

        let perpetual = (lastClosure?.perpetualGrandTotalCents ?? 0) + totalTtc

        let sortedVat = vatCents.sorted { $0.key < $1.key }
        let taxesJson = FiscalJSON.object(sortedVat.map { ($0.key, "\($0.value)") })

        let sortedTenders = paymentCents.sorted { $0.key < $1.key }
        let tendersJson = FiscalJSON.object(sortedTenders.map { ($0.key, "\($0.value)") })

        return FiscalSummary(
            periodStartUtc: periodStart,
            periodEndUtc: periodEnd,
            totalSalesTtcCents: totalTtc,
            totalSalesHtCents: totalHt,
            receiptCount: receipts.count,
            vatBreakdown: vatMoney,
            paymentTotals: paymentMoney,
            perpetualGrandTotalCents: perpetual,
            taxesSummaryJson: taxesJson,
            tenderTotalsJson: tendersJson
        )
    }

    func insertClosure(
        terminalId: String,
        managerId: UUID,
        managerName: String,
        fiscalYearStartMonth: Int = 1,
        fiscalYearStartDay: Int = 1,
        calendar deviceCalendar: Calendar = .autoupdatingCurrent,
        now: Date
    ) throws -> DailyFiscalClosureRecord {
        let lastClosure = try latestClosure(terminalId: terminalId)
        let sum = try summary(terminalId: terminalId, now: now)

        // Cumul de l'exercice (port de `ExecuteDailyZClosureAsync`) : Z du poste dont la période commence dans le même exercice.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = deviceCalendar.timeZone
        let yearOf = { (date: Date) in Self.fiscalYearStart(date, month: fiscalYearStartMonth, day: fiscalYearStartDay, calendar: calendar) }
        let yearStart = yearOf(FiscalHashing.roundedToMilliseconds(sum.periodStartUtc))
        let fiscalYearTotal = try db.query("SELECT PeriodStartUtc, TotalSalesTtc FROM DailyFiscalClosures WHERE TerminalId = ?", [.text(terminalId)])
            .filter { $0.date("PeriodStartUtc").map(yearOf) == yearStart }
            .reduce(sum.totalSalesTtcCents) { $0 + ($1.int("TotalSalesTtc") ?? 0) }

        let sequence = (lastClosure?.sequence ?? 0) + 1
        let previousHash = lastClosure?.signatureHash ?? FiscalHashing.genesisHash
        let timestamp = FiscalHashing.roundedToMilliseconds(now)
        let periodStart = FiscalHashing.roundedToMilliseconds(sum.periodStartUtc)
        let signature = FiscalHashing.closureHashV2(ClosureSignatureV2(
            previousHash: previousHash, terminalId: terminalId, sequence: sequence,
            periodStart: FiscalHashing.timestampText(periodStart), periodEnd: FiscalHashing.timestampText(timestamp),
            ttcCents: sum.totalSalesTtcCents, htCents: sum.totalSalesHtCents, perpetualGrandTotalCents: sum.perpetualGrandTotalCents,
            taxesJson: sum.taxesSummaryJson, tendersJson: sum.tenderTotalsJson, sealedByUserId: managerId, sealedByUserName: managerName,
            fiscalYearTotalCents: fiscalYearTotal
        ))
        let id = UUID()
        try db.run(
            """
            INSERT INTO DailyFiscalClosures (
                Id, TerminalId, ClosureSequence, PeriodStartUtc, PeriodEndUtc, TotalSalesTtc, TotalSalesHt,
                TaxesSummaryJson, TenderTotalsJson, PerpetualGrandTotalCents, PreviousSignatureHash, SignatureHash,
                SealedByUserName, SealedByUserId, CreatedAtUtc, HashVersion, FiscalYearTotalCents
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 3, ?)
            """,
            [
                .uuid(id), .text(terminalId), .integer(sequence),
                .text(FiscalHashing.storedText(periodStart)), .text(FiscalHashing.storedText(timestamp)),
                .integer(sum.totalSalesTtcCents), .integer(sum.totalSalesHtCents),
                .text(sum.taxesSummaryJson), .text(sum.tenderTotalsJson),
                .integer(sum.perpetualGrandTotalCents), .text(previousHash), .text(signature),
                .text(managerName), .uuid(managerId), .text(FiscalHashing.storedText(timestamp)), .integer(fiscalYearTotal)
            ]
        )

        try appendJournal(
            eventType: LocalJournalEvents.zClosure,
            payloadJson: FiscalJSON.object([
                ("ClosureId", FiscalJSON.guid(id)),
                ("TerminalId", FiscalJSON.string(terminalId)),
                ("ClosureSequence", "\(sequence)"),
                ("TotalSalesTtcCents", "\(sum.totalSalesTtcCents)"),
                ("PerpetualGrandTotalCents", "\(sum.perpetualGrandTotalCents)"),
                ("SignatureHash", FiscalJSON.string(signature)),
            ]),
            terminalId: terminalId, operatorId: managerId, now: now
        )

        return DailyFiscalClosureRecord(
            id: id,
            terminalId: terminalId,
            sequence: sequence,
            periodStartUtc: periodStart,
            periodEndUtc: timestamp,
            totalSalesTtcCents: sum.totalSalesTtcCents,
            totalSalesHtCents: sum.totalSalesHtCents,
            taxesSummaryJson: sum.taxesSummaryJson,
            tenderTotalsJson: sum.tenderTotalsJson,
            perpetualGrandTotalCents: sum.perpetualGrandTotalCents,
            previousSignatureHash: previousHash,
            signatureHash: signature,
            sealedByUserName: managerName,
            sealedByUserId: managerId,
            createdAtUtc: timestamp,
            fiscalYearTotalCents: fiscalYearTotal
        )
    }

    /// Début de l'exercice contenant `date` (port de `FiscalYearStartUtc`).
    static func fiscalYearStart(_ date: Date, month: Int, day: Int, calendar: Calendar) -> Date {
        let year = calendar.component(.year, from: date)
        let start = calendar.date(from: DateComponents(year: year, month: month, day: day)) ?? date
        return start > date ? (calendar.date(from: DateComponents(year: year - 1, month: month, day: day)) ?? date) : start
    }

    func closureRecord(_ row: SQLRow) -> DailyFiscalClosureRecord? {
        guard let id = row.uuid("Id") else { return nil }
        return DailyFiscalClosureRecord(
            id: id,
            terminalId: row.string("TerminalId") ?? "",
            sequence: row.int("ClosureSequence") ?? 0,
            periodStartUtc: row.date("PeriodStartUtc") ?? Date(timeIntervalSince1970: 0),
            periodEndUtc: row.date("PeriodEndUtc") ?? Date(),
            totalSalesTtcCents: row.int("TotalSalesTtc") ?? 0,
            totalSalesHtCents: row.int("TotalSalesHt") ?? 0,
            taxesSummaryJson: row.string("TaxesSummaryJson") ?? "{}",
            tenderTotalsJson: row.string("TenderTotalsJson") ?? "{}",
            perpetualGrandTotalCents: row.int("PerpetualGrandTotalCents") ?? 0,
            previousSignatureHash: row.string("PreviousSignatureHash") ?? FiscalHashing.genesisHash,
            signatureHash: row.string("SignatureHash") ?? "",
            sealedByUserName: row.string("SealedByUserName") ?? "",
            sealedByUserId: row.uuid("SealedByUserId") ?? UUID(),
            createdAtUtc: row.date("CreatedAtUtc") ?? Date(),
            fiscalYearTotalCents: (row.int("HashVersion") ?? 1) >= 3 ? row.int("FiscalYearTotalCents") : nil
        )
    }

    // MARK: Vérification

    /// Signature attendue d'une ligne de `FiscalReceipts`, selon sa version (`FiscalHashing.ReceiptHash`).
    private func expectedReceiptSignature(_ row: SQLRow) throws -> String {
        let terminal = row.string("TerminalId") ?? "", sequence = row.int("SequenceNumber") ?? 0
        let previous = row.string("PreviousSignatureHash") ?? "", tax = row.string("TaxBreakdownJson") ?? ""
        let timestamp = row.date("CreatedAtUtc").map(FiscalHashing.timestampText) ?? ""
        guard (row.int("HashVersion") ?? 1) >= 2, let id = row.uuid("Id"), let orderId = row.uuid("OrderId") else {
            return FiscalHashing.receiptHash(
                previousHash: previous, terminalId: terminal, sequence: sequence, amountCents: row.int("TotalTtcAmount") ?? 0,
                timestamp: timestamp, taxBreakdownJson: tax
            )
        }
        let tenders = try db.query("SELECT * FROM PaymentTenders WHERE FiscalReceiptId = ?", [.uuid(id)]).map {
            ReceiptSignatureV2.Tender(
                method: $0.int("Method") ?? 0, amountCents: $0.int("Amount") ?? 0, tenderedCents: $0.int("Tendered") ?? 0,
                changeCents: $0.int("ChangeGiven") ?? 0
            )
        }
        return FiscalHashing.receiptHashV2(ReceiptSignatureV2(
            version: min(4, row.int("HashVersion") ?? 2), previousHash: previous, terminalId: terminal, sequence: sequence,
            receiptNumber: row.string("ReceiptNumber") ?? "", orderId: orderId,
            voidedReceiptId: row.uuid("VoidedReceiptId"), ttcCents: row.int("TotalTtcAmount") ?? 0, htCents: row.int("TotalHtAmount") ?? 0,
            timestamp: timestamp, taxBreakdownJson: tax, htBreakdownJson: row.string("HtBreakdownJson"), contextJson: row.string("ContextJson"),
            tenders: tenders, lines: try lines(receiptId: id)
        ))
    }

    /// Signature attendue d'une ligne de `DailyFiscalClosures`, selon sa version (`FiscalHashing.ClosureHash`).
    private func expectedClosureSignature(_ row: SQLRow) -> String {
        let terminal = row.string("TerminalId") ?? "", sequence = row.int("ClosureSequence") ?? 0
        let previous = row.string("PreviousSignatureHash") ?? "", taxes = row.string("TaxesSummaryJson") ?? "{}"
        guard (row.int("HashVersion") ?? 1) >= 2 else {
            return FiscalHashing.receiptHash(
                previousHash: previous, terminalId: terminal, sequence: sequence, amountCents: row.int("TotalSalesTtc") ?? 0,
                timestamp: row.date("CreatedAtUtc").map(FiscalHashing.timestampText) ?? "", taxBreakdownJson: taxes
            )
        }
        return FiscalHashing.closureHashV2(ClosureSignatureV2(
            previousHash: previous, terminalId: terminal, sequence: sequence,
            periodStart: row.date("PeriodStartUtc").map(FiscalHashing.timestampText) ?? "",
            periodEnd: row.date("PeriodEndUtc").map(FiscalHashing.timestampText) ?? "",
            ttcCents: row.int("TotalSalesTtc") ?? 0, htCents: row.int("TotalSalesHt") ?? 0,
            perpetualGrandTotalCents: row.int("PerpetualGrandTotalCents") ?? 0, taxesJson: taxes,
            tendersJson: row.string("TenderTotalsJson") ?? "{}", sealedByUserId: row.uuid("SealedByUserId") ?? UUID(),
            sealedByUserName: row.string("SealedByUserName") ?? "",
            fiscalYearTotalCents: (row.int("HashVersion") ?? 1) >= 3 ? row.int("FiscalYearTotalCents") ?? 0 : nil
        ))
    }

    /// Recalcule les chaînes (reçus par terminal, clôtures Z, JET, clôtures de période, archives). Renvoie les anomalies
    /// (`sequence_gap`, `previous_hash_mismatch`, `signature_mismatch`).
    func verifyChains() throws -> [String] {
        var issues: [String] = []
        let receiptTerminals = try db.query("SELECT DISTINCT TerminalId FROM FiscalReceipts ORDER BY TerminalId").compactMap { $0.string("TerminalId") }
        for terminal in receiptTerminals {
            var previous = FiscalHashing.genesisHash
            var expected = 1
            var version = 1
            for row in try db.query("SELECT * FROM FiscalReceipts WHERE TerminalId = ? ORDER BY SequenceNumber", [.text(terminal)]) {
                let sequence = row.int("SequenceNumber") ?? 0
                let label = "receipt \(terminal)#\(sequence)"
                if sequence != expected { issues.append("\(label): sequence_gap (attendu \(expected))"); expected = sequence }
                if row.string("PreviousSignatureHash") != previous { issues.append("\(label): previous_hash_mismatch") }
                let rowVersion = row.int("HashVersion") ?? 1
                if rowVersion < version { issues.append("\(label): version_downgrade") }
                version = rowVersion
                if try expectedReceiptSignature(row) != row.string("SignatureHash") { issues.append("\(label): signature_mismatch") }
                previous = row.string("SignatureHash") ?? ""
                expected += 1
            }
        }
        let closureTerminals = try db.query("SELECT DISTINCT TerminalId FROM DailyFiscalClosures ORDER BY TerminalId").compactMap { $0.string("TerminalId") }
        for terminal in closureTerminals {
            var previous = FiscalHashing.genesisHash
            var expected = 1
            var version = 1
            for row in try db.query("SELECT * FROM DailyFiscalClosures WHERE TerminalId = ? ORDER BY ClosureSequence", [.text(terminal)]) {
                let sequence = row.int("ClosureSequence") ?? 0
                let label = "closure \(terminal)#\(sequence)"
                if sequence != expected { issues.append("\(label): sequence_gap (attendu \(expected))"); expected = sequence }
                if row.string("PreviousSignatureHash") != previous { issues.append("\(label): previous_hash_mismatch") }
                let rowVersion = row.int("HashVersion") ?? 1
                if rowVersion < version { issues.append("\(label): version_downgrade") }
                version = rowVersion
                if expectedClosureSignature(row) != row.string("SignatureHash") { issues.append("\(label): signature_mismatch") }
                previous = row.string("SignatureHash") ?? ""
                expected += 1
            }
        }
        var previous = FiscalHashing.genesisHash
        var expected = 1
        for row in try db.query("SELECT * FROM JournalEntries WHERE ChainSequence IS NOT NULL ORDER BY ChainSequence") {
            let sequence = row.int("ChainSequence") ?? 0
            let label = "jet#\(sequence)"
            if sequence != expected { issues.append("\(label): sequence_gap (attendu \(expected))"); expected = sequence }
            if row.string("PreviousHash") != previous { issues.append("\(label): previous_hash_mismatch") }
            let hash = FiscalHashing.jetHash(
                previousHash: row.string("PreviousHash") ?? "", chainSequence: sequence, eventType: row.string("EventType") ?? "",
                timestamp: row.date("OccurredAtUtc").map(FiscalHashing.timestampText) ?? "", terminalId: row.string("TerminalId"),
                operatorId: row.uuid("OperatorId"), payloadJson: row.string("PayloadJson") ?? ""
            )
            if hash != row.string("EntryHash") { issues.append("\(label): signature_mismatch") }
            previous = row.string("EntryHash") ?? ""
            expected += 1
        }
        for found in try crossCheckIssues() {
            issues.append("\(found.chain) \(found.terminalId ?? "-") \(found.chainBreak.reference)#\(found.chainBreak.sequenceNumber): \(found.chainBreak.kind)")
        }
        // Clôtures de période et archives : même contrôle que `verifyAllChains` (la restauration d'une sauvegarde les couvre ainsi).
        for status in try periodClosureChainStatuses() + [archiveChainStatus()] {
            guard let broken = status.break else { continue }
            issues.append("\(status.chain) \(status.terminalId ?? "-") \(broken.reference)#\(broken.sequenceNumber): \(broken.kind)")
        }
        return issues
    }

    /// Vérification complète structurée, dans l'ordre du .NET : reçus, Z, clôtures de période, JET, archives.
    func verifyAllChains(now: Date) throws -> FiscalVerificationResult {
        var chainStatuses: [FiscalChainStatus] = []

        // 1. Chaîne des reçus par terminal
        let receiptTerminals = try db.query("SELECT DISTINCT TerminalId FROM FiscalReceipts ORDER BY TerminalId").compactMap { $0.string("TerminalId") }
        if receiptTerminals.isEmpty {
            chainStatuses.append(FiscalChainStatus(chain: "receipts", terminalId: LocalPosAPI.standaloneTerminalId, checkedCount: 0, isValid: true))
        } else {
            for terminal in receiptTerminals {
                var previous = FiscalHashing.genesisHash
                var expected = 1
                var isValid = true
                var chainBreak: FiscalChainBreak?
                var version = 1
                let rows = try db.query("SELECT * FROM FiscalReceipts WHERE TerminalId = ? ORDER BY SequenceNumber", [.text(terminal)])
                for row in rows {
                    let sequence = row.int("SequenceNumber") ?? 0
                    let ref = row.string("ReceiptNumber") ?? "\(terminal)-\(sequence)"
                    if sequence != expected {
                        isValid = false
                        chainBreak = FiscalChainBreak(sequenceNumber: sequence, reference: ref, kind: "sequence_gap")
                        break
                    }
                    if row.string("PreviousSignatureHash") != previous {
                        isValid = false
                        chainBreak = FiscalChainBreak(sequenceNumber: sequence, reference: ref, kind: "previous_hash_mismatch")
                        break
                    }
                    let rowVersion = row.int("HashVersion") ?? 1
                    if rowVersion < version {
                        isValid = false
                        chainBreak = FiscalChainBreak(sequenceNumber: sequence, reference: ref, kind: "version_downgrade")
                        break
                    }
                    version = rowVersion
                    if try expectedReceiptSignature(row) != row.string("SignatureHash") {
                        isValid = false
                        chainBreak = FiscalChainBreak(sequenceNumber: sequence, reference: ref, kind: "signature_mismatch")
                        break
                    }
                    previous = row.string("SignatureHash") ?? ""
                    expected += 1
                }
                chainStatuses.append(FiscalChainStatus(chain: "receipts", terminalId: terminal, checkedCount: rows.count, isValid: isValid, break: chainBreak))
            }
        }

        // 2. Chaîne des clôtures journalières Z par terminal
        let closureTerminals = try db.query("SELECT DISTINCT TerminalId FROM DailyFiscalClosures ORDER BY TerminalId").compactMap { $0.string("TerminalId") }
        if closureTerminals.isEmpty {
            chainStatuses.append(FiscalChainStatus(chain: "z_closures", terminalId: LocalPosAPI.standaloneTerminalId, checkedCount: 0, isValid: true))
        } else {
            for terminal in closureTerminals {
                var previous = FiscalHashing.genesisHash
                var expected = 1
                var isValid = true
                var chainBreak: FiscalChainBreak?
                var version = 1
                let rows = try db.query("SELECT * FROM DailyFiscalClosures WHERE TerminalId = ? ORDER BY ClosureSequence", [.text(terminal)])
                for row in rows {
                    let sequence = row.int("ClosureSequence") ?? 0
                    let ref = "\(terminal)-Z-\(String(format: "%06d", sequence))"
                    if sequence != expected {
                        isValid = false
                        chainBreak = FiscalChainBreak(sequenceNumber: sequence, reference: ref, kind: "sequence_gap")
                        break
                    }
                    if row.string("PreviousSignatureHash") != previous {
                        isValid = false
                        chainBreak = FiscalChainBreak(sequenceNumber: sequence, reference: ref, kind: "previous_hash_mismatch")
                        break
                    }
                    let rowVersion = row.int("HashVersion") ?? 1
                    if rowVersion < version {
                        isValid = false
                        chainBreak = FiscalChainBreak(sequenceNumber: sequence, reference: ref, kind: "version_downgrade")
                        break
                    }
                    version = rowVersion
                    if expectedClosureSignature(row) != row.string("SignatureHash") {
                        isValid = false
                        chainBreak = FiscalChainBreak(sequenceNumber: sequence, reference: ref, kind: "signature_mismatch")
                        break
                    }
                    previous = row.string("SignatureHash") ?? ""
                    expected += 1
                }
                chainStatuses.append(FiscalChainStatus(chain: "z_closures", terminalId: terminal, checkedCount: rows.count, isValid: isValid, break: chainBreak))
            }
        }

        // 3. Clôtures de période (par poste, chaque type depuis la genèse)
        chainStatuses += try periodClosureChainStatuses()

        // 4. Journal des événements techniques (JET)
        var previous = FiscalHashing.genesisHash
        var expected = 1
        var jetValid = true
        var jetBreak: FiscalChainBreak?
        let jetRows = try db.query("SELECT * FROM JournalEntries WHERE ChainSequence IS NOT NULL ORDER BY ChainSequence")
        for row in jetRows {
            let sequence = row.int("ChainSequence") ?? 0
            let ref = "JET-\(sequence)"
            if sequence != expected {
                jetValid = false
                jetBreak = FiscalChainBreak(sequenceNumber: sequence, reference: ref, kind: "sequence_gap")
                break
            }
            if row.string("PreviousHash") != previous {
                jetValid = false
                jetBreak = FiscalChainBreak(sequenceNumber: sequence, reference: ref, kind: "previous_hash_mismatch")
                break
            }
            let hash = FiscalHashing.jetHash(
                previousHash: row.string("PreviousHash") ?? "", chainSequence: sequence, eventType: row.string("EventType") ?? "",
                timestamp: row.date("OccurredAtUtc").map(FiscalHashing.timestampText) ?? "", terminalId: row.string("TerminalId"),
                operatorId: row.uuid("OperatorId"), payloadJson: row.string("PayloadJson") ?? ""
            )
            if hash != row.string("EntryHash") {
                jetValid = false
                jetBreak = FiscalChainBreak(sequenceNumber: sequence, reference: ref, kind: "signature_mismatch")
                break
            }
            previous = row.string("EntryHash") ?? ""
            expected += 1
        }
        chainStatuses.append(FiscalChainStatus(chain: "journal", terminalId: nil, checkedCount: jetRows.count, isValid: jetValid, break: jetBreak))

        // 4 bis. Recoupement reçus / clôtures / JET (suppressions en fin de chaîne)
        for found in try crossCheckIssues() {
            if let index = chainStatuses.firstIndex(where: { $0.chain == found.chain && $0.terminalId == found.terminalId }) {
                let status = chainStatuses[index]
                if status.isValid {
                    chainStatuses[index] = FiscalChainStatus(chain: status.chain, terminalId: status.terminalId, checkedCount: status.checkedCount, isValid: false, break: found.chainBreak)
                }
            } else {
                chainStatuses.append(FiscalChainStatus(chain: found.chain, terminalId: found.terminalId, checkedCount: 0, isValid: false, break: found.chainBreak))
            }
        }

        // 5. Archives (chaîne globale)
        chainStatuses.append(try archiveChainStatus())

        let overallValid = chainStatuses.allSatisfy(\.isValid)
        return FiscalVerificationResult(isValid: overallValid, checkedAtUtc: now, chains: chainStatuses)
    }
}

