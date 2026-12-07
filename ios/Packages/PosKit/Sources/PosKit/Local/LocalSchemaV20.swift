import Foundation

extension LocalMigrator {
    /// Remise en montant sur une ligne et reçus version 4 : mêmes colonnes que `Program.cs` (`ApplySchema`) du .NET. Les reçus existants gardent
    /// la valeur par défaut 0 et leur signature (version 1 à 3), toujours vérifiable ; les triggers d'immuabilité de V18 couvrent la colonne.
    static let schemaV20 = """
    ALTER TABLE OrderItems ADD COLUMN DiscountAmountCents INTEGER NOT NULL DEFAULT 0;
    ALTER TABLE FiscalReceiptLines ADD COLUMN DiscountAmountCents INTEGER NOT NULL DEFAULT 0;
    """
}
