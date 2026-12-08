import Foundation
import Observation

/// Plan de salle.
@MainActor @Observable
public final class FloorStore {
    public private(set) var tables: [DiningTable] = []
    /// Bons de cuisine, pour dériver l'état de service des tables (cuisson, retard, mange).
    public private(set) var tickets: [KitchenTicket] = []
    public private(set) var isLoading = false

    private let api: PosAPI
    private let notifier: Notifier
    private let session: SessionStore

    public init(api: PosAPI, notifier: Notifier, session: SessionStore) {
        self.api = api
        self.notifier = notifier
        self.session = session
    }

    /// Tables de salle (le comptoir est géré à part).
    public var diningTables: [DiningTable] {
        tables.filter { !$0.isCounter }.sorted { $0.tableNumber.localizedStandardCompare($1.tableNumber) == .orderedAscending }
    }

    public func serviceState(of table: DiningTable, now: Date = Date()) -> TableServiceState {
        TableServiceState.of(table, tickets: tickets, now: now)
    }

    /// Clients présents (couverts des tables occupées).
    public var guestsCount: Int { diningTables.filter { $0.status != .free }.reduce(0) { $0 + $1.coversCount } }

    public func foodWaitingCount(now: Date = Date()) -> Int {
        diningTables.filter { [.cooking, .late].contains(serviceState(of: $0, now: now)) }.count
    }

    public var occupiedCount: Int { diningTables.filter { $0.status != .free }.count }
    public var openTotal: Money { diningTables.reduce(.zero) { $0 + $1.activeOrderTotalTtc } }

    public func load() async {
        isLoading = true
        defer { isLoading = false }
        do { tables = try await api.tables() } catch { notifier.error(L10n.string("floor.load_error")) }
        // Sans droit sur la cuisine : l'écran retombe sur les états de base de la table.
        tickets = (try? await api.kitchenTickets()) ?? []
    }

    public func addTable(number: String, capacity: Int) async -> Bool {
        let trimmed = number.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { notifier.warning(L10n.string("floor.number_required")); return false }
        guard !tables.contains(where: { $0.tableNumber.caseInsensitiveCompare(trimmed) == .orderedSame }) else {
            notifier.warning(String(format: L10n.string("floor.table_exists"), trimmed))
            return false
        }
        do {
            try await api.createTable(number: trimmed, capacity: max(1, capacity))
            notifier.success(String(format: L10n.string("floor.table_created"), trimmed))
            await load()
            return true
        } catch {
            notifier.error(error)
            return false
        }
    }

    /// Ouvre une table libre avec un nombre de couverts.
    public func open(_ table: DiningTable, covers: Int) async -> Bool {
        do {
            try await api.openTable(number: table.tableNumber, covers: max(1, covers), operatorId: session.currentOperator?.id, waiterName: session.currentOperator?.name)
            await load()
            return true
        } catch {
            notifier.error(error)
            return false
        }
    }
}

/// Écran cuisine (KDS).
@MainActor @Observable
public final class KitchenStore {
    public private(set) var tickets: [KitchenTicket] = []
    public var stationFilter: String?
    public private(set) var lastRefresh: Date?

    private let api: PosAPI
    private let notifier: Notifier

    public init(api: PosAPI, notifier: Notifier) {
        self.api = api
        self.notifier = notifier
    }

    public var stations: [String] { Array(Set(tickets.map(\.stationId))).sorted() }

    public func tickets(in status: TicketStatus) -> [KitchenTicket] {
        tickets
            .filter { $0.status == status && (stationFilter == nil || $0.stationId == stationFilter) }
            .sorted { ($0.dispatchedAtUtc ?? .distantPast) < ($1.dispatchedAtUtc ?? .distantPast) }
    }

    public func load() async {
        do {
            tickets = try await api.kitchenTickets()
            lastRefresh = Date()
        } catch {
            notifier.error(L10n.string("kitchen.load_error"))
        }
    }

    /// Fait avancer un bon : En attente → En préparation → Prêt → Servi.
    public func bump(_ ticket: KitchenTicket) async {
        do {
            try await api.bumpTicket(id: ticket.id)
            let status = ticket.status == .ready ? L10n.string("kitchen.status_served") : L10n.string("kitchen.status_advanced")
            notifier.success(String(format: L10n.string("kitchen.ticket_bumped"), ticket.tableNumber, status))
            await load()
        } catch {
            notifier.error(error)
        }
    }
}

/// Rapports X / clôtures Z (NF525) et export FEC.
@MainActor @Observable
public final class FiscalStore {
    public private(set) var report: FiscalReport?
    public private(set) var isSealed = false
    public private(set) var isWorking = false
    public private(set) var fecStatus: String?
    public private(set) var exportedFile: URL?
    public private(set) var verificationResult: FiscalVerificationResult?
    public private(set) var lastDuplicateNumber: Int?
    /// ZIP d'archive prêt à partager (`ShareLink`).
    public private(set) var exportedArchiveFile: URL?
    /// Dernier verdict de vérification d'un fichier d'archive, affiché sous la liste.
    public private(set) var archiveVerification: ArchiveVerificationResult?
    /// Plafond du fichier choisi pour la vérification, lu entièrement en mémoire.
    /// ponytail: une archive mensuelle de restaurant pèse quelques Mo, 64 Mo couvre une annuelle chargée ; au-delà, lire par morceaux.
    public var maxArchiveFileBytes = 64 << 20

