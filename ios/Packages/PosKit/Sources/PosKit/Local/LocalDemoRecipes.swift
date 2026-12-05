import Foundation

/// Ingrédients, préparations et fiches techniques de la démonstration (pendant de `DemoRecipeSeed` côté .NET, sur la carte de `Seed.make()`).
/// Les allergènes des plats sont déduits des fiches. Données inventées : jamais pour une installation réelle.
enum LocalDemoRecipes {
    private static let gluten = 1, eggs = 1 << 2, fish = 1 << 3, soy = 1 << 5, milk = 1 << 6, mustard = 1 << 9, sesame = 1 << 10, sulphites = 1 << 11

    /// Prix en milli-centimes par unité de base (9 €/kg = 900 par g, 0,45 € la pièce = 45 000).
    private static let raw: [(name: String, unit: String, cost: Int64, mask: Int)] = [
        ("Filet de poulet", "g", 900, 0), ("Romaine", "g", 400, 0), ("Parmesan AOP", "g", 2200, milk), ("Croûtons", "g", 600, gluten),
        ("Sauce César", "ml", 800, eggs | fish | mustard), ("Saumon frais", "g", 2800, fish), ("Citron", "piece", 40_000, 0),
        ("Huile d'olive", "ml", 900, 0), ("Aneth", "g", 3000, 0), ("Pain burger", "piece", 45_000, gluten | eggs | sesame),
        ("Bœuf charolais", "g", 1400, 0), ("Foie gras", "g", 4500, 0), ("Oignons confits", "g", 700, sulphites), ("Entrecôte", "g", 2400, 0),
        ("Pommes de terre", "g", 150, 0), ("Huile de friture", "ml", 250, 0), ("Beurre", "g", 900, milk), ("Jaune d'œuf", "piece", 20_000, eggs),
        ("Vinaigre de vin", "ml", 300, sulphites), ("Farine de blé", "g", 120, gluten), ("Levure boulangère", "g", 600, 0),
        ("Sauce tomate", "g", 400, 0), ("Mozzarella fior di latte", "g", 1200, milk), ("Gorgonzola", "g", 1500, milk),
        ("Fromage de chèvre", "g", 1600, milk), ("Basilic", "g", 3000, 0), ("Mascarpone", "g", 1100, milk), ("Œuf", "piece", 20_000, eggs),
        ("Sucre", "g", 150, 0), ("Spéculoos", "g", 900, gluten | soy), ("Café arabica", "g", 2000, 0), ("Chocolat noir", "g", 1600, soy | milk),
        ("Bière IPA", "ml", 450, gluten), ("Vin de Bordeaux", "ml", 1150, sulphites), ("Eau pétillante", "ml", 80, 0),
    ]

    /// Quantités en unité de base (g, ml, pièce) ; le rendement d'une préparation aussi.
    private static let preparations: [(name: String, yield: Int64, lines: [(String, Double)])] = [
        ("Pâte à pizza", 1650, [("Farine de blé", 1000), ("Huile d'olive", 40), ("Levure boulangère", 10)]),
        ("Sauce béarnaise", 600, [("Beurre", 500), ("Jaune d'œuf", 6), ("Vinaigre de vin", 80)]),
    ]

    private static let recipes: [(product: String, lines: [(String, Double)])] = [
        ("Bière Artisanale IPA 33cl", [("Bière IPA", 330)]),
        ("Burger Gourmet Rossini", [("Pain burger", 1), ("Bœuf charolais", 180), ("Foie gras", 40), ("Romaine", 30), ("Oignons confits", 30)]),
        ("Pizza Margherita AOP", [("Pâte à pizza", 250), ("Sauce tomate", 100), ("Mozzarella fior di latte", 125), ("Basilic", 3)]),
        ("Salade César Poulet", [("Filet de poulet", 120), ("Romaine", 150), ("Parmesan AOP", 20), ("Croûtons", 30), ("Sauce César", 40)]),
        ("Tartare de Saumon", [("Saumon frais", 130), ("Citron", 0.5), ("Huile d'olive", 15), ("Aneth", 3)]),
        ("Entrecôte 300g", [("Entrecôte", 300), ("Pommes de terre", 300), ("Huile de friture", 30), ("Sauce béarnaise", 50)]),
        ("Pizza 4 Fromages", [("Pâte à pizza", 250), ("Mozzarella fior di latte", 80), ("Gorgonzola", 40), ("Fromage de chèvre", 40), ("Parmesan AOP", 20)]),
        ("Tiramisu Maison", [("Mascarpone", 80), ("Œuf", 1), ("Sucre", 25), ("Spéculoos", 30), ("Café arabica", 7)]),
        ("Café Gourmand", [("Café arabica", 8), ("Chocolat noir", 20), ("Mascarpone", 30), ("Spéculoos", 15), ("Sucre", 10)]),
        ("Verre Bordeaux AOP 12cl", [("Vin de Bordeaux", 120)]),
        ("Eau Pétillante 50cl", [("Eau pétillante", 500)]),
    ]

    static func seed(_ db: SQLiteDatabase, products: [Product]) throws {
        let stock = LocalStockRepository(db: db)
        var ids: [String: UUID] = [:]
        for item in raw {
            let ingredient = Ingredient(name: item.name, unit: item.unit, unitCostMilliCents: item.cost, allergenMask: item.mask)
            try stock.insert(ingredient)
            ids[item.name] = ingredient.id
            // Stock d'ouverture (100 kg, 100 l ou 1 000 pièces) : sans lui, la première vente met tout le stock en négatif.
            try stock.insert(StockMovement(ingredientId: ingredient.id, kind: StockMovementKind.receipt,
                                           quantityMilli: item.unit == "piece" ? 1_000_000 : 100_000_000,
                                           unitCostMilliCents: item.cost, note: "Stock d'ouverture (données de test)"))
        }

        func lines(_ list: [(String, Double)]) -> [RecipeLine] {
            list.compactMap { name, quantity in ids[name].map { RecipeLine(ingredientId: $0, quantityMilli: Int64(quantity * 1000)) } }
        }
        func allIngredients() throws -> [UUID: Ingredient] { Dictionary(uniqueKeysWithValues: try stock.ingredients().map { ($0.id, $0) }) }

        for preparation in preparations {
            var ingredient = Ingredient(name: preparation.name, isPreparation: true, yieldMilli: preparation.yield * 1000)
            try stock.insert(ingredient)
            ids[preparation.name] = ingredient.id
            let preparationLines = lines(preparation.lines)
            var all = try stock.preparationLines()
            all[ingredient.id] = preparationLines
            ingredient.unitCostMilliCents = try RecipeCostCalculator.preparationUnitCost(ingredient.id, ingredients: try allIngredients(), preparationLines: all)
            try stock.replaceLines(kind: LocalStockRepository.ingredientOwner, owner: ingredient.id, preparationLines)
            try stock.update(ingredient)
        }

        for recipe in recipes {
            guard let product = products.first(where: { $0.name == recipe.product }) else { continue }
            let productLines = lines(recipe.lines)
            let mask = try RecipeCostCalculator.compute(lines: productLines, ingredients: try allIngredients(), preparationLines: try stock.preparationLines()).allergenMask
            try stock.replaceLines(kind: LocalStockRepository.productOwner, owner: product.id, productLines)
            try stock.setProductAllergens(product.id, mask: mask)
        }
    }
}
