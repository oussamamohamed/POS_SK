import XCTest

/// Paiement par article en salle (backend en mémoire) : une pizza à 12,50 € payée à trois, puis à deux sur le reste, puis seule.
final class PayByItemUITests: PosUITestCase {
    private let pizza = "Pizza Margherita AOP"

    private func openTable(_ number: String) {
        tap("nav.floor")
        tap("table.\(number)")
        tap("covers.3")
        tap("covers.confirm")
        waitLabel("ticket.title", contains: "Table \(number)")
    }

    private func startByItem() {
        tap("ticket.pay")
        app.buttons["Par article"].tap()
    }

    private func pickPizza(sharedBy: String) {
        tap("item.line.\(pizza)")
        waitLabel("item.shared.\(pizza)", contains: sharedBy)
    }

    func testPayByItemSharedBottleThenRestSettlesTheTable() {
        launch()
        openTable("T1")
        addProduct(pizza)
        startByItem()

        tap("item.line.\(pizza)")
        tap("item.shared.\(pizza).plus")
        tap("item.shared.\(pizza).plus")
        waitLabel("payment.amount", contains: "4,17")
        screenshot("Par article : pizza à trois")
        tap("payment.validate")
        waitLabel("result.remaining", contains: "8,33")
        tap("result.done")

        // Les autres se partagent le reste : « précédent − 1 » convives proposés.
        pickPizza(sharedBy: "2")
        waitLabel("payment.amount", contains: "4,17")
        tap("payment.validate")
        waitLabel("result.remaining", contains: "4,16")
        tap("result.done")

        pickPizza(sharedBy: "1")
        waitLabel("payment.amount", contains: "4,16")
        tap("payment.validate")
        tap("result.done")
        assertExists("table.T1")
        XCTAssertTrue(label(of: "table.T1").contains("Libre"))
    }

    func testPaidLineIsGreyedAndPartialLineShowsRemainder() {
        launch()
        openTable("T2")
        addProduct(pizza)
        addProduct("Tiramisu Maison")
        startByItem()

        tap("item.line.\(pizza)")
        tap("payment.validate")
        tap("result.done")
        XCTAssertFalse(element("item.line.\(pizza)").isEnabled, "une ligne payée est grisée")
        XCTAssertEqual(element("item.line.\(pizza)").value as? String, "Payé")

        tap("item.line.Tiramisu Maison")
        tap("item.shared.Tiramisu Maison.plus")
        tap("payment.validate")
        tap("result.done")
        XCTAssertTrue((element("item.line.Tiramisu Maison").value as? String ?? "").contains("reste"), "une ligne entamée affiche son reste")
    }

    func testSheetTitleAndChoicesAreNotTruncated() {
        launch()
        openTable("T3")
        addProduct(pizza)
        tap("ticket.pay")
        for title in ["Addition complète", "Partager à parts égales", "Par article"] {
            XCTAssertTrue(app.buttons[title].waitForExistence(timeout: 5), "« \(title) » doit être visible en entier")
        }
        XCTAssertTrue(app.staticTexts["Encaissement"].exists)
        XCTAssertGreaterThan(element("payment.split").frame.width, 420, "la feuille d'encaissement est élargie")
    }
}