    private let api: PosAPI
    private let notifier: Notifier
    private let session: SessionStore
    private let settings: TerminalSettings

    public init(api: PosAPI, notifier: Notifier, session: SessionStore, settings: TerminalSettings) {
        self.api = api
        self.notifier = notifier
        self.session = session
        self.settings = settings
    }

    public func loadLatest() async {
        do {
            if let closure = try await api.latestClosure(terminalId: settings.terminalId) {
                report = closure
                isSealed = true
            } else {
                await previewX()
            }
        } catch {
            await previewX()
        }
    }

    public func previewX() async {
        lastDuplicateNumber = nil
        do {
            report = try await api.xReport(terminalId: settings.terminalId)
            isSealed = false
        } catch {
            notifier.error(error)
        }
    }

    public func executeZ() async -> Bool {
        guard let op = session.currentOperator, op.role.isManager else {
            notifier.error(L10n.string("fiscal.z_closure_forbidden"))
            return false
        }
        isWorking = true
        defer { isWorking = false }
        do {
            var closure = try await api.zClosure(terminalId: settings.terminalId, managerId: op.id, managerName: op.name)
            closure.terminalId = closure.terminalId ?? settings.terminalId
            report = closure
            isSealed = true
            lastDuplicateNumber = nil
            notifier.success(String(format: L10n.string("fiscal.z_closure_done"), closure.closureSequence ?? 0))
            if closure.printQueued == false { notifier.warning(L10n.string("payment.print_not_queued")) }
            return true
        } catch {
            notifier.error(error)
            return false
        }
    }

    public func printX() async { await sendPrint { try await self.api.printXReport(terminalId: self.settings.terminalId) } }

    public func reprintZ() async {
        do {
            let res = try await self.api.reprintLatestClosure(terminalId: self.settings.terminalId)
            lastDuplicateNumber = res.duplicateNumber
            if res.printQueued {
                notifier.success(String(format: L10n.string("fiscal.duplicate_queued"), "\(res.duplicateNumber)"))
            } else {
                notifier.warning(L10n.string("payment.print_not_queued"))
            }
        } catch {
            notifier.error(error)
        }
    }

    @discardableResult
    public func reprintReceipt(receiptIdentifier: String) async -> Bool {
        isWorking = true
        defer { isWorking = false }
        do {
            let res = try await self.api.reprintReceipt(receiptIdentifier: receiptIdentifier)
            lastDuplicateNumber = res.duplicateNumber
            if res.printQueued {
                notifier.success(String(format: L10n.string("fiscal.receipt_reprinted_success"), "\(res.duplicateNumber)"))
            } else {
                notifier.warning(L10n.string("payment.print_not_queued"))
            }
            return true
        } catch {
            notifier.error(error)
            return false
        }
    }

    private func sendPrint(_ send: () async throws -> Bool) async {
        do {
            if try await send() { notifier.success(L10n.string("fiscal.print_queued")) }
            else { notifier.warning(L10n.string("payment.print_not_queued")) }
        } catch {
            notifier.error(error)
        }
    }

    /// CSV des ventes pour l'expert-comptable ; même emplacement d'état et de partage que le FEC.
    public func exportSalesCsv(from: Date, to: Date) async {
        isWorking = true
        exportedFile = nil
        fecStatus = nil
        defer { isWorking = false }
        do {
            let (name, data) = try await api.exportSalesCsv(from: from, to: to)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(SafeFileName.sanitized(name, fallback: "ventes.csv"))
            try data.write(to: url, options: .atomic)
            exportedFile = url
            fecStatus = String(format: L10n.string("fiscal.sales_csv_ready"), url.lastPathComponent)
        } catch {
            fecStatus = L10n.string("fiscal.sales_csv_error")
            notifier.error(error)
        }
    }

    /// Export FEC : SIREN des réglages ramené aux chiffres ASCII, société facultative (journalisée seulement), fichier écrit sous un nom sûr
    /// dans le dossier temporaire.
    public func exportFec(from: Date, to: Date, company: String? = nil) async {
        isWorking = true
        exportedFile = nil
        fecStatus = L10n.string("fiscal.fec_generating")
        defer { isWorking = false }
        do {
            let trimmedCompany = company?.trimmingCharacters(in: .whitespacesAndNewlines)
            let (name, data) = try await api.exportFec(
                from: from, to: to, siren: Siren.normalized(settings.siren), company: trimmedCompany?.isEmpty == false ? trimmedCompany : nil
            )
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(SafeFileName.sanitized(name, fallback: "FEC.txt"))
            try data.write(to: url, options: .atomic)
            exportedFile = url
            fecStatus = String(format: L10n.string("fiscal.fec_generated"), url.lastPathComponent)
            notifier.success(String(format: L10n.string("fiscal.fec_ready"), url.lastPathComponent))
        } catch APIError.forbidden, APIError.unauthorized {
            fecStatus = L10n.string("fiscal.fec_forbidden_status")
            notifier.error(L10n.string("fiscal.fec_forbidden"))
        } catch {
            fecStatus = L10n.string("fiscal.fec_error")
            notifier.error(error)
        }
    }

