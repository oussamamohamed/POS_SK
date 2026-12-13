import XCTest

/// Spec 024, lots C et D : carte « À surveiller » et résumé de fin de journée depuis Encaissements (`-UITestMode`, puis mode autonome).
final class InsightsUITests: PosUITestCase {
    func testInsightsCardAndDailySummaryAreReachableFromTakings() {
        launch(demoSales: true)
        tap("nav.takings")
        assertExists("insights.card")

        tap("takings.openSummary")
        assertExists("summary.sheet")
        waitLabel("summary.sales", contains: "€") // Z de la veille : montant selon le jour de la semaine (historique de démonstration)
        // Pas de ligne « caisse » : l'historique de démonstration ne compte pas de fond de caisse.
        assertExists("summary.share")
        tap("summary.close")
        assertNotExists("summary.sheet", timeout: 3)
    }

    func testStandaloneModeShowsNotEnoughHistoryAndNoClosure() {
        launchStandalone()
        tap("nav.takings")
        assertExists("insights.insufficient")
        tap("takings.openSummary")
        assertExists("summary.none")
    }
}
