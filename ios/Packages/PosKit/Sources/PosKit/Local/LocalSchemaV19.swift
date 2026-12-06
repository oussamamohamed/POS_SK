import Foundation

extension LocalMigrator {
    /// Reçus version 3 (paiement par article) : mêmes colonnes que `Program.cs` (`ApplySchema`) du .NET. Les reçus existants gardent les valeurs
    /// par défaut (0 et 1) et leur signature version 2, toujours vérifiable.
    static let schemaV19 = """
    ALTER TABLE FiscalReceiptLines ADD COLUMN PaidQuantity INTEGER NOT NULL DEFAULT 0;
    ALTER TABLE FiscalReceiptLines ADD COLUMN SharedBy INTEGER NOT NULL DEFAULT 1;
    """
}
