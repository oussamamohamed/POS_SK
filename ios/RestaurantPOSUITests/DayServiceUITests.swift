import XCTest

/// Journée complète en mode autonome (vraie base locale, vraies Z), sans jamais relancer l'app :
/// service du midi (Sophie), Z, service du soir (Léa), Z, puis contrôle des rapports.
///
/// Midi : T1 offert, T2 remise 10 % + transfert vers T5 + carte avec pourboire, T3 ligne annulée + addition partagée, comptoir.
///   T1 2 Margherita + Tiramisu (offert) + Café Gourmand = 25,00 + 8,50 = 33,50
///   T5 Entrecôte + IPA = 32,00 − 10 % = 28,80 (pourboire 10 % = 2,88)
///   T3 Tartare (annulé, 13,50) + 4 Fromages = 14,50 en deux parts
///   Comptoir Margherita = 12,50                                      → Z midi 89,30
/// Soir : T4 payé par article, T6 encaissé puis ticket annulé.
///   T4 2 Entrecôte + 2 Tiramisu = 52,00 + 15,00 = 67,00
///   T6 Margherita 12,50 − avoir 12,50                                → Z soir 67,00
final class DayServiceUITests: PosUITestCase {

    // MARK: Gestes

    private func openTable(_ number: String, covers: Int) {
        tap("nav.floor")
        tap("table.\(number)")
        tap("covers.\(covers)")
        tap("covers.confirm")
        waitLabel("ticket.title", contains: "Table \(number)")
    }

    private func reopen(_ number: String, total: String) {
        tap("nav.floor")
        tap("table.\(number)")
        waitLabel("ticket.total", contains: total)
    }

    private func send() {
        tap("ticket.send")
        waitToast(containing: "envoyée en cuisine")
    }

    private func entrecote(_ cooking: String) {
        addProduct("Entrecôte 300g")
        tap("option.\(cooking)")
        tap("modifiers.confirm")
    }

    private func pickMenu(_ id: String, labelStartingWith text: String) {
        tap(id)
        let option = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", text)).firstMatch
        XCTAssertTrue(option.waitForExistence(timeout: 5), "option « \(text) » attendue")
        option.tap()
    }

    private func payCash(_ total: String) {
        waitLabel("ticket.total", contains: total)
        tap("ticket.pay")
        tap("payment.method.cash")
        tap("payment.cash.exact")
        tap("payment.validate")
        tap("result.done")
    }

    private func switchUser(_ pin: String, name: String) {
        tap("nav.lock")
        typePin(pin)
        assertExists("nav.order", timeout: 10)
        XCTAssertTrue(label(of: "header.operator").contains(name), "opérateur : \(label(of: "header.operator"))")
    }

    // MARK: Rapports

    /// Ligne du ticket X/Z : libellé et montant sont combinés en un seul élément d'accessibilité.
    private func assertSlip(_ title: String, _ value: String, file: StaticString = #filePath, line: UInt = #line) {
        let row = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", title, value)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), "ligne « \(title) … \(value) » attendue sur le rapport", file: file, line: line)
    }

