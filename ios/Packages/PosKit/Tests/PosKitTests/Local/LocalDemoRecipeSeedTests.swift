import Foundation
import Testing
@testable import PosKit

@Suite("LocalPosAPI : fiches techniques de démonstration")
struct LocalDemoRecipeSeedTests {
    private func api() async throws -> LocalPosAPI {
        let api = try LocalPosAPI(path: ":memory:", seed: .demoWithRecipes)
        _ = try await api.login(pin: "1234")
        return api
    }

    @Test(arguments: [("Salade César Poulet", 1 | 4 | 8 | 64 | 512), ("Pizza Margherita AOP", 1 | 64), ("Entrecôte 300g", 4 | 64 | 2048), ("Eau Pétillante 50cl", 0)])
    func demoProductsHaveARecipeAndTheAllergensItImplies(name: String, mask: Int) async throws {
        let api = try await api()
        let product = try await localProduct(api, name)
        #expect(product.allergensDeclared && product.allergenMask == mask)
        #expect(try await !api.recipe(productId: product.id).lines.isEmpty)
    }

    @Test func everyProductHasARecipeAndEveryRawIngredientIsInStock() async throws {
        let api = try await api()
        for product in try await api.products() {
            #expect(try await !api.recipe(productId: product.id).lines.isEmpty, "\(product.name)")
        }
        let ingredients = try await api.ingredients()
        #expect(ingredients.contains { $0.isPreparation && $0.unitCostMilliCents > 0 })
        #expect(ingredients.filter { !$0.isPreparation }.allSatisfy { ($0.stockMilli ?? 0) > 0 })
    }

    @Test func plainDemoModeStaysWithoutRecipes() async throws {
        let api = try await makeLocalAPI()
        #expect(try await api.ingredients().isEmpty)
    }
}
