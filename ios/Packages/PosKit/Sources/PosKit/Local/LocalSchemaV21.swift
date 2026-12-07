import Foundation

extension LocalMigrator {
    /// Siège par ligne : mêmes colonnes que `Program.cs` (`ApplySchema`) du .NET. Le siège est copié sur l'article du bon cuisine à l'envoi.
    static let schemaV21 = """
    ALTER TABLE OrderItems ADD COLUMN SeatNumber INTEGER NULL;
    ALTER TABLE KitchenTicketItems ADD COLUMN SeatNumber INTEGER NULL;
    """
}