    private func closeService(_ name: String) {
        switchUser("1234", name: "Alexandre Dupont")
        tap("nav.fiscal")
        tap("fiscal.executeZ")
        let confirm = app.buttons["Clôturer et sceller la journée"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        waitLabel("slip.title", contains: "RAPPORT Z")
        waitLabel("slip.status", contains: "scellée")
        screenshot(name)
    }

    // MARK: Journée

    func testFullDayWithCompsDiscountsTransfersVoidsAndReports() {
        launchStandalone()

        // Matin : le manager crée la serveuse du soir.
        tap("nav.admin")
        tap("admin.staff")
        tap("staff.add")
        element("staff.pin").tap()
        element("staff.pin").typeText("4321")
        element("staff.name").tap()
        element("staff.name").typeText("Léa Petit\n") // Retour ferme le clavier, sinon « Enregistrer » ne répond pas
        tap("staff.save")
        assertExists("staff.Léa Petit")

        // ── Service du midi : Sophie ──
        switchUser("2468", name: "Sophie Martin")

        // Sophie prend et envoie trois tables.
        openTable("T1", covers: 3)
        addProduct("Pizza Margherita AOP")
        addProduct("Pizza Margherita AOP")
        addProduct("Tiramisu Maison")
        addProduct("Café Gourmand")
        waitLabel("ticket.total", contains: "41,00")
        send()
        openTable("T2", covers: 2)
        entrecote("À Point")
        addProduct("Bière Artisanale IPA 33cl")
        waitLabel("ticket.total", contains: "32,00")
        send()
        openTable("T3", covers: 2)
        addProduct("Tartare de Saumon")
        addProduct("Pizza 4 Fromages")
        send()

        // Offert, remise et annulation exigent un manager : il passe sur le poste.
        switchUser("1234", name: "Alexandre Dupont")
        reopen("T1", total: "41,00")
        tap("ticket.discount")
        pickMenu("discount.target", labelStartingWith: "Offrir : 1× Tiramisu")
        tap("discount.apply")
        waitLabel("ticket.total", contains: "33,50")

        reopen("T2", total: "32,00")
        tap("ticket.discount")
        tap("discount.apply") // 10 % par défaut
        waitToast(containing: "Remise appliquée")
        waitLabel("ticket.total", contains: "28,80")

        reopen("T3", total: "28,00")
        tap("line.minus.Tartare de Saumon")
        element("linevoid.reason").tap()
        element("linevoid.reason").typeText("Client parti\n")
        tap("linevoid.confirm")
        waitToast(containing: "annulé")
        waitLabel("ticket.total", contains: "14,50")
        switchUser("2468", name: "Sophie Martin")

        // T2 part en terrasse (T5).
        reopen("T2", total: "28,80")
        tap("ticket.transfer")
        tap("transfer.table.T5")
        tap("transfer.confirm")
        waitLabel("ticket.title", contains: "Table T5")

        // Encaissements du midi.
        reopen("T1", total: "33,50")
        payCash("33,50")

        reopen("T5", total: "28,80")
        tap("ticket.pay")
        tap("payment.method.creditCard")
        tap("payment.tip.10")
        tap("payment.validate")
        tap("result.done")

        reopen("T3", total: "14,50")
        tap("ticket.split") // deux parts égales
        waitLabel("payment.guests", contains: "2")
        waitLabel("payment.amount", contains: "7,25")
        tap("payment.method.cash")
        tap("payment.validate")
        waitLabel("payment.amount", contains: "7,25")
        tap("payment.validate")
        tap("result.done")
        XCTAssertTrue(label(of: "table.T3").contains("Libre"))

        // Vente au comptoir.
        tap("nav.order")
        tap("ticket.toCounter")
        waitLabel("ticket.title", contains: "Comptoir")
        addProduct("Pizza Margherita AOP")
        tap("fastcash.20")
        waitLabel("change.amount", contains: "7,50")
        tap("change.done")

        // ── Clôture du midi ──
        closeService("Z du midi")
        waitLabel("slip.totalTtc", contains: "89,30")
        assertSlip("Remises", "3,20")
        assertSlip("Offerts", "7,50")
        assertSlip("Sophie Martin", "2,88")
        assertSlip("Carte bancaire", "31,68") // 28,80 + pourboire 2,88
        assertSlip("Espèces", "60,50")
        assertSlip("Tickets", "5")            // T1, T5, T3 en deux parts, comptoir
        assertSlip("TVA 5,5", "0,65")         // comptoir à emporter
        // « Annulations » ne compte que les tickets annulés (avoirs) : la ligne de tartare, annulée avant paiement, n'y figure pas.
        XCTAssertFalse(app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Annulations'")).firstMatch.exists)

        // ── Service du soir : Léa ──
        switchUser("4321", name: "Léa Petit")

        // T4 : quatre couverts payés par article (les entrecôtes, puis les desserts).
        openTable("T4", covers: 4)
        entrecote("Saignant")
        entrecote("Saignant")
        addProduct("Tiramisu Maison")
        addProduct("Tiramisu Maison")
        waitLabel("ticket.total", contains: "67,00")
        send()
        reopen("T4", total: "67,00")
        tap("ticket.pay")
        app.buttons["Par article"].tap()
        // Une ligne « 2 × Entrecôte » : la sélection part d'une unité, « + » passe à deux.
        tap("item.line.Entrecôte 300g")
        waitLabel("payment.amount", contains: "26,00")
        tap("item.qty.Entrecôte 300g.plus")
        waitLabel("payment.amount", contains: "52,00")
        tap("payment.validate")
        tap("result.done")
        tap("item.line.Tiramisu Maison")
        tap("item.qty.Tiramisu Maison.plus")
        waitLabel("payment.amount", contains: "15,00")
        tap("payment.validate")
        tap("result.done")
        assertExists("table.T4")
        XCTAssertTrue(label(of: "table.T4").contains("Libre"))

        // T6 : encaissée, puis le manager annule le ticket (avoir négatif).
        openTable("T6", covers: 1)
        addProduct("Pizza Margherita AOP")
        payCash("12,50")
        switchUser("1234", name: "Alexandre Dupont")
        tap("nav.takings")
        let void = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'takings.void.'")).firstMatch
        XCTAssertTrue(void.waitForExistence(timeout: 5), "le dernier ticket doit être annulable")
        void.tap()
        tap("void.confirm")
        waitToast(containing: "T01-")

        // ── Clôture du soir : la Z ne reprend rien du midi ──
        closeService("Z du soir")
        waitLabel("slip.totalTtc", contains: "67,00")
        assertSlip("Annulations (1)", "12,50")

        // ── Après les clôtures : X vide et chaînes intègres ──
        tap("fiscal.previewX")
        waitLabel("slip.title", contains: "RAPPORT X")
        waitLabel("slip.totalTtc", contains: "0,00")
        tap("fiscal.verifyChains")
        waitLabel("fiscal.verificationStatus", contains: "intègres")
        screenshot("Fin de journée")
    }
}
