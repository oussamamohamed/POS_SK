import Foundation

/// Règlement d'un reçu : moyen (valeur entière de `PaymentTenders.Method`) et montant réglé (`Amount`, pas le montant remis).
struct FecTender: Equatable {
    let method: Int
    let amountCents: Int
}

/// Reçu tel que le FEC le lit : colonnes de `FiscalReceipts`, règlements dans l'ordre d'enregistrement.
struct FecReceipt: Equatable {
    let receiptNumber: String
    let createdAtUtc: Date
    let ttcCents: Int
    let htCents: Int
    let taxBreakdownJson: String
    let htBreakdownJson: String?
    /// `VoidedReceiptId` renseigné : reçu d'annulation.
    let voidsReceipt: Bool
    let tenders: [FecTender]
}

/// Fichier FEC et totaux, comme `FecExportResult`.
struct FecExport: Equatable {
    let fileName: String
    let data: Data
    let totalRecords: Int
    let totalDebitCents: Int
    let totalCreditCents: Int
}

/// Miroir de `FecExportService.GenerateFecAsync` : une écriture par reçu de la période (bornes incluses, inversées si besoin), dans l'ordre
/// des reçus. Vente : HT par taux puis TVA au crédit, règlements au débit, excédent de règlement (pourboire) au crédit du 468600.
/// Annulation (`VoidedReceiptId` ou TTC négatif) : mêmes lignes en valeur absolue, sens inversé.
/// Fins de ligne `\n` (`AppendLine` du serveur macOS/Linux, dernière ligne comprise), UTF-8 sans BOM.
enum LocalFecWriter {
    static func export(receipts: [FecReceipt], from: Date, to: Date, siren: String) -> FecExport {
        let (start, end) = from > to ? (to, from) : (from, to)
        var lines = [LocalFecFormat.header]
        var totalDebit = 0
        var totalCredit = 0
        let selected = receipts.filter { $0.createdAtUtc >= start && $0.createdAtUtc <= end }
        for (index, receipt) in selected.enumerated() {
            let entry = LocalFecFormat.entryNumber(index + 1)
            let date = LocalFecFormat.date(receipt.createdAtUtc)
            let piece = receipt.receiptNumber
            for line in entryLines(receipt) {
                lines.append(LocalFecFormat.line(
                    entry: entry, date: date, account: line.account, pieceRef: piece, label: line.label, debit: line.debit, credit: line.credit
                ))
                totalDebit += line.debit
                totalCredit += line.credit
            }
        }
        let text = lines.map { $0 + "\n" }.joined()
        return FecExport(
            fileName: LocalFecFormat.fileName(siren: siren, end: end), data: Data(text.utf8), totalRecords: lines.count - 1,
            totalDebitCents: totalDebit, totalCreditCents: totalCredit
        )
    }

    private struct EntryLine {
        let account: FecAccount
        let label: String
        let debit: Int
        let credit: Int
    }

    /// `EntryLines` du .NET : lignes comptables d'un reçu, communes au FEC et au CSV des ventes.
    private static func entryLines(_ receipt: FecReceipt) -> [EntryLine] {
        var lines: [EntryLine] = []
        let piece = receipt.receiptNumber
        let isVoid = receipt.voidsReceipt || receipt.ttcCents < 0
        // Montant au crédit pour une vente, au débit pour son annulation ; l'inverse pour les encaissements.
        func revenue(_ account: FecAccount, _ label: String, _ cents: Int) {
            lines.append(EntryLine(account: account, label: label, debit: isVoid ? cents : 0, credit: isVoid ? 0 : cents))
        }
        func settlement(_ account: FecAccount, _ label: String, _ cents: Int) {
            lines.append(EntryLine(account: account, label: label, debit: isVoid ? 0 : cents, credit: isVoid ? cents : 0))
        }

        let items = LocalFecBreakdown.items(
            ttcCents: receipt.ttcCents, htCents: receipt.htCents, taxBreakdownJson: receipt.taxBreakdownJson, htBreakdownJson: receipt.htBreakdownJson
        )
        for item in items {
            let ht = abs(item.htCents)
            let vat = abs(item.vatCents)
            if ht <= 0 && vat <= 0 { continue }
            let rate = LocalFecFormat.rateLabel(item.rate).replacingOccurrences(of: ".", with: ",") // FormatRateForLabel : virgule dans les libellés
            revenue(LocalFecFormat.salesAccount(rate: item.rate), "Vente \(piece) (HT \(rate)%)", ht)
            if vat > 0 { revenue(LocalFecFormat.vatAccount(rate: item.rate), "TVA Collectee \(rate)% \(piece)", vat) }
        }

        if receipt.tenders.isEmpty {
            settlement(LocalFecFormat.cashFallbackAccount, "Reglement Caisse \(piece)", abs(receipt.ttcCents))
            return lines
        }
        for tender in receipt.tenders {
            let label = "Reglement \(LocalFecFormat.methodName(tender.method)) \(piece)"
            settlement(LocalFecFormat.paymentAccount(method: tender.method), label, abs(tender.amountCents))
        }
        // Excédent de règlement (pourboire) : encaissé hors TTC du reçu, dette et non produit ; sans lui l'écriture serait déséquilibrée.
        let tip = receipt.tenders.reduce(0) { $0 + abs($1.amountCents) } - abs(receipt.ttcCents)
        if tip > 0 { revenue(LocalFecFormat.tipsAccount, "Excedent de reglement / pourboire \(piece)", tip) }
        return lines
    }

    private struct DayAccount: Hashable {
        let day: String
        let account: String
    }

    /// Miroir de `GenerateSalesCsvAsync` : un solde par jour local (`yyyy-MM-dd`, bornes incluses) et par compte ; BOM, `;`, CRLF.
    static func salesCsv(receipts: [FecReceipt], firstDay: String, lastDay: String, timeZone: TimeZone) -> FecExport {
        let (first, last) = firstDay > lastDay ? (lastDay, firstDay) : (firstDay, lastDay)
        var balances: [DayAccount: (label: String, cents: Int)] = [:]
        for receipt in receipts {
            let day = LocalFecFormat.day(receipt.createdAtUtc, timeZone: timeZone)
            if day < first || day > last { continue }
            for line in entryLines(receipt) {
                let key = DayAccount(day: day, account: line.account.number)
                var balance = balances[key] ?? (line.account.label, 0)
                balance.cents += line.debit - line.credit
                balances[key] = balance
            }
        }

        var text = "\u{FEFF}Date;Journal;Pièce;Compte;Libellé;Débit;Crédit\r\n"
        var debit = 0, credit = 0, records = 0
        for (key, balance) in balances.sorted(by: { ($0.key.day, $0.key.account) < ($1.key.day, $1.key.account) }) where balance.cents != 0 {
            let amount = LocalFecFormat.amount(abs(balance.cents)).replacingOccurrences(of: ".", with: ",")
            let parts = key.day.split(separator: "-")
            let piece = "VT" + parts.joined()
            text += [
                "\(parts[2])/\(parts[1])/\(parts[0])", "VT", piece, key.account, balance.label,
                balance.cents > 0 ? amount : "", balance.cents < 0 ? amount : "",
            ].joined(separator: ";") + "\r\n"
            debit += max(balance.cents, 0)
            credit += max(-balance.cents, 0)
            records += 1
        }
        let compact = { (day: String) in day.replacingOccurrences(of: "-", with: "") }
        return FecExport(
            fileName: "ventes-\(compact(first))-\(compact(last)).csv", data: Data(text.utf8), totalRecords: records,
            totalDebitCents: debit, totalCreditCents: credit
        )
    }
}
