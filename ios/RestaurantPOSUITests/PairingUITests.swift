import XCTest

/// Appairage contre le vrai serveur .NET : `POS_SERVER_URL=http://localhost:5080 ./scripts/test.sh ui`
/// (passé à l'exécuteur sous `TEST_RUNNER_POS_SERVER_URL`). Sans serveur, ces deux tests sont ignorés.
final class PairingUITests: PosUITestCase {
    private func serverURL() throws -> String {
        let url = ProcessInfo.processInfo.environment["POS_SERVER_URL"] ?? ""
        try XCTSkipIf(url.isEmpty, "POS_SERVER_URL absent : appairage non testé (pas de serveur simulé)")
        return url
    }

    /// Code d'appairage créé comme dans Gestion → Appareils : connexion du responsable (1234) puis `POST /api/devices/pairing-codes`.
    private static func pairingCode(_ server: String) async throws -> String {
        func post(_ path: String, _ body: [String: String], token: String? = nil) async throws -> [String: Any] {
            var request = URLRequest(url: URL(string: server)!.appendingPathComponent(path))
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200, "\(path) : \(String(decoding: data, as: UTF8.self))")
            return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        let login = try await post("api/auth/login", ["pin": "1234"])
        let token = try XCTUnwrap(login["token"] as? String)
        let created = try await post("api/devices/pairing-codes", ["name": "iPad test UI", "role": "Caisse"], token: token)
        return try XCTUnwrap(created["code"] as? String)
    }

    @MainActor
    func testPairingWithCodeLeadsToPinScreen() async throws {
        let server = try serverURL()
        let pairing = try await Self.pairingCode(server)
        launch(pin: nil, paired: false, server: server)
        let code = element("pairing.code")
        XCTAssertTrue(code.waitForExistence(timeout: 10), "L'écran d'appairage doit s'afficher sur un iPad neuf")
        code.tap()
        code.typeText(pairing)
        tap("pairing.submit")
        assertExists("pin.1", timeout: 10)
    }

    @MainActor
    func testInvalidCodeShowsError() throws {
        launch(pin: nil, paired: false, server: try serverURL())
        let code = element("pairing.code")
        XCTAssertTrue(code.waitForExistence(timeout: 10))
        code.tap()
        code.typeText("WRONG123")
        tap("pairing.submit")
        waitLabel("pairing.error", contains: "invalide")
        assertNotExists("pin.1")
    }

    func testUnpairFromServerSettingsReturnsToPairing() {
        launch(pin: nil)
        tap("lock.server")
        tap("settings.unpair")
        assertExists("pairing.code", timeout: 10)
    }
}
