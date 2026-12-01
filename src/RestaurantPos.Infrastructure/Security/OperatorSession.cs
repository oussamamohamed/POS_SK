using System.Security.Claims;
using Microsoft.EntityFrameworkCore;
using RestaurantPos.Infrastructure.Persistence;

namespace RestaurantPos.Infrastructure.Security;

public static class OperatorSession
{
    /// <summary>Vrai si le jeton désigne un opérateur existant et actif. Un compte désactivé perd l'accès sans attendre l'expiration du jeton.</summary>
    public static async Task<bool> IsActiveAsync(AppDbContext db, ClaimsPrincipal? principal, CancellationToken ct)
    {
        var raw = principal?.FindFirst(ClaimTypes.NameIdentifier)?.Value ?? principal?.FindFirst("sub")?.Value;
        if (!Guid.TryParse(raw, out var id)) return false;
        return await db.Users.AsNoTracking().AnyAsync(u => u.Id == id && u.IsActive, ct).ConfigureAwait(false);
    }
}
