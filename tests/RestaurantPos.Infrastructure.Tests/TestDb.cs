using System.Collections.Concurrent;
using Microsoft.Data.Sqlite;
using Microsoft.EntityFrameworkCore;
using RestaurantPos.Infrastructure.Persistence;

namespace RestaurantPos.Infrastructure.Tests;

/// <summary>
/// Base SQLite en mémoire par nom, avec le schéma et les triggers de production : les tests passent par le vrai moteur
/// (traduction des requêtes, contraintes, ajout seulement). Deux contextes du même nom partagent la même base.
/// </summary>
public static class TestDb
{
    // shortcut: les connexions restent ouvertes jusqu'à la fin du processus de test ; les fermer si la mémoire devient un problème.
    private static readonly ConcurrentDictionary<string, SqliteConnection> Connections = new();
    private static long _sequence;

    /// <summary>Numéro de reçu unique, pour les reçus fabriqués à la main (unicité terminal + numéro en base).</summary>
    public static long NextSequence() => System.Threading.Interlocked.Increment(ref _sequence);

    /// <summary>Retire les triggers d'ajout seulement de cette base : simule une falsification faite hors de l'application.</summary>
    public static void DropAppendOnlyTriggers(AppDbContext db)
    {
        foreach (var name in db.Database.SqlQueryRaw<string>("SELECT name AS Value FROM sqlite_master WHERE type = 'trigger'").ToList())
        {
            // Nom lu dans sqlite_master, pas une entrée utilisateur.
            var sql = "DROP TRIGGER \"" + name + "\"";
            db.Database.ExecuteSqlRaw(sql);
        }
    }

    public static SqliteConnection Connection(string name) => Connections.GetOrAdd(name, _ =>
    {
        var connection = new SqliteConnection("DataSource=:memory:");
        connection.Open();
        using var db = new AppDbContext(new DbContextOptionsBuilder<AppDbContext>().UseSqlite(connection).Options);
        db.Database.EnsureCreated();
        foreach (var statement in StockSchema.Statements) db.Database.ExecuteSqlRaw(statement);
        foreach (var statement in CashSchema.Statements) db.Database.ExecuteSqlRaw(statement);
        foreach (var statement in FiscalSchema.Statements) db.Database.ExecuteSqlRaw(statement);
        return connection;
    });
}
