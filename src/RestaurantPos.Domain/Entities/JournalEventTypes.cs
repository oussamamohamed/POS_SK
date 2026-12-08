namespace RestaurantPos.Domain.Entities;

public static class JournalEventTypes
{
    public const string ServerStarted = "SERVER_STARTED";
    public const string ServerStopped = "SERVER_STOPPED";
    public const string LoginSucceeded = "LOGIN_SUCCEEDED";
    public const string LoginFailed = "LOGIN_FAILED";
    public const string ChainBreakDetected = "CHAIN_BREAK_DETECTED";
    public const string PeriodClosure = "PERIOD_CLOSURE";
    public const string ZClosure = "Z_CLOSURE";
    public const string ArchiveCreated = "ARCHIVE_CREATED";
    public const string ArchiveExported = "ARCHIVE_EXPORTED";
    public const string FecExported = "FEC_EXPORTED";
    public const string SalesCsvExported = "SALES_CSV_EXPORTED";
    public const string TaxRateChanged = "TAX_RATE_CHANGED";
    public const string FiscalSettingsChanged = "FISCAL_SETTINGS_CHANGED";
    /// <summary>Un par reçu signé (vente et annulation) : permet de voir qu'un reçu a disparu de la base.</summary>
    public const string ReceiptIssued = "RECEIPT_ISSUED";
    public const string ReceiptVoided = "RECEIPT_VOIDED";
    public const string OrderLineVoided = "ORDER_LINE_VOIDED";
    public const string DuplicatePrinted = "DUPLICATE_PRINTED";
    public const string DevicePaired = "DEVICE_PAIRED";
    public const string DeviceRevoked = "DEVICE_REVOKED";

    // Caisse et alertes (journal technique non fiscal, même formule de chaîne)
    public const string CashSessionOpened = "CASH_SESSION_OPENED";
    public const string CashMovement = "CASH_MOVEMENT";
    public const string CashCounted = "CASH_COUNTED";
    public const string AlertCreated = "ALERT_CREATED";
    public const string AlertResolved = "ALERT_RESOLVED";

    // Sauvegarde chiffrée de la base (serveur et iPad autonome)
    public const string BackupCompleted = "BACKUP_COMPLETED";
    public const string BackupFailed = "BACKUP_FAILED";

    // Événements existants conservés
    public const string EventHeldOrderVoided = "EVENT_HELD_ORDER_VOIDED";
    public const string EventHappyHourActivated = "EVENT_HAPPY_HOUR_OVERRIDE_ACTIVATED";
    public const string EventHappyHourDeactivated = "EVENT_HAPPY_HOUR_OVERRIDE_STOPPED";
}
