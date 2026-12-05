using System;
using System.Collections.Generic;
using System.Linq;
using System.Net.Http.Json;
using System.Text.Json;
using System.Threading.Tasks;
using FluentAssertions;
using Xunit;

namespace RestaurantPos.Api.Tests;

public class DemoRecipeSeedTests : IClassFixture<PosApiApplicationFactory>
{
    private readonly PosApiApplicationFactory _factory;

    public DemoRecipeSeedTests(PosApiApplicationFactory factory) => _factory = factory;

    [Theory]
    [InlineData("Salade César Poulet", 1 | 4 | 8 | 64 | 512)]
    [InlineData("Pizza Margherita AOP", 1 | 64)]
    [InlineData("Entrecôte Grillée 300g", 4 | 64 | 2048)]
    [InlineData("Expresso Pur Arabica", 0)]
    public async Task DemoProducts_HaveARecipeAndTheAllergensItImplies(string name, int mask)
    {
        var admin = _factory.CreateClient();
        admin.DefaultRequestHeaders.Add("X-Test-Role", "Admin");

        var products = await admin.GetFromJsonAsync<List<JsonElement>>("/api/catalog/products");
        var product = products!.Single(p => p.GetProperty("name").GetString() == name);

        product.GetProperty("allergensDeclared").GetBoolean().Should().BeTrue();
        product.GetProperty("allergenMask").GetInt32().Should().Be(mask);
        var recipe = await admin.GetFromJsonAsync<JsonElement>($"/api/catalog/products/{product.GetProperty("id").GetGuid()}/recipe");
        recipe.GetProperty("lines").GetArrayLength().Should().BeGreaterThan(0);
    }

    [Fact]
    public async Task DemoIngredients_StartInStock()
    {
        var admin = _factory.CreateClient();
        admin.DefaultRequestHeaders.Add("X-Test-Role", "Admin");

        var ingredients = await admin.GetFromJsonAsync<List<JsonElement>>("/api/stock/ingredients");

        ingredients!.Where(i => !i.GetProperty("isPreparation").GetBoolean())
            .Should().NotBeEmpty().And.OnlyContain(i => i.GetProperty("stockMilli").GetInt64() > 0);
    }
}
