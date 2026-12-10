using System.Security.Claims;
using FluentAssertions;
using Microsoft.EntityFrameworkCore;
using RestaurantPos.Domain.Entities;
using RestaurantPos.Infrastructure.Persistence;
using RestaurantPos.Infrastructure.Security;
using Xunit;

namespace RestaurantPos.Infrastructure.Tests;

public class OperatorSessionTests
{
    private static AppDbContext NewDb() =>
        new(new DbContextOptionsBuilder<AppDbContext>().UseSqlite(TestDb.Connection(Guid.NewGuid().ToString())).Options);

    private static ClaimsPrincipal For(string claimType, string value) =>
        new(new ClaimsIdentity([new Claim(claimType, value)], "test"));

    [Fact]
    public async Task ActiveOperator_IsAccepted_ThenRefusedOnceDeactivated()
    {
        await using var db = NewDb();
        var user = new User { Name = "Serveur", PinHash = "h", PinSalt = "s" };
        db.Users.Add(user);
        await db.SaveChangesAsync();
        var principal = For("sub", user.Id.ToString());

        (await OperatorSession.IsActiveAsync(db, principal, default)).Should().BeTrue();

        user.IsActive = false;
        await db.SaveChangesAsync();
        (await OperatorSession.IsActiveAsync(db, principal, default)).Should().BeFalse();
    }

    [Fact]
    public async Task UnknownOperator_MissingOrMalformedClaim_AreRefused()
    {
        await using var db = NewDb();
        (await OperatorSession.IsActiveAsync(db, For("sub", Guid.NewGuid().ToString()), default)).Should().BeFalse();
        (await OperatorSession.IsActiveAsync(db, For("sub", "pas-un-guid"), default)).Should().BeFalse();
        (await OperatorSession.IsActiveAsync(db, new ClaimsPrincipal(new ClaimsIdentity()), default)).Should().BeFalse();
        (await OperatorSession.IsActiveAsync(db, null, default)).Should().BeFalse();
    }
}
