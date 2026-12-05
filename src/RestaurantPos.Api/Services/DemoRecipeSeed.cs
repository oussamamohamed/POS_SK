using System.Collections.Generic;
using System.Linq;
using System.Threading.Tasks;
using Microsoft.EntityFrameworkCore;
using RestaurantPos.Application.Common.Interfaces;
using RestaurantPos.Infrastructure.Persistence;

namespace RestaurantPos.Api.Services;

/// <summary>Données de test : ingrédients, préparations et fiches techniques des plats de démonstration. Les allergènes des plats sont déduits des fiches.</summary>
internal static class DemoRecipeSeed
{
    private const int Gluten = 1, Eggs = 1 << 2, Fish = 1 << 3, Soy = 1 << 5, Milk = 1 << 6, Mustard = 1 << 9, Sesame = 1 << 10, Sulphites = 1 << 11;

    // Prix en milli-centimes par unité de base (9 €/kg = 900 par g, 0,45 € la pièce = 45 000).
    private static readonly (string Name, string Unit, long Cost, int Mask)[] Raw =
    [
        ("Filet de poulet", "g", 900, 0), ("Romaine", "g", 400, 0), ("Parmesan AOP", "g", 2200, Milk), ("Croûtons", "g", 600, Gluten),
        ("Sauce César", "ml", 800, Eggs | Fish | Mustard), ("Saumon frais", "g", 2800, Fish), ("Citron", "piece", 40_000, 0),
        ("Huile d'olive", "ml", 900, 0), ("Aneth", "g", 3000, 0), ("Pain burger", "piece", 45_000, Gluten | Eggs | Sesame),
        ("Bœuf charolais", "g", 1400, 0), ("Foie gras", "g", 4500, 0), ("Oignons confits", "g", 700, Sulphites), ("Entrecôte", "g", 2400, 0),
        ("Pommes de terre", "g", 150, 0), ("Huile de friture", "ml", 250, 0), ("Beurre", "g", 900, Milk), ("Jaune d'œuf", "piece", 20_000, Eggs),
        ("Vinaigre de vin", "ml", 300, Sulphites), ("Farine de blé", "g", 120, Gluten), ("Levure boulangère", "g", 600, 0),
        ("Sauce tomate", "g", 400, 0), ("Mozzarella fior di latte", "g", 1200, Milk), ("Basilic", "g", 3000, 0), ("Jambon blanc", "g", 1300, 0),
        ("Champignons", "g", 700, 0), ("Mascarpone", "g", 1100, Milk), ("Œuf", "piece", 20_000, Eggs), ("Sucre", "g", 150, 0),
        ("Spéculoos", "g", 900, Gluten | Soy), ("Café arabica", "g", 2000, 0), ("Chocolat Valrhona", "g", 1600, Soy | Milk),
        ("Glace vanille", "g", 800, Milk | Eggs), ("Bière IPA", "ml", 450, Gluten), ("Vin de Bordeaux", "ml", 1150, Sulphites)
    ];

    // Quantités en unité de base (g, ml, pièce) ; le rendement d'une préparation aussi.
    private static readonly (string Name, long Yield, (string, decimal)[] Lines)[] Preparations =
    [
        ("Pâte à pizza", 1650, [("Farine de blé", 1000), ("Huile d'olive", 40), ("Levure boulangère", 10)]),
        ("Sauce béarnaise", 600, [("Beurre", 500), ("Jaune d'œuf", 6), ("Vinaigre de vin", 80)])
    ];

    private static readonly (string Product, (string, decimal)[] Lines)[] Recipes =
    [
        ("Salade César Poulet", [("Filet de poulet", 120), ("Romaine", 150), ("Parmesan AOP", 20), ("Croûtons", 30), ("Sauce César", 40)]),
        ("Tartare de Saumon Frais", [("Saumon frais", 130), ("Citron", 0.5m), ("Huile d'olive", 15), ("Aneth", 3)]),
        ("Burger Gourmet Rossini", [("Pain burger", 1), ("Bœuf charolais", 180), ("Foie gras", 40), ("Romaine", 30), ("Oignons confits", 30)]),
        ("Entrecôte Grillée 300g", [("Entrecôte", 300), ("Pommes de terre", 300), ("Huile de friture", 30), ("Sauce béarnaise", 50)]),
        ("Pizza Margherita AOP", [("Pâte à pizza", 250), ("Sauce tomate", 100), ("Mozzarella fior di latte", 125), ("Basilic", 3)]),
        ("Pizza Reine Royale", [("Pâte à pizza", 250), ("Sauce tomate", 100), ("Mozzarella fior di latte", 100), ("Jambon blanc", 80), ("Champignons", 60)]),
        ("Tiramisu Spéculos Maison", [("Mascarpone", 80), ("Œuf", 1), ("Sucre", 25), ("Spéculoos", 30), ("Café arabica", 7)]),
        ("Fondant Chocolat Valrhona", [("Chocolat Valrhona", 60), ("Beurre", 30), ("Œuf", 1), ("Sucre", 25), ("Farine de blé", 15), ("Glace vanille", 60)]),
        ("Bière Artisanale IPA 33cl", [("Bière IPA", 330)]),
        ("Verre Bordeaux AOP 12cl", [("Vin de Bordeaux", 120)]),
        ("Expresso Pur Arabica", [("Café arabica", 8)])
    ];

    /// <summary>Ne fait rien dès qu'un ingrédient existe : une base déjà renseignée n'est jamais modifiée.</summary>
    public static async Task SeedAsync(AppDbContext db, IRecipeService recipes, IStockService stock)
    {
        if (await db.Ingredients.AnyAsync()) return;

        var ids = new Dictionary<string, System.Guid>();
        foreach (var (name, unit, cost, mask) in Raw)
        {
            var ingredient = await recipes.CreateIngredientAsync(new IngredientInput(name, unit, cost, false, null, mask, null, true));
            ids[name] = ingredient.Id;
            // Stock d'ouverture (100 kg, 100 l ou 1 000 pièces) : sans lui, la première vente met tout le stock en négatif.
            await stock.ReceiveAsync(ingredient.Id, unit == "piece" ? 1_000_000 : 100_000_000, cost, "Stock d'ouverture (données de test)", null);
        }

        List<RecipeLineInput> ToLines((string Name, decimal Quantity)[] lines) =>
            lines.Select(l => new RecipeLineInput(ids[l.Name], (long)(l.Quantity * 1000))).ToList();

        foreach (var (name, yield, lines) in Preparations)
        {
            var preparation = await recipes.CreateIngredientAsync(new IngredientInput(name, "g", 0, true, yield * 1000, 0, null, true));
            ids[name] = preparation.Id;
            await recipes.SetPreparationRecipeAsync(preparation.Id, ToLines(lines));
        }

        foreach (var (productName, lines) in Recipes)
        {
            var product = await db.Products.FirstOrDefaultAsync(p => p.Name == productName);
            if (product is not null) await recipes.SetProductRecipeAsync(product.Id, ToLines(lines));
        }
    }
}
