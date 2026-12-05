import Foundation

extension LocalMigrator {
    /// Reçus version 2 (lignes figées et signées) : mêmes colonnes et table que `Program.cs` (`ApplySchema`) du .NET.
    /// Les triggers reprennent `FiscalImmutabilityInterceptor` pour les lignes.
    static let schemaV18 = """
    ALTER TABLE FiscalReceipts ADD COLUMN HashVersion INTEGER NOT NULL DEFAULT 1;
    ALTER TABLE FiscalReceipts ADD COLUMN ContextJson TEXT NULL;
    ALTER TABLE DailyFiscalClosures ADD COLUMN HashVersion INTEGER NOT NULL DEFAULT 1;
    CREATE TABLE FiscalReceiptLines (
        Id TEXT NOT NULL PRIMARY KEY,
        ReceiptId TEXT NOT NULL REFERENCES FiscalReceipts (Id),
        LineNumber INTEGER NOT NULL,
        OrderItemId TEXT NOT NULL,
        Label TEXT NOT NULL,
        Details TEXT NOT NULL,
        Quantity INTEGER NOT NULL,
        UnitPriceCents INTEGER NOT NULL,
        DiscountPercent TEXT NOT NULL,
        IsComp INTEGER NOT NULL,
        TaxRatePercent TEXT NOT NULL,
        LineTtcCents INTEGER NOT NULL,
        LineHtCents INTEGER NOT NULL,
        CoveredTtcCents INTEGER NOT NULL,
        CoveredHtCents INTEGER NOT NULL
    );
    CREATE INDEX IX_FiscalReceiptLines_ReceiptId ON FiscalReceiptLines (ReceiptId);
    CREATE TRIGGER TR_FiscalReceiptLines_NoUpdate BEFORE UPDATE ON FiscalReceiptLines
    BEGIN SELECT RAISE(ABORT, 'NF525 INV-3: Fiscal receipt lines are immutable.'); END;
    CREATE TRIGGER TR_FiscalReceiptLines_NoDelete BEFORE DELETE ON FiscalReceiptLines
    BEGIN SELECT RAISE(ABORT, 'NF525 INV-3: Fiscal receipt lines are immutable.'); END;
    """
}
