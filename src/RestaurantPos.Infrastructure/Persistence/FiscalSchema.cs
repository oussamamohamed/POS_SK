using System.Linq;

namespace RestaurantPos.Infrastructure.Persistence;

/// <summary>
/// Tables fiscales en ajout seulement, au niveau SQL : l'intercepteur EF ne voit pas les écritures faites hors de l'application.
/// Mêmes tables que les triggers de l'iPad. Arrête les erreurs et les retouches à la main, pas quelqu'un qui supprime les triggers.
/// </summary>
public static class FiscalSchema
{
    private static readonly string[] Tables =
        ["FiscalReceipts", "FiscalReceiptLines", "PaymentTenders", "DailyFiscalClosures", "PeriodClosures", "FiscalArchives", "JournalEntries"];

    public static readonly string[] Statements =
    [
        .. Tables.SelectMany(table => new[] { "Update", "Delete" }.Select(verb =>
        {
            // Comme l'intercepteur : une entrée de journal ancienne, hors chaîne, reste modifiable.
            var when = table == "JournalEntries" ? " WHEN OLD.ChainSequence IS NOT NULL" : "";
            return $"CREATE TRIGGER IF NOT EXISTS TR_{table}_No{verb} BEFORE {verb.ToUpperInvariant()} ON {table}{when} BEGIN SELECT RAISE(ABORT, 'fiscal_append_only'); END;";
        }))
    ];
}
