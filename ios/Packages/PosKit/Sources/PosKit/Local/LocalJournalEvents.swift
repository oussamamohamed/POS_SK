import Foundation

/// Types d'événements du JET : mêmes valeurs que `JournalEventTypes.cs`. `BACKUP_*` existent aussi côté .NET (`DatabaseBackupWorker`).
enum LocalJournalEvents {
    static let receiptIssued = "RECEIPT_ISSUED"
    static let receiptVoided = "RECEIPT_VOIDED"
    static let duplicatePrinted = "DUPLICATE_PRINTED"
    static let heldOrderVoided = "EVENT_HELD_ORDER_VOIDED"
    static let happyHourActivated = "EVENT_HAPPY_HOUR_OVERRIDE_ACTIVATED"
    static let happyHourStopped = "EVENT_HAPPY_HOUR_OVERRIDE_STOPPED"
    static let orderLineVoided = "ORDER_LINE_VOIDED"
    static let zClosure = "Z_CLOSURE"
    static let backupCompleted = "BACKUP_COMPLETED"
    static let backupFailed = "BACKUP_FAILED"
    static let periodClosure = "PERIOD_CLOSURE"
    static let fecExported = "FEC_EXPORTED"
    static let salesCsvExported = "SALES_CSV_EXPORTED"
    static let archiveCreated = "ARCHIVE_CREATED"
    static let archiveExported = "ARCHIVE_EXPORTED"
    static let chainBreakDetected = "CHAIN_BREAK_DETECTED"
    static let cashSessionOpened = "CASH_SESSION_OPENED"
    static let cashMovement = "CASH_MOVEMENT"
    static let cashCounted = "CASH_COUNTED"
    static let alertCreated = "ALERT_CREATED"
    static let alertResolved = "ALERT_RESOLVED"
}
