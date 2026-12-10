import Foundation

extension LocalMigrator {
    /// Cumul de l'exercice sur le Z (signature version 3) : même colonne que `Program.cs` (`ApplySchema`) du .NET.
    static let schemaV22 = """
    ALTER TABLE DailyFiscalClosures ADD COLUMN FiscalYearTotalCents INTEGER NOT NULL DEFAULT 0;
    """
}