    public func verify() async -> Bool {
        guard let op = session.currentOperator, op.role.isManager else {
            notifier.error(L10n.string("fiscal.verify_forbidden"))
            return false
        }
        isWorking = true
        defer { isWorking = false }
        do {
            let result = try await api.verifyChains()
            verificationResult = result
            if result.isValid {
                notifier.success(L10n.string("fiscal.verification_success"))
            } else {
                notifier.error(L10n.string("fiscal.verification_failed"))
            }
            return result.isValid
        } catch {
            notifier.error(error)
            return false
        }
    }

    public private(set) var periodClosures: [FiscalPeriodClosure] = []

    public func loadPeriodClosures(type: FiscalPeriodType? = nil) async {
        do {
            periodClosures = try await api.periodClosures(terminalId: settings.terminalId, periodType: type).sorted { $0.createdAtUtc > $1.createdAtUtc }
        } catch {
            if (error as? APIError)?.isUnsupported != true {
                notifier.error(error)
            }
        }
    }

    public func executePeriodClosure(type: FiscalPeriodType, key: String) async -> Bool {
        guard let op = session.currentOperator, op.role.isManager else {
            notifier.error(L10n.string("fiscal.period_closure_forbidden"))
            return false
        }
        isWorking = true
        defer { isWorking = false }
        do {
            let closure = try await api.executePeriodClosure(
                terminalId: settings.terminalId, periodType: type, periodKey: key.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            periodClosures.insert(closure, at: 0)
            notifier.success(L10n.string("fiscal.period_closure_success"))
            return true
        } catch {
            notifier.error(error)
            return false
        }
    }

    public private(set) var archives: [FiscalArchive] = []

    public func loadArchives() async {
        do {
            archives = try await api.archives()
        } catch {
            if (error as? APIError)?.isUnsupported != true {
                notifier.error(error)
            }
        }
    }

    @discardableResult
    public func createArchive(periodClosureId: UUID) async -> Bool {
        guard let op = session.currentOperator, op.role.isManager else {
            notifier.error(L10n.string("fiscal.archive_forbidden"))
            return false
        }
        isWorking = true
        defer { isWorking = false }
        do {
            let archive = try await api.createArchive(periodClosureId: periodClosureId)
            archives.insert(archive, at: 0)
            notifier.success(L10n.string("fiscal.archive_created_success"))
            return true
        } catch {
            notifier.error(error)
            return false
        }
    }

    public func verifyArchive(data: Data, fileName: String) async -> ArchiveVerificationResult? {
        isWorking = true
        defer { isWorking = false }
        do {
            let res = try await api.verifyArchive(data: data, fileName: fileName)
            archiveVerification = res
            if res.isValid {
                notifier.success(L10n.string("fiscal.archive_valid"))
            } else if res.reason == "hash_mismatch" {
                notifier.error(L10n.string("fiscal.archive_hash_mismatch"))
            } else if res.reason == "unknown_archive" {
                notifier.error(L10n.string("fiscal.archive_unknown"))
            } else if res.reason == "chain_break" {
                notifier.error(L10n.string("fiscal.archive_chain_break"))
            } else {
                notifier.error(res.reason ?? L10n.string("errors.unknown"))
            }
            return res
        } catch {
            notifier.error(error)
            return nil
        }
    }

    /// Prépare le ZIP d'une archive pour le partage.
    @discardableResult
    public func shareArchive(id: UUID) async -> Bool {
        do {
            // Copie jetable sous un nom sûr : l'original (preuve fiscale) n'est jamais exposé à la feuille de partage.
            let original = try await api.archiveFile(id: id)
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("archive-share-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let copy = folder.appendingPathComponent(SafeFileName.sanitized(original.lastPathComponent, fallback: "archive.zip"))
            try FileManager.default.copyItem(at: original, to: copy)
            exportedArchiveFile = copy
            return true
        } catch {
            exportedArchiveFile = nil
            notifier.error(error)
            return false
        }
    }

    /// Vérifie un fichier choisi (`.fileImporter`) : taille contrôlée avant lecture, l'accès au fichier reste à la charge de l'appelant.
    public func verifyArchiveFile(at url: URL) async -> ArchiveVerificationResult? {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else {
            notifier.error(L10n.string("fiscal.archive_unreadable_file"))
            return nil
        }
        guard size <= maxArchiveFileBytes else {
            notifier.error(L10n.string("fiscal.archive_too_large"))
            return nil
        }
        guard let data = try? Data(contentsOf: url) else {
            notifier.error(L10n.string("fiscal.archive_unreadable_file"))
            return nil
        }
        return await verifyArchive(data: data, fileName: url.lastPathComponent)
    }
}
