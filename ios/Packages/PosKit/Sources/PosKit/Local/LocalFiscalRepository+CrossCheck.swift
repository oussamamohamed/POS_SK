import Foundation

/// Miroir de `FiscalCrossCheck.cs` : recoupe reçus, clôtures et JET, car retirer la fin d'une chaîne la laisse valide.
extension LocalFiscalRepository {
    struct CrossCheckIssue {
        let chain: String
        let terminalId: String?
        let chainBreak: FiscalChainBreak
    }

    private struct Journaled {
        let eventType: String
        let id: UUID
        let terminal: String
        let periodType: String
        let sequence: Int
        let signature: String?
    }

    func crossCheckIssues() throws -> [CrossCheckIssue] {
        let entries = try journaledDocuments()
        let receipts = try db.query("SELECT Id, TerminalId, ReceiptNumber, SequenceNumber, SignatureHash, TotalTtcAmount, CreatedAtUtc FROM FiscalReceipts")
        let zClosures = try db.query("SELECT * FROM DailyFiscalClosures ORDER BY ClosureSequence")
        // Base antérieure à V8 (sauvegarde ancienne restaurée avant migration) : pas de table des périodes.
        let periods = try tableExists("PeriodClosures") ? db.query("SELECT Id, TerminalId, PeriodType, ClosureSequence FROM PeriodClosures") : []
        let signatures = Dictionary(uniqueKeysWithValues: receipts.compactMap { row in row.uuid("Id").map { ($0, row.string("SignatureHash")) } })
        let zIds = Set(zClosures.compactMap { $0.uuid("Id") })
        let periodIds = Set(periods.compactMap { $0.uuid("Id") })
        var issues: [CrossCheckIssue] = []
        func report(_ chain: String, _ terminal: String?, _ sequence: Int, _ reference: String, _ kind: String) {
            issues.append(CrossCheckIssue(chain: chain, terminalId: terminal, chainBreak: FiscalChainBreak(sequenceNumber: sequence, reference: reference, kind: kind)))
        }
        func numbered(_ prefix: String, _ sequence: Int) -> String { "\(prefix)-" + String(format: "%06d", sequence) }
        func periodName(_ row: SQLRow) -> String { row.int("PeriodType") == FiscalPeriodType.monthly.storedValue ? "monthly" : "annual" }

        for entry in entries {
            switch entry.eventType {
            case LocalJournalEvents.receiptIssued:
                if signatures[entry.id] == nil || signatures[entry.id] != entry.signature {
                    report("receipts", entry.terminal, entry.sequence, numbered(entry.terminal, entry.sequence), "missing_receipt")
                }
            case LocalJournalEvents.zClosure:
                if !zIds.contains(entry.id) { report("z_closures", entry.terminal, entry.sequence, numbered("\(entry.terminal)-Z", entry.sequence), "missing_closure") }
            default:
                if !periodIds.contains(entry.id) {
                    report("period_closures", entry.terminal, entry.sequence, numbered("\(entry.terminal)-\(entry.periodType)", entry.sequence), "missing_closure")
                }
            }
        }

        // Sens inverse, exigé à partir du premier numéro journalisé (les bases existantes n'ont pas d'entrée avant).
        let journaledIds = Set(entries.map(\.id))
        let first = Dictionary(entries.map { ("\($0.eventType)|\($0.terminal)|\($0.periodType)", $0.sequence) }, uniquingKeysWith: min)
        func unjournaled(_ rows: [SQLRow], _ eventType: String, sequenceColumn: String, periodType: (SQLRow) -> String, reference: (SQLRow, String, Int) -> String) {
            for row in rows {
                guard let id = row.uuid("Id"), !journaledIds.contains(id) else { continue }
                let terminal = row.string("TerminalId") ?? ""
                let sequence = row.int(sequenceColumn) ?? 0
                guard let minimum = first["\(eventType)|\(terminal)|\(periodType(row))"], sequence >= minimum else { continue }
                report("journal", nil, sequence, reference(row, terminal, sequence), "missing_journal_entry")
            }
        }
        unjournaled(receipts, LocalJournalEvents.receiptIssued, sequenceColumn: "SequenceNumber", periodType: { _ in "" }) { row, _, _ in row.string("ReceiptNumber") ?? "" }
        unjournaled(zClosures, LocalJournalEvents.zClosure, sequenceColumn: "ClosureSequence", periodType: { _ in "" }) { _, terminal, sequence in numbered("\(terminal)-Z", sequence) }
        unjournaled(periods, LocalJournalEvents.periodClosure, sequenceColumn: "ClosureSequence", periodType: periodName) { row, terminal, sequence in
            numbered("\(terminal)-\(periodName(row))", sequence)
        }

        // Total de chaque Z contre les reçus de sa période, avec les bornes du rapport X de l'iPad (début exclu après la première Z).
        for z in zClosures {
            guard let start = z.date("PeriodStartUtc"), let end = z.date("PeriodEndUtc") else { continue }
            let terminal = z.string("TerminalId") ?? ""
            let total = receipts.reduce(0) { sum, row in
                guard row.string("TerminalId") == terminal, let at = row.date("CreatedAtUtc"), z.int("ClosureSequence") == 1 || at > start, at <= end else { return sum }
                return sum + (row.int("TotalTtcAmount") ?? 0)
            }
            if total != z.int("TotalSalesTtc") ?? 0 {
                let sequence = z.int("ClosureSequence") ?? 0
                report("z_closures", terminal, sequence, numbered("\(terminal)-Z", sequence), "total_mismatch")
            }
        }
        return issues
    }

    private func journaledDocuments() throws -> [Journaled] {
        let idKeys = [LocalJournalEvents.receiptIssued: "ReceiptId", LocalJournalEvents.zClosure: "ClosureId", LocalJournalEvents.periodClosure: "PeriodClosureId"]
        return try db.query("SELECT EventType, PayloadJson FROM JournalEntries WHERE ChainSequence IS NOT NULL ORDER BY ChainSequence").compactMap { row in
            let eventType = row.string("EventType") ?? ""
            // Charge utile illisible : la chaîne du JET la signale déjà si elle a été modifiée.
            guard let idKey = idKeys[eventType],
                  let data = row.string("PayloadJson")?.data(using: .utf8),
                  let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let id = (payload[idKey] as? String).flatMap(UUID.init(uuidString:)),
                  let terminal = payload["TerminalId"] as? String,
                  let sequence = payload[eventType == LocalJournalEvents.receiptIssued ? "SequenceNumber" : "ClosureSequence"] as? Int
            else { return nil }
            return Journaled(eventType: eventType, id: id, terminal: terminal, periodType: payload["PeriodType"] as? String ?? "",
                             sequence: sequence, signature: payload["SignatureHash"] as? String)
        }
    }
}
