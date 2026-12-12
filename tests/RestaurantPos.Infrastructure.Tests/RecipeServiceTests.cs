using FluentAssertions;
using Microsoft.EntityFrameworkCore;
using RestaurantPos.Application.Common.Interfaces;
using RestaurantPos.Infrastructure.Persistence;
using RestaurantPos.Infrastructure.Services;
using Xunit;

namespace RestaurantPos.Infrastructure.Tests;

public sealed class RecipeServiceTests
{
    [Fact]
    public async Task SetPreparationRecipe_RecomputesThePreparationsThatUseIt()
    {
        using var db = new AppDbContext(new DbContextOptionsBuilder<AppDbContext>().UseSqlite(TestDb.Connection("RecipeDb_" + Guid.NewGuid().ToString("N"))).Options);
        var service = new RecipeService(db);
        var tomato = await service.CreateIngredientAsync(new IngredientInput("Tomate", "g", 1000, false, null, 0, null, true));
        var sauce = await service.CreateIngredientAsync(new IngredientInput("Sauce", "g", 0, true, 1_000_000, 0, null, true));
        var lasagna = await service.CreateIngredientAsync(new IngredientInput("Base lasagne", "g", 0, true, 1_000_000, 0, null, true));
        var other = await service.CreateIngredientAsync(new IngredientInput("Autre", "g", 0, true, 1_000_000, 0, null, true));
        await service.SetPreparationRecipeAsync(sauce.Id, [new RecipeLineInput(tomato.Id, 1_000_000)]);  // 1 kg de tomate pour 1 kg
        await service.SetPreparationRecipeAsync(lasagna.Id, [new RecipeLineInput(sauce.Id, 1_000_000)]);
        await service.SetPreparationRecipeAsync(other.Id, [new RecipeLineInput(tomato.Id, 1_000_000)]);
        other.UnitCostMilliCents = 4242; // coût posé ailleurs (réception) : une préparation qui n'utilise pas la sauce n'est pas touchée
        await db.SaveChangesAsync();

        await service.SetPreparationRecipeAsync(sauce.Id, [new RecipeLineInput(tomato.Id, 2_000_000)]);

        var costs = await db.Ingredients.AsNoTracking().ToDictionaryAsync(i => i.Id, i => i.UnitCostMilliCents);
        costs[sauce.Id].Should().Be(2000);
        costs[lasagna.Id].Should().Be(2000);
        costs[other.Id].Should().Be(4242);
    }
}
