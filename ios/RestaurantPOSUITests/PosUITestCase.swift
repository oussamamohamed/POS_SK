import XCTest

/// Base des tests UI : lance l'app sur la base SQLite de démonstration (`-UITestMode`), donc sans serveur,
/// avec des données identiques à chaque lancement ; `server` la branche sur un vrai serveur .NET.
class PosUITestCase: XCTestCase {
    var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
    }

    override func tearDownWithError() throws {
        if let app, testRun?.hasSucceeded == false {
            let attachment = XCTAttachment(screenshot: app.screenshot())
            attachment.name = "Échec — \(name)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        app?.terminate()
    }

    /// - Parameters:
    ///   - pin: déverrouillage automatique (nil = rester sur l'écran PIN).
    ///   - section: écran initial après connexion.
    ///   - paired: démarre avec un poste déjà appairé (sinon écran d'appairage).
    ///   - language: langue de l'app (`-AppleLanguages`/`-AppleLocale`). Les tests existants restent en français.
    ///   - demoSales: deux semaines clôturées et quatre ventes du jour (`-UITestDemoSales`).
    ///   - server: adresse d'un vrai serveur .NET (`POS_SERVER_URL`) au lieu de la base de démonstration.
    @discardableResult
    func launch(pin: String? = "1234", section: String? = nil, happyHour: Bool = false, failedPrintJob: Bool = false, paired: Bool = true, language: String = "fr", floorMode: String = "cards", demoSales: Bool = false, server: String? = nil) -> XCUIApplication {
        app = XCUIApplication()
        if let server { app.launchEnvironment["POS_SERVER_URL"] = server }
        // Les tests existants pilotent la grille de cartes ; le plan dessiné est le défaut hors test (`-floorMode plan` pour l'exercer).
        app.launchArguments = ["-UITestMode", "-floorMode", floorMode]
        if paired { app.launchArguments.append("-UITestPaired") }
        if let pin { app.launchArguments += ["-UITestPin", pin] }
        if let section { app.launchArguments += ["-UITestSection", section] }
        if happyHour { app.launchArguments.append("-UITestHappyHour") }
        if failedPrintJob { app.launchArguments.append("-UITestFailedPrintJob") }
        if demoSales { app.launchArguments.append("-UITestDemoSales") }
        app.launchArguments += ["-AppleLanguages", "(\(language))", "-AppleLocale", language == "ar" ? "ar" : "\(language)_FR"]
        app.launch()
        if pin != nil {
            XCTAssertTrue(app.buttons["nav.order"].waitForExistence(timeout: 10), "La coque principale doit s'afficher après connexion")
        }
        return app
    }

    /// Lance l'app en mode autonome sur une base SQLite en mémoire.
    /// - Parameters:
    ///   - blank: base vierge (première configuration) au lieu des données de démonstration.
    ///   - modeChoice: aucun mode mémorisé, l'écran « Serveur / Autonome » s'affiche.
    ///   - pin: déverrouillage automatique (données de démonstration uniquement ; nil = rester sur l'écran PIN).
    @discardableResult
    func launchStandalone(blank: Bool = false, modeChoice: Bool = false, pin: String? = "1234", language: String = "fr", backupFolder: String? = nil, floorMode: String = "cards") -> XCUIApplication {
        app = XCUIApplication()
        app.launchArguments = ["-UITestMode", "-floorMode", floorMode]
        if modeChoice {
            app.launchArguments.append("-UITestModeChoice")
        } else {
            app.launchArguments.append(blank ? "-UITestLocalBlank" : "-UITestLocal")
        }
        let unlocks = pin != nil && !blank && !modeChoice
        if let pin, unlocks { app.launchArguments += ["-UITestPin", pin] }
        app.launchArguments += ["-AppleLanguages", "(\(language))", "-AppleLocale", language == "ar" ? "ar" : "\(language)_FR"]
        if let backupFolder { app.launchArguments += ["-UITestBackupFolder", backupFolder] }
        app.launch()
        if unlocks {
            XCTAssertTrue(app.buttons["nav.order"].waitForExistence(timeout: 10), "La coque principale doit s'afficher après connexion")
        }
        return app
    }

    // MARK: Raccourcis

    func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    func tap(_ id: String, timeout: TimeInterval = 5, file: StaticString = #filePath, line: UInt = #line) {
        let e = element(id)
        XCTAssertTrue(e.waitForExistence(timeout: timeout), "« \(id) » introuvable", file: file, line: line)
        waitClearOfKeyboard(e)
        e.tap()
    }

    /// Bouton qui ferme une feuille après un champ numérique : sur iPad, le premier tap ne fait que fermer
    /// le pavé flottant (`.decimalPad`), comportement gardé tel quel. On retape si la feuille est encore là.
    func tapSave(_ id: String, file: StaticString = #filePath, line: UInt = #line) {
        tap(id, file: file, line: line)
        if !element(id).waitForNonExistence(timeout: 1.5) { element(id).tap() }
    }

    /// Clavier ouvert : la feuille remonte avec une animation ; un tap juste après la saisie part sur l'ancien cadre
    /// (souvent sur le clavier). On attend un cadre stable et hors du clavier.
    private func waitClearOfKeyboard(_ e: XCUIElement) {
        let keyboard = app.keyboards.firstMatch
        guard keyboard.exists else { return }
        let deadline = Date().addingTimeInterval(3)
        var previous = CGRect.null
        while Date() < deadline {
            let frame = e.frame
            if frame == previous, !frame.intersects(keyboard.frame) { return }
            previous = frame
            RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        }
    }

    func typePin(_ pin: String, prefix: String = "pin") {
        for digit in pin { tap("\(prefix).\(digit)") }
    }

    func addProduct(_ name: String) { tap("product.\(name)") }

    func label(of id: String) -> String {
        let e = element(id)
        _ = e.waitForExistence(timeout: 5)
        return e.label
    }

    /// Attend qu'un libellé contienne une valeur (les montants s'animent).
    func waitLabel(_ id: String, contains text: String, timeout: TimeInterval = 5, file: StaticString = #filePath, line: UInt = #line) {
        let e = element(id)
        let predicate = NSPredicate(format: "label CONTAINS %@", text)
        let exp = expectation(for: predicate, evaluatedWith: e)
        let result = XCTWaiter.wait(for: [exp], timeout: timeout)
        XCTAssertEqual(result, .completed, "« \(id) » devrait contenir « \(text) » (valeur : « \(e.label) »)", file: file, line: line)
    }

    func waitToast(containing text: String, timeout: TimeInterval = 5, file: StaticString = #filePath, line: UInt = #line) {
        let toast = app.descendants(matching: .any).matching(identifier: "toast").matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        XCTAssertTrue(toast.waitForExistence(timeout: timeout), "Toast « \(text) » attendu", file: file, line: line)
    }

    func assertExists(_ id: String, timeout: TimeInterval = 5, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element(id).waitForExistence(timeout: timeout), "« \(id) » devrait être visible", file: file, line: line)
    }

    func assertNotExists(_ id: String, timeout: TimeInterval = 2, file: StaticString = #filePath, line: UInt = #line) {
        let gone = NSPredicate(format: "exists == false")
        let result = XCTWaiter.wait(for: [expectation(for: gone, evaluatedWith: element(id))], timeout: timeout)
        XCTAssertEqual(result, .completed, "« \(id) » ne devrait pas être visible", file: file, line: line)
    }

    func screenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
