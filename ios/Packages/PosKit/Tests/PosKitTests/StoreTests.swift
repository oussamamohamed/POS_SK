import Foundation
import Testing
@testable import PosKit

/// Fabrique un `AppModel` branché sur `SpyPosAPI` (base SQLite de démonstration), déverrouillé avec le PIN donné.
@MainActor
func makeModel(pin: String = "1234") async -> (AppModel, SpyPosAPI) {
    let api = try! SpyPosAPI.demo() // base SQLite en mémoire : n'échoue qu'en cas de migration cassée
    let defaults = UserDefaults(suiteName: "PosKitTests-\(UUID().uuidString)")!
    let model = AppModel(api: api, settings: TerminalSettings(defaults: defaults, credentialStore: InMemoryCredentialStore(.demo)))
    model.notifier.autoDismissAfter = nil
    for digit in pin { await model.session.appendDigit(String(digit)) }
    await model.catalog.load()
    return (model, api)
}

@MainActor
func product(_ model: AppModel, _ name: String) -> Product {
    model.catalog.products.first { $0.name == name }!
}

@MainActor
@Suite("Session")
struct SessionTests {
    @Test func unlocksWithValidPin() async {
        let (model, _) = await makeModel(pin: "2468")
        #expect(model.session.isUnlocked)
        #expect(model.session.currentOperator?.role == .waiter)
        #expect(!model.session.isManager)
    }

    @Test func rejectsInvalidPinAndClearsEntry() async {
        let (model, _) = await makeModel(pin: "0000")
        #expect(!model.session.isUnlocked)
        #expect(model.session.pinError == "Code PIN ou identifiants incorrects")
        #expect(model.session.pinEntry.isEmpty)
    }

    @Test func keypadEditing() async {
        let (model, _) = await makeModel(pin: "")
        await model.session.appendDigit("1")
        await model.session.appendDigit("2")
        model.session.deleteDigit()
        #expect(model.session.pinEntry == "1")
        model.session.clearPin()
        #expect(model.session.pinEntry.isEmpty)
    }

    @Test func lockClearsOperator() async {
        let (model, _) = await makeModel()
        model.session.lock()
        #expect(!model.session.isUnlocked)
    }
}

@MainActor
@Suite("Catalogue et grille")
struct CatalogStoreTests {
    @Test func loadsCatalogAndAutoGrid() async {
        let (model, _) = await makeModel()
        #expect(model.catalog.categories.count == 5)
        #expect(model.catalog.cells.count == 16)
        #expect(model.catalog.cells.first?.product != nil)
        #expect(!model.catalog.quickKeys.isEmpty)
    }

    @Test func filtersByCategory() async {
        let (model, _) = await makeModel()
        await model.catalog.selectCategory("CAT_PIZZAS")
        let names = model.catalog.cells.compactMap(\.product?.name)
        #expect(names == ["Pizza Margherita AOP", "Pizza 4 Fromages"])
    }

    @Test func pagingIsClamped() async {
        let (model, _) = await makeModel()
        await model.catalog.nextPage()
        #expect(model.catalog.pageIndex == 0)
    }
}

@MainActor
@Suite("Ticket — prise de commande")
struct TicketStoreTests {
    @Test func addingSameProductMergesDraftLines() async {
        let (model, _) = await makeModel()
        await model.ticket.load(table: "T1")
        let pizza = product(model, "Pizza Margherita AOP")
        model.ticket.add(pizza)
        model.ticket.add(pizza)
        #expect(model.ticket.lines.count == 1)
        #expect(model.ticket.lines[0].quantity == 2)
        #expect(model.ticket.totals.totalTtc == Money(cents: 2500))
    }

    @Test func modifiersCreateDistinctLines() async throws {
        let (model, _) = await makeModel()
        await model.ticket.load(table: "T1")
        let burger = product(model, "Burger Gourmet Rossini")
        var selection = ModifierSelection(product: burger)
        let extras = burger.modifierGroups[1]
        try selection.toggle(extras.options[0], in: extras)
        selection.kitchenComment = "Sans oignons"
        model.ticket.add(burger, selection: selection)
        model.ticket.add(burger, selection: ModifierSelection(product: burger))
        #expect(model.ticket.lines.count == 2)
        #expect(model.ticket.totals.totalTtc == Money(cents: 1950 * 2 + 250))
        #expect(model.ticket.lines[0].asInput.modifiers.last == "💬 Sans oignons")
    }

    @Test func draftEditing() async {
        let (model, _) = await makeModel()
        await model.ticket.load(table: "T2")
        model.ticket.add(product(model, "Tiramisu Maison"))
        let id = model.ticket.lines[0].id
        model.ticket.increment(id)
        model.ticket.cycleCourse(id)
        #expect(model.ticket.lines[0].quantity == 2)
        #expect(model.ticket.lines[0].course == .suite)
        model.ticket.decrement(id)
        model.ticket.decrement(id)
        #expect(model.ticket.lines.isEmpty)
    }

    @Test func sendToKitchenPersistsDispatchesAndSetsEatIn() async {
        let (model, api) = await makeModel()
        await model.ticket.load(table: "T3")
        model.ticket.add(product(model, "Entrecôte 300g"))
        model.ticket.add(product(model, "Bière Artisanale IPA 33cl"))
        let ok = await model.ticket.sendToKitchen()
        #expect(ok)
        #expect(model.ticket.lines.allSatisfy { $0.isDispatched && !$0.isDraft })
        #expect(model.ticket.destination == .eatIn)
        let tickets = try! await api.kitchenTickets()
        #expect(Set(tickets.map(\.stationId)) == ["GRILL", "BAR"])
        #expect(tickets.allSatisfy { !$0.tableNumber.contains("EMPORTER") })
    }

    @Test func savedLinesCannotBeDecrementedButCanBeIncremented() async {
        let (model, _) = await makeModel(pin: "2468")
        await model.ticket.load(table: "T4")
        model.ticket.add(product(model, "Café Gourmand"))
        _ = await model.ticket.sendToKitchen()
        let saved = model.ticket.lines[0]
        model.ticket.decrement(saved.id)
        #expect(model.ticket.lines.count == 1)
        #expect(model.notifier.lastMessage == L10n.string("order.line_already_sent"))
        model.ticket.increment(saved.id)
        #expect(model.ticket.lines.count == 2)
        #expect(model.ticket.lines[1].isDraft)
        model.ticket.clearDrafts()
        #expect(model.ticket.lines.count == 1)
    }

    @Test func voidLineRemovesSentLineAfterManagerConfirms() async {
        let (model, api) = await makeModel()
        await model.ticket.load(table: "T4")
        model.ticket.add(product(model, "Café Gourmand"))
        model.ticket.add(product(model, "Café Gourmand"))
        _ = await model.ticket.sendToKitchen()
        let sent = model.ticket.lines[0]
        #expect(model.ticket.canVoid(sent))
        model.ticket.decrement(sent.id)
        #expect(model.ticket.voidCandidate == sent.id)
        #expect(await model.ticket.voidLine(lineId: sent.id, quantity: 1, reason: "Erreur de saisie"))
        #expect(model.ticket.voidCandidate == nil)
        #expect(model.ticket.lines.first?.quantity == 1)
        #expect(await model.ticket.voidLine(lineId: model.ticket.lines[0].id, quantity: 1, reason: "Erreur de saisie"))
        #expect(model.ticket.lines.isEmpty)
        #expect(await api.calls.filter { $0 == "voidLine" }.count == 2)
    }

    @Test func removeOnSavedUnsentLineCallsApiAsCorrection() async {
        let (model, api) = await makeModel(pin: "2468")
        await model.ticket.load(table: "T4")
        model.ticket.add(product(model, "Café Gourmand"))
        #expect(await model.ticket.prepareForDiscount())
        let saved = model.ticket.lines[0]
        #expect(!saved.isDraft && !saved.isDispatched)
        await model.ticket.remove(saved.id)?.value
        #expect(model.ticket.lines.isEmpty)
        #expect(await api.calls.contains("voidLine"))
    }

    @Test func waiterCannotSeeVoidActionOnSentLine() async {
        let (model, api) = await makeModel(pin: "2468")
        await model.ticket.load(table: "T4")
        model.ticket.add(product(model, "Café Gourmand"))
        _ = await model.ticket.sendToKitchen()
        let sent = model.ticket.lines[0]
        #expect(!model.ticket.canVoid(sent))
        model.ticket.decrement(sent.id)
        model.ticket.remove(sent.id)
        #expect(model.ticket.voidCandidate == nil)
        #expect(model.notifier.lastMessage == L10n.string("order.line_already_sent"))
        #expect(model.ticket.lines.count == 1)
        #expect(await !api.calls.contains("voidLine"))
    }

    @Test func draftLineDecrementStaysLocal() async {
        let (model, api) = await makeModel(pin: "2468")
        await model.ticket.load(table: "T4")
        model.ticket.add(product(model, "Café Gourmand"))
        model.ticket.add(product(model, "Café Gourmand"))
        let draft = model.ticket.lines[0]
        #expect(draft.isDraft && draft.quantity == 2)
        #expect(model.ticket.decrement(draft.id) == nil)
        #expect(model.ticket.lines.first?.quantity == 1)
        #expect(model.ticket.remove(draft.id) == nil)
        #expect(model.ticket.lines.isEmpty)
        #expect(await !api.calls.contains("voidLine"))
    }

    /// Double tap sur « Annuler » : le second appel est ignoré tant que le premier est en vol (une seule annulation).
    @Test func secondVoidWhileTheFirstIsInFlightIsDropped() async {
        let (model, api) = await makeModel()
        await model.ticket.load(table: "T4")
        model.ticket.add(product(model, "Café Gourmand"))
        model.ticket.add(product(model, "Café Gourmand"))
        _ = await model.ticket.sendToKitchen()
        let sent = model.ticket.lines[0]
        await api.setLatency(.milliseconds(200))
        async let first = model.ticket.voidLine(lineId: sent.id, quantity: 1, reason: "Erreur")
        async let second = model.ticket.voidLine(lineId: sent.id, quantity: 1, reason: "Erreur")
        let results = await [first, second]
        #expect(results.filter { $0 }.count == 1)
        #expect(await api.calls.filter { $0 == "voidLine" }.count == 1)
        #expect(model.ticket.lines.first?.quantity == 1)
    }

    /// Réponse perdue après une annulation appliquée : la nouvelle tentative de la même demande renvoie la même clé (rejeu, pas de
    /// seconde annulation) ; une nouvelle intention prend une nouvelle clé.
    @Test func retryAfterALostResponseReusesTheKeyAndVoidsOnce() async {
        let (model, api) = await makeModel()
        await model.ticket.load(table: "T4")
        for _ in 0..<3 { model.ticket.add(product(model, "Café Gourmand")) }
        _ = await model.ticket.sendToKitchen()
        let sent = model.ticket.lines[0]
        await api.setLoseNextVoidLineResponse(true)
        #expect(await !model.ticket.voidLine(lineId: sent.id, quantity: 1, reason: "Erreur"))
        #expect(model.ticket.voidCandidate == nil || model.ticket.voidCandidate == sent.id)
        #expect(await model.ticket.voidLine(lineId: sent.id, quantity: 1, reason: "  Erreur "))
        #expect(model.ticket.lines.first?.quantity == 2, "le rejeu n'annule pas une seconde fois")
        #expect(await model.ticket.voidLine(lineId: model.ticket.lines[0].id, quantity: 1, reason: "Erreur"))
        #expect(model.ticket.lines.first?.quantity == 1)
        let keys = await api.voidLineKeys
        #expect(keys.count == 3 && keys.allSatisfy { $0 != nil })
        #expect(keys[0] == keys[1])
        #expect(keys[2] != keys[1])
    }

    /// Réponse perdue après un encaissement appliqué : la nouvelle tentative reprend la clé (rejeu, pas de second encaissement) ;
    /// la même demande après un succès (part identique d'un partage) prend une nouvelle clé.
    @Test func payRetryAfterALostResponseReusesTheKeyAndPaysOnce() async {
        let (model, api) = await makeModel()
        await model.ticket.load(table: "T2")
        model.ticket.add(product(model, "Entrecôte 300g"))
        model.ticket.add(product(model, "Pizza Margherita AOP"))
        let due = model.ticket.amountDue
        let part = Money(cents: 500)
        await api.setLoseNextPaymentResponse(true)
        #expect(await model.ticket.pay(method: .creditCard, amount: part, tendered: part) == nil)
        let retried = await model.ticket.pay(method: .creditCard, amount: part, tendered: part)
        #expect(retried?.remaining == due - part, "le rejeu n'encaisse pas une seconde fois")
        let again = await model.ticket.pay(method: .creditCard, amount: part, tendered: part)
        #expect(again?.remaining == due - part - part)
        let keys = await api.payKeys
        #expect(keys.count == 3 && keys.allSatisfy { $0 != nil })
        #expect(keys[0] == keys[1])
        #expect(keys[2] != keys[1])
    }

    @Test func counterCheckoutRetryAfterALostResponseReusesTheKey() async {
        let (model, api) = await makeModel()
        await model.ticket.openCounter()
        model.ticket.add(product(model, "Pizza Margherita AOP"))
        await api.setLoseNextPaymentResponse(true)
        #expect(await model.ticket.counterCheckout(method: .cash, amount: Money(cents: 1250), tendered: Money(cents: 2000), tip: .zero, buzzer: nil, printReceipt: false, policy: .capAtBalance) == nil)
        let outcome = await model.ticket.counterCheckout(method: .cash, amount: Money(cents: 1250), tendered: Money(cents: 2000), tip: .zero, buzzer: nil, printReceipt: false, policy: .capAtBalance)
        #expect(outcome?.pickupNumber == "#A-01", "le rejeu rend la vente enregistrée, sans second numéro de retrait")
        let keys = await api.counterCheckoutKeys
        #expect(keys.count == 2 && keys[0] != nil && keys[0] == keys[1])
    }

    /// Réponse perdue après l'envoi du brouillon : la nouvelle tentative reprend la clé (les lignes ne sont ajoutées qu'une fois) ;
    /// un nouveau brouillon prend une nouvelle clé.
    @Test func commitDraftsRetryAfterALostResponseReusesTheKeyAndAddsOnce() async throws {
        let (model, api) = await makeModel()
        await model.ticket.load(table: "T5")
        model.ticket.add(product(model, "Café Gourmand"))
        await api.setLoseNextWriteResponse(true)
        var failed = false
        do { try await model.ticket.commitDrafts() } catch { failed = true }
        #expect(failed)
        try await model.ticket.commitDrafts()
        #expect(try await api.activeOrder(table: "T5")?.lines.reduce(0) { $0 + $1.quantity } == 1, "le rejeu n'ajoute pas la ligne une seconde fois")
        model.ticket.add(product(model, "Pizza Margherita AOP"))
        try await model.ticket.commitDrafts()
        let keys = await api.addItemsKeys
        #expect(keys.count == 3 && keys.allSatisfy { $0 != nil })
        #expect(keys[0] == keys[1])
        #expect(keys[2] != keys[1])
    }

    @Test func takingsVoidRetryAfterALostResponseReusesTheKey() async throws {
        let (model, api) = await makeModel()
        await model.ticket.load(table: "T1")
        model.ticket.add(product(model, "Burger Gourmet Rossini"))
        #expect(await model.ticket.pay(method: .cash, amount: Money(cents: 1950), tendered: Money(cents: 1950))?.isComplete == true)
        let receipt = try #require(try await api.takingsReceipts(from: Date().addingTimeInterval(-3_600), to: Date().addingTimeInterval(3_600)).first)
        await api.setLoseNextWriteResponse(true)
        #expect(await model.takings.void(receipt, restock: false) == false)
        #expect(await model.takings.void(receipt, restock: false), "le rejeu rend le succès au lieu de « déjà annulé »")
        let keys = await api.voidReceiptKeys
        #expect(keys.count == 2 && keys[0] != nil && keys[0] == keys[1])
    }

    /// `SpyPosAPI` suit le filtre d'idempotence du serveur : même clé et même demande = rejeu sans effet ; même clé, autre demande = 409 ; sans clé = deux effets.
    @Test func apiReplaysAKeyedVoidAndRefusesAReusedKey() async throws {
        let (model, api) = await makeModel()
        await model.ticket.load(table: "T4")
        for _ in 0..<4 { model.ticket.add(product(model, "Café Gourmand")) }
        _ = await model.ticket.sendToKitchen()
        let order = try #require(try await api.activeOrder(table: "T4"))
        let lineId = order.lines[0].lineId
        func quantity() async throws -> Int? { try await api.activeOrder(table: "T4")?.lines.first?.quantity }
        let key = UUID()
        try await api.voidLine(orderId: order.orderId, lineId: lineId, quantity: 1, reason: "Erreur", operatorId: nil, idempotencyKey: key)
        try await api.voidLine(orderId: order.orderId, lineId: lineId, quantity: 1, reason: " Erreur ", operatorId: nil, idempotencyKey: key)
        #expect(try await quantity() == 3)
        await #expect(throws: APIError.server(status: 409, message: "Cette demande a déjà été envoyée avec d'autres informations : recommencez l'opération.")) {
            try await api.voidLine(orderId: order.orderId, lineId: lineId, quantity: 2, reason: "Erreur", operatorId: nil, idempotencyKey: key)
        }
        #expect(try await quantity() == 3)
        try await api.voidLine(orderId: order.orderId, lineId: lineId, quantity: 1, reason: "Erreur", operatorId: nil)
        try await api.voidLine(orderId: order.orderId, lineId: lineId, quantity: 1, reason: "Erreur", operatorId: nil)
        #expect(try await quantity() == 1)
    }

    /// La demande change (quantité ou motif) après un échec : nouvelle clé ; une correction (« − ») garde la sienne après un échec.
    @Test func changingTheRequestRenewsTheKeyAndCorrectionKeepsItAcrossAFailure() async {
        let (model, api) = await makeModel()
        await model.ticket.load(table: "T4")
        for _ in 0..<3 { model.ticket.add(product(model, "Café Gourmand")) }
        _ = await model.ticket.sendToKitchen()
        let sent = model.ticket.lines[0]
        await api.setFailure(.transport("hors ligne"))
        #expect(await !model.ticket.voidLine(lineId: sent.id, quantity: 1, reason: "Erreur"))
        #expect(await !model.ticket.voidLine(lineId: sent.id, quantity: 2, reason: "Erreur"))
        #expect(await !model.ticket.voidLine(lineId: sent.id, quantity: 2, reason: "Client parti"))
        await api.setFailure(nil)
        var keys = await api.voidLineKeys
        #expect(Set(keys.compactMap { $0 }).count == 3)

        model.ticket.add(product(model, "Tiramisu Maison"))
        #expect(await model.ticket.prepareForDiscount())
        let saved = model.ticket.lines.first { !$0.isDispatched }!
        await api.setLoseNextVoidLineResponse(true)
        await model.ticket.decrement(saved.id)?.value
        await model.ticket.decrement(saved.id)?.value
        keys = await api.voidLineKeys
        #expect(keys[keys.count - 1] == keys[keys.count - 2])
        #expect(!model.ticket.lines.contains { $0.serverLineId == saved.serverLineId }, "une seule correction appliquée, la ligne d'une unité est retirée")
    }

    /// Refus du serveur (ex. 409 reçus) : le ticket local ne bouge pas, la feuille reste ouverte, le message s'affiche.
    @Test func failedVoidKeepsTheLocalTicketIntact() async {
        let (model, api) = await makeModel()
        await model.ticket.load(table: "T4")
        model.ticket.add(product(model, "Café Gourmand"))
        _ = await model.ticket.sendToKitchen()
        model.ticket.add(product(model, "Café Gourmand"))
        let before = model.ticket.lines
        let sent = before[0]
        model.ticket.decrement(sent.id)
        #expect(model.ticket.voidCandidate == sent.id)
        let message = "Cette commande a déjà des reçus (T01-000001) : annulez-les avant de modifier ses lignes."
        await api.setFailure(.server(status: 409, message: message))
        #expect(await !model.ticket.voidLine(lineId: sent.id, quantity: 1, reason: "Erreur"))
        await api.setFailure(nil)
        #expect(model.ticket.lines == before)
        #expect(model.ticket.voidCandidate == sent.id)
        #expect(model.notifier.lastMessage?.contains("T01-000001") == true)
        // Motif vide : rien n'est envoyé (la feuille garde le bouton désactivé).
        #expect(await !model.ticket.voidLine(lineId: sent.id, quantity: 1, reason: "   "))
        #expect(await api.calls.filter { $0 == "voidLine" }.count == 1)
    }

    @Test func switchingTablesCommitsDrafts() async {
        let (model, _) = await makeModel()
        await model.ticket.load(table: "T5")
        model.ticket.add(product(model, "Tartare de Saumon"))
        await model.ticket.load(table: "T6")
        #expect(model.ticket.lines.isEmpty)
        await model.ticket.load(table: "T5")
        #expect(model.ticket.lines.count == 1)
        #expect(!model.ticket.lines[0].isDraft)
    }

    @Test func globalDiscountAndComp() async {
        let (model, _) = await makeModel()
        await model.ticket.load(table: "T1")
        model.ticket.add(product(model, "Entrecôte 300g"))
        model.ticket.add(product(model, "Tiramisu Maison"))
        #expect(await model.ticket.applyGlobalDiscount(type: .percentage, value: 10, reason: "Fidélité"))
        #expect(model.ticket.totals.totalTtc == Money(cents: 3015))
        let tiramisu = model.ticket.compEligibleLines.first { $0.name == "Tiramisu Maison" }!
        #expect(await model.ticket.comp(lineId: tiramisu.id, reason: "Anniversaire"))
        #expect(model.ticket.totals.totalTtc == Money(cents: 2340))
        await model.ticket.removeDiscount()
        #expect(model.ticket.totals.totalTtc == Money(cents: 2600))
    }

    @Test func fullPaymentFreesTheTable() async {
        let (model, api) = await makeModel()
        await model.ticket.load(table: "T1")
        model.ticket.add(product(model, "Pizza 4 Fromages"))
        let outcome = await model.ticket.pay(method: .cash, amount: Money(cents: 1450), tendered: Money(cents: 2000))
        #expect(outcome?.change == Money(cents: 550))
        #expect(outcome?.isComplete == true)
        #expect(model.ticket.lines.isEmpty)
        let t1 = try! await api.tables().first { $0.tableNumber == "T1" }!
        #expect(t1.status == .free)
    }

    @Test func splitPaymentTracksRemainingBalance() async {
        let (model, _) = await makeModel()
        await model.ticket.load(table: "T2")
        model.ticket.add(product(model, "Entrecôte 300g"))
        model.ticket.add(product(model, "Pizza Margherita AOP"))
        var plan = PaymentPlan(due: model.ticket.amountDue)
        plan.setGuests(3)
        for _ in 0..<2 {
            let outcome = await model.ticket.pay(method: .creditCard, amount: plan.amountToCollect, tendered: plan.amountToCollect)
            #expect(outcome?.isComplete == false)
            plan.markPartPaid()
        }
        #expect(model.ticket.amountDue == plan.amountToCollect)
        let last = await model.ticket.pay(method: .creditCard, amount: plan.amountToCollect, tendered: plan.amountToCollect)
        #expect(last?.isComplete == true)
    }

    @Test func cashPaymentRequiresEnoughMoney() async {
        let (model, api) = await makeModel()
        await model.ticket.load(table: "T1")
        model.ticket.add(product(model, "Pizza 4 Fromages"))
        let outcome = await model.ticket.pay(method: .cash, amount: Money(cents: 1450), tendered: Money(cents: 1000))
        #expect(outcome == nil)
        #expect(await api.calls.contains("pay") == false)
    }

    @Test func transferMovesTheOrder() async {
        let (model, _) = await makeModel()
        await model.ticket.load(table: "T7")
        model.ticket.add(product(model, "Salade César Poulet"))
        #expect(await model.ticket.transfer(to: "T8", merge: false))
        #expect(model.ticket.tableNumber == "T8")
        #expect(model.ticket.lines.count == 1)
        await model.floor.load()
        #expect(model.floor.tables.first { $0.tableNumber == "T7" }?.status == .free)
    }

    @Test func networkErrorsAreSurfacedAndDraftsKept() async {
        let (model, api) = await makeModel()
        await model.ticket.load(table: "T1")
        model.ticket.add(product(model, "Tiramisu Maison"))
        await api.setFailure(.transport("hors ligne"))
        let ok = await model.ticket.sendToKitchen()
        #expect(!ok)
        #expect(model.ticket.lines.first?.isDraft == true)
        #expect(model.notifier.toasts.last?.kind == .error)
    }

    @Test func unauthorizedLocksTheTerminal() async {
        let (model, api) = await makeModel()
        await model.ticket.load(table: "T1")
        model.ticket.add(product(model, "Tiramisu Maison"))
        await api.setFailure(.unauthorized)
        _ = await model.ticket.sendToKitchen()
        #expect(!model.session.isUnlocked)
    }
}

@MainActor
@Suite("Comptoir — vente à emporter")
struct CounterTests {
    func product(_ model: AppModel, _ name: String) -> Product { model.catalog.products.first { $0.name == name }! }

    @Test func counterCheckoutReturnsPickupNumberAndChange() async {
        let (model, _) = await makeModel()
        await model.ticket.openCounter()
        #expect(model.ticket.isCounter)
        #expect(model.ticket.destination == .takeaway)
        model.ticket.add(product(model, "Pizza Margherita AOP"))
        // À emporter : TVA 5,5 %
        #expect(model.ticket.totals.vatLines.first?.ratePercent == 5.5)
        let outcome = await model.ticket.counterCheckout(method: .cash, amount: Money(cents: 1250), tendered: Money(cents: 2000), tip: .zero, buzzer: "12", printReceipt: false, policy: .capAtBalance)
        #expect(outcome?.pickupNumber == "#A-01")
        #expect(outcome?.change == Money(cents: 750))
        #expect(outcome?.buzzer == "12")
        #expect(model.ticket.lines.isEmpty)
    }

    @Test func mealVoucherCreditPolicyIssuesVoucher() async {
        let (model, _) = await makeModel()
        await model.ticket.openCounter()
        model.ticket.add(product(model, "Tiramisu Maison"))
        let outcome = await model.ticket.counterCheckout(method: .mealVoucher, amount: Money(cents: 750), tendered: Money(cents: 1000), tip: .zero, buzzer: nil, printReceipt: false, policy: .customerCreditVoucher)
        #expect(outcome?.creditVoucher?.amount == Money(cents: 250))
    }

    @Test func holdRecallAndVoid() async {
        let (model, _) = await makeModel()
        await model.ticket.openCounter()
        model.ticket.add(product(model, "Café Gourmand"))
        #expect(await model.ticket.hold(label: "Client pressé"))
        #expect(model.ticket.lines.isEmpty)
        #expect(model.ticket.heldOrders.count == 1)
        #expect(await model.ticket.recall(model.ticket.heldOrders[0]))
        #expect(model.ticket.lines.count == 1)
        #expect(model.ticket.heldOrders.isEmpty)

        #expect(await model.ticket.hold(label: "À annuler"))
        let held = model.ticket.heldOrders[0]
        #expect(await model.ticket.voidHeld(held, supervisorPin: "2468") == false) // serveuse : refusé
        #expect(await model.ticket.voidHeld(held, supervisorPin: "1234"))
        #expect(model.ticket.heldOrders.isEmpty)
    }

    @Test func suggestedHoldLabelIsFirstFreeClientNumber() async {
        let (model, _) = await makeModel()
        await model.ticket.openCounter()
        #expect(model.ticket.suggestedHoldLabel == "Client #1")
        model.ticket.add(product(model, "Café Gourmand"))
        #expect(await model.ticket.hold(label: "Client #1"))
        #expect(model.ticket.suggestedHoldLabel == "Client #2")
        model.ticket.add(product(model, "Café Gourmand"))
        #expect(await model.ticket.hold(label: "Marie"))
        #expect(model.ticket.suggestedHoldLabel == "Client #2")
    }

    @Test func aRefusedDestinationChangeKeepsThePreviousOne() async {
        let (model, api) = await makeModel()
        await model.ticket.openCounter()
        model.ticket.add(product(model, "Pizza Margherita AOP"))
        _ = try? await model.ticket.commitDrafts()
        let before = model.ticket.destination
        await api.setFailure(.server(status: 409, message: "Un reçu existe déjà sur cette commande."))
        await model.ticket.switchDestination(before == .eatIn ? .takeaway : .eatIn)
        #expect(model.ticket.destination == before)
        #expect(model.notifier.lastMessage == "Un reçu existe déjà sur cette commande.")
    }

    @Test func switchingDestinationChangesVat() async {
        let (model, _) = await makeModel()
        await model.ticket.openCounter()
        model.ticket.add(product(model, "Pizza Margherita AOP"))
        await model.ticket.switchDestination(.eatIn)
        #expect(model.ticket.totals.vatLines.first?.ratePercent == 10)
    }
}

@MainActor
@Suite("Happy Hour")
struct HappyHourTests {
    @Test func overrideAppliesReducedPricesOnlyOnSite() async {
        let (model, _) = await makeModel()
        #expect(await model.happyHour.activateOverride(pin: "1234", minutes: 30, reason: "Match"))
        #expect(model.happyHour.isActive)
        #expect(model.happyHour.remainingSeconds > 0)
        let beer = model.catalog.products.first { $0.name.hasPrefix("Bière") }!
        await model.ticket.load(table: "T1")
        model.ticket.add(beer)
        #expect(model.ticket.lines[0].unitPrice == Money(cents: 500))
        #expect(model.ticket.lines[0].isHappyHourApplied)
        #expect(model.ticket.lines[0].originalUnitPrice == Money(cents: 600))

        await model.ticket.openCounter(destination: .takeaway)
        model.ticket.add(beer)
        #expect(model.ticket.lines.last?.unitPrice == Money(cents: 600))
    }

    @Test func overrideNeedsSupervisor() async {
        let (model, _) = await makeModel()
        #expect(await model.happyHour.activateOverride(pin: "2468", minutes: 30, reason: "") == false)
        #expect(!model.happyHour.isActive)
    }

    @Test func countdownTicks() async {
        let (model, _) = await makeModel()
        model.happyHour.apply(HappyHourStatus(isActive: true, currentWindow: HappyHourWindow(startTime: nil, endTime: nil, remainingMinutes: 1)))
        #expect(model.happyHour.countdownText == "01:00")
        model.happyHour.tick()
        #expect(model.happyHour.countdownText == "00:59")
    }
}

@MainActor
@Suite("Cuisine, salle et fiscal")
struct OperationsTests {
    @Test func kitchenBumpRequiresKitchenRole() async {
        let (model, _) = await makeModel(pin: "2468")
        await model.ticket.load(table: "T1")
        model.ticket.add(model.catalog.products[0])
        await model.ticket.sendToKitchen()
        await model.kitchen.load()
        let ticket = model.kitchen.tickets(in: .pending)[0]
        await model.kitchen.bump(ticket)
        #expect(model.notifier.toasts.last?.kind == .error)
    }

    @Test func kitchenBumpAdvancesStatus() async {
        let (model, _) = await makeModel(pin: "5678")
        await model.ticket.load(table: "T1")
        model.ticket.add(model.catalog.products[0])
        await model.ticket.sendToKitchen()
        await model.kitchen.load()
        await model.kitchen.bump(model.kitchen.tickets(in: .pending)[0])
        #expect(model.kitchen.tickets(in: .inPreparation).count == 1)
    }

    @Test func floorAddAndOpenTable() async {
        let (model, _) = await makeModel()
        await model.floor.load()
        #expect(await model.floor.addTable(number: "Terrasse 1", capacity: 4))
        #expect(await model.floor.addTable(number: "T1", capacity: 2) == false)
        let table = model.floor.tables.first { $0.tableNumber == "Terrasse 1" }!
        #expect(await model.floor.open(table, covers: 3))
        #expect(model.floor.tables.first { $0.tableNumber == "Terrasse 1" }?.coversCount == 3)
    }

    @Test func zClosureAfterSales() async {
        let (model, _) = await makeModel()
        await model.ticket.load(table: "T1")
        model.ticket.add(model.catalog.products.first { $0.name == "Pizza 4 Fromages" }!)
        _ = await model.ticket.pay(method: .creditCard, amount: Money(cents: 1450), tendered: Money(cents: 1450))
        await model.fiscal.previewX()
        #expect(model.fiscal.report?.totalSalesTtc == Money(cents: 1450))
        #expect(model.fiscal.isSealed == false)
        #expect(await model.fiscal.executeZ())
        #expect(model.fiscal.isSealed)
        #expect(model.fiscal.report?.closureSequence == 1)
    }

    @Test func fiscalPrintXCallsApi() async {
        let (model, api) = await makeModel()
        await model.fiscal.printX()
        #expect(await api.calls.contains("printXReport"))
        #expect(model.notifier.toasts.last?.kind == .success)
    }

    @Test func zClosureRefusedWithOpenOrdersShowsMessage() async {
        let (model, _) = await makeModel()
        await model.ticket.load(table: "T1")
        model.ticket.add(model.catalog.products.first { $0.name == "Pizza 4 Fromages" }!)
        await model.ticket.sendToKitchen()
        #expect(await model.fiscal.executeZ() == false)
        #expect(model.notifier.toasts.last?.message.contains("T1") == true)
    }

    @Test func tablePaymentSendsTip() async {
        let (model, api) = await makeModel()
        await model.ticket.load(table: "T1")
        model.ticket.add(model.catalog.products.first { $0.name == "Pizza 4 Fromages" }!)
        let total = Money(cents: 1450)
        let due = total + Money(cents: 200)
        _ = await model.ticket.pay(method: .creditCard, amount: due, tendered: due, tip: Money(cents: 200))
        #expect(await api.lastPaymentRequest?.tipAmount == Money(cents: 200))
    }

    @Test func zClosureRefusedForWaiter() async {
        let (model, _) = await makeModel(pin: "2468")
        #expect(await model.fiscal.executeZ() == false)
    }

    @Test func fiscalVerifyChains() async {
        let (model, api) = await makeModel()
        let success = await model.fiscal.verify()
        #expect(success)
        #expect(model.fiscal.verificationResult?.isValid == true)
        #expect(await api.calls.contains("verifyChains"))
        #expect(model.notifier.toasts.last?.kind == .success)
    }

    @Test func fiscalVerifyChainsRefusedForWaiter() async {
        let (model, _) = await makeModel(pin: "2468")
        let success = await model.fiscal.verify()
        #expect(success == false)
        #expect(model.notifier.toasts.last?.kind == .error)
    }

    @Test func fiscalPeriodClosuresLoadAndExecute() async {
        let (model, api) = await makeModel()
        await model.fiscal.loadPeriodClosures()
        #expect(model.fiscal.periodClosures.isEmpty)
        #expect(await api.calls.contains("periodClosures"))

        let success = await model.fiscal.executePeriodClosure(type: .monthly, key: "2026-08")
        #expect(success)
        #expect(model.fiscal.periodClosures.count == 1)
        #expect(model.fiscal.periodClosures[0].periodKey == "2026-08")
        #expect(model.fiscal.periodClosures[0].periodType == .monthly)
        #expect(model.fiscal.periodClosures[0].closureSequence == 1)
        #expect(await api.calls.contains("executePeriodClosure"))
        #expect(model.notifier.toasts.last?.kind == .success)

        // Seconde clôture même période -> échec (409)
        let second = await model.fiscal.executePeriodClosure(type: .monthly, key: "2026-08")
        #expect(second == false)
        #expect(model.notifier.toasts.last?.kind == .error)
    }

    @Test func fiscalPeriodClosuresRefusedForWaiter() async {
        let (model, _) = await makeModel(pin: "2468")
        let success = await model.fiscal.executePeriodClosure(type: .monthly, key: "2026-08")
        #expect(success == false)
        #expect(model.notifier.toasts.last?.kind == .error)
    }

    @Test func fiscalReprintZUpdatesDuplicateNumber() async {
        let (model, api) = await makeModel()
        _ = await model.fiscal.executeZ()
        await model.fiscal.reprintZ()
        #expect(await api.calls.contains("reprintLatestClosure"))
        #expect(model.fiscal.lastDuplicateNumber == 1)
        #expect(model.notifier.toasts.last?.kind == .success)
    }

    @Test func fiscalReprintReceiptUpdatesDuplicateNumber() async {
        let (model, api) = await makeModel()
        await model.ticket.load(table: "T1")
        model.ticket.add(product(model, "Burger Gourmet Rossini"))
        let paid = await model.ticket.pay(method: .cash, amount: Money(cents: 1950), tendered: Money(cents: 1950))
        let success = await model.fiscal.reprintReceipt(receiptIdentifier: paid?.receiptNumber ?? "")
        #expect(success)
        #expect(await api.calls.contains("reprintReceipt"))
        #expect(model.fiscal.lastDuplicateNumber == 1)
        #expect(model.notifier.toasts.last?.kind == .success)
    }

    @Test func fiscalArchivesLoadCreateAndVerify() async throws {
        let (model, api) = await makeModel()
        _ = await model.fiscal.executePeriodClosure(type: .monthly, key: "2026-08")
        let closureId = model.fiscal.periodClosures[0].id

        await model.fiscal.loadArchives()
        #expect(model.fiscal.archives.isEmpty)

        let created = await model.fiscal.createArchive(periodClosureId: closureId)
        #expect(created)
        #expect(await api.calls.contains("createArchive"))
        #expect(model.fiscal.archives.count == 1)
        #expect(model.fiscal.archives[0].periodClosureId == closureId)
        #expect(model.fiscal.archives[0].fileName.localizedCaseInsensitiveContains("archive") && model.fiscal.archives[0].fileName.contains("2026-08"))
        #expect(model.notifier.toasts.last?.kind == .success)

        let archiveData = try Data(contentsOf: try await api.archiveFile(id: model.fiscal.archives[0].id))
        let validRes = await model.fiscal.verifyArchive(data: archiveData, fileName: model.fiscal.archives[0].fileName)
        #expect(validRes?.isValid == true)
        #expect(await api.calls.contains("verifyArchive"))
        #expect(model.notifier.toasts.last?.kind == .success)

        let invalidRes = await model.fiscal.verifyArchive(data: Data("CORRUPT".utf8), fileName: model.fiscal.archives[0].fileName)
        #expect(invalidRes?.isValid == false)
        #expect(invalidRes?.reason == "hash_mismatch")
        #expect(model.notifier.toasts.last?.kind == .error)
    }

    @Test func fiscalArchiveCreateRefusedForWaiter() async {
        let (model, _) = await makeModel(pin: "2468")
        let closureId = UUID()
        let created = await model.fiscal.createArchive(periodClosureId: closureId)
        #expect(created == false)
        #expect(model.notifier.toasts.last?.kind == .error)
    }

    @Test func theFecFileNeverLeavesTheTemporaryFolder() async throws {
        let (model, _) = await makeModel()
        model.settings.siren = " 732 829 320 "
        await model.fiscal.exportFec(from: Date(timeIntervalSince1970: 0), to: Date())
        let file = try #require(model.fiscal.exportedFile)
        #expect(file.deletingLastPathComponent().standardizedFileURL == FileManager.default.temporaryDirectory.standardizedFileURL)
        #expect(file.lastPathComponent.hasPrefix("732829320FEC"))
    }

    @Test func archiveSharingAndVerdictAreKept() async {
        let (model, api) = await makeModel()
        _ = await model.fiscal.executePeriodClosure(type: .monthly, key: "2026-08")
        _ = await model.fiscal.createArchive(periodClosureId: model.fiscal.periodClosures[0].id)
        let archive = model.fiscal.archives[0]
        #expect(await model.fiscal.shareArchive(id: archive.id))
        #expect(model.fiscal.exportedArchiveFile?.lastPathComponent == SafeFileName.sanitized(archive.fileName, fallback: "archive.zip"))
        #expect(await api.calls.contains("archiveFile"))
        _ = await model.fiscal.verifyArchive(data: Data("CORRUPT".utf8), fileName: archive.fileName)
        #expect(model.fiscal.archiveVerification?.reason == "hash_mismatch")
        #expect(await model.fiscal.shareArchive(id: UUID()) == false)
        #expect(model.fiscal.exportedArchiveFile == nil)
    }

    @Test func anArchiveFileAboveTheCeilingIsRefusedWithoutReadingIt() async throws {
        let (model, api) = await makeModel()
        model.fiscal.maxArchiveFileBytes = 4
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("big-\(UUID().uuidString).zip")
        try Data("12345".utf8).write(to: url)
        #expect(await model.fiscal.verifyArchiveFile(at: url) == nil)
        #expect(await api.calls.contains("verifyArchive") == false)
        #expect(model.notifier.lastMessage == L10n.string("fiscal.archive_too_large"))
    }
}

@MainActor
@Suite("Back-office")
struct AdminTests {
    @Test func productCrud() async {
        let (model, _) = await makeModel()
        let draft = ProductDraft(name: "Mojito", categoryId: "CAT_DRINKS", price: Money(cents: 900), taxRatePercent: 20, stationId: "BAR")
        #expect(await model.catalogAdmin.saveProduct(id: nil, draft: draft))
        let mojito = model.catalog.products.first { $0.name == "Mojito" }!
        var edited = ProductDraft(product: mojito)
        edited.price = Money(cents: 950)
        #expect(await model.catalogAdmin.saveProduct(id: mojito.id, draft: edited))
        #expect(model.catalog.products.first { $0.id == mojito.id }?.price == Money(cents: 950))
        await model.catalogAdmin.archive(model.catalog.products.first { $0.id == mojito.id }!)
        #expect(!model.catalog.products.contains { $0.id == mojito.id })
    }

    @Test func invalidProductRejected() async {
        let (model, _) = await makeModel()
        #expect(await model.catalogAdmin.saveProduct(id: nil, draft: ProductDraft(name: "", categoryId: "CAT_DRINKS", price: Money(cents: 100))) == false)
    }

    @Test func staffPinValidation() async {
        let (model, _) = await makeModel()
        #expect(await model.staff.save(id: nil, name: "Léa", role: .waiter, pin: "12") == false)
        #expect(await model.staff.save(id: nil, name: "Léa", role: .waiter, pin: "4321"))
        await model.staff.load()
        #expect(model.staff.members.contains { $0.name == "Léa" })
    }

    @Test func printerValidation() {
        #expect(PrinterStore.isValidIPv4("192.168.1.200"))
        #expect(!PrinterStore.isValidIPv4("192.168.1"))
        #expect(!PrinterStore.isValidIPv4("300.1.1.1"))
    }

    @Test func silentStatusRefreshNeverNotifiesAndKeepsStatuses() async {
        let (model, api) = await makeModel()
        await model.printers.loadStatuses()
        let before = model.printers.statuses
        #expect(!before.isEmpty)
        await api.setFailure(.transport("hors ligne"))
        await model.printers.refreshStatuses()
        #expect(model.printers.statuses == before)
        #expect(model.notifier.toasts.isEmpty)
        await model.printers.loadStatuses()
        #expect(model.notifier.toasts.count == 1)
    }

    @Test func gridEditorAssignSwapAndResize() async {
        let (model, _) = await makeModel()
        await model.gridEditor.select(category: "CAT_DRINKS")
        let water = model.catalog.products.first { $0.name.hasPrefix("Eau") }!
        await model.gridEditor.assign(product: water, at: GridPosition(row: 3, column: 3), label: "Eau", colorHex: "#00AAFF")
        #expect(model.gridEditor.layout?.slot(at: GridPosition(row: 3, column: 3))?.productId == water.id)
        await model.gridEditor.move(from: GridPosition(row: 3, column: 3), to: GridPosition(row: 0, column: 0))
        #expect(model.gridEditor.layout?.slot(at: GridPosition(row: 0, column: 0))?.productId == water.id)
        await model.gridEditor.applyDimensions(columns: 5, rows: 3, applyToAll: false)
        #expect(model.gridEditor.layout?.columnsCount == 5)
        await model.gridEditor.addPage()
        #expect(model.gridEditor.pageIndex == 1)
        #expect(model.gridEditor.layout?.totalPages == 2)
    }

    @Test func happyHourAdminBatchRules() async {
        let (model, _) = await makeModel()
        await model.happyHourAdmin.load()
        let pizzaIds = Set(model.catalog.products.filter { $0.categoryId == "CAT_PIZZAS" }.map(\.id))
        #expect(await model.happyHourAdmin.applyToProducts(pizzaIds, mode: .fixedPrice, value: 9))
        #expect(await model.happyHourAdmin.applyToCategories(["CAT_DESSERTS"], percent: 150) == false)
        #expect(model.happyHourAdmin.selectedSchedule?.priceRules.count == 4)
        let ruleIds = Set(model.happyHourAdmin.selectedSchedule!.priceRules.compactMap(\.id).prefix(2))
        await model.happyHourAdmin.deleteRules(ruleIds)
        #expect(model.happyHourAdmin.selectedSchedule?.priceRules.count == 2)
    }

    @Test func happyHourScheduleValidation() async {
        let (model, _) = await makeModel()
        await model.happyHourAdmin.load()
        #expect(await model.happyHourAdmin.create(HappyHourSchedule(name: "Brunch", daysOfWeek: [], startTime: "11:00", endTime: "14:00")) == false)
        #expect(await model.happyHourAdmin.create(HappyHourSchedule(name: "Brunch", daysOfWeek: [0, 6], startTime: "11:00", endTime: "14:00")))
        #expect(model.happyHourAdmin.selectedSchedule?.name == "Brunch")
    }
}

@MainActor
@Suite("Appairage")
struct PairingStateTests {
    @Test func pairAndUnpairUpdateSettingsAndStore() {
        let store = InMemoryCredentialStore()
        let settings = TerminalSettings(defaults: UserDefaults(suiteName: "PosKitTests-\(UUID().uuidString)")!, credentialStore: store)
        #expect(!settings.isPaired)
        #expect(settings.terminalId.isEmpty)

        #expect(settings.pair(serverURL: "http://192.168.1.10:5080", credentials: .demo))
        #expect(settings.isPaired)
        #expect(settings.terminalId == "T01")
        #expect(settings.serverURL == "http://192.168.1.10:5080")
        #expect(store.load() == .demo)

        settings.unpair()
        #expect(!settings.isPaired)
        #expect(store.load() == nil)
        #expect(settings.serverURL == "http://192.168.1.10:5080")
    }

    @Test func pairFailsWhenStoreCannotPersist() {
        final class FailingCredentialStore: DeviceCredentialStore {
            func load() -> DeviceCredentials? { nil }
            func save(_ credentials: DeviceCredentials) -> Bool { false }
            func clear() {}
        }
        let settings = TerminalSettings(defaults: UserDefaults(suiteName: "PosKitTests-\(UUID().uuidString)")!, credentialStore: FailingCredentialStore())
        let previousURL = settings.serverURL
        #expect(!settings.pair(serverURL: "http://192.168.1.10:5080", credentials: .demo))
        #expect(!settings.isPaired)
        // Sinon le nouvel essai croirait le serveur inchangé et ne se reconnecterait pas.
        #expect(settings.serverURL == previousURL)
    }

    @Test func credentialsAreRestoredAtLaunch() {
        let settings = TerminalSettings(defaults: UserDefaults(suiteName: "PosKitTests-\(UUID().uuidString)")!, credentialStore: InMemoryCredentialStore(.demo))
        #expect(settings.isPaired)
        #expect(settings.credentials?.serverName == "Serveur démo")
    }

    @Test func revokedDeviceOnPaymentUnpairsAndKeepsDraft() async {
        let (model, api) = await makeModel()
        await model.ticket.load(table: "T1")
        model.ticket.add(product(model, "Pizza 4 Fromages"))
        await api.setFailure(.deviceNotPaired)

        let outcome = await model.ticket.pay(method: .cash, amount: Money(cents: 1450), tendered: Money(cents: 2000))

        #expect(outcome == nil)
        #expect(!model.settings.isPaired)
        #expect(!model.ticket.lines.isEmpty)
        #expect(model.notifier.lastMessage == APIError.deviceNotPaired.errorDescription)
    }

    @Test func rePairingOnSameServerKeepsDraftAndSwapsDeviceToken() async {
        let (model, api) = await makeModel()
        let serverURL = model.settings.serverURL
        await model.ticket.load(table: "T1")
        model.ticket.add(product(model, "Pizza 4 Fromages"))
        await api.setFailure(.deviceNotPaired)
        _ = await model.ticket.pay(method: .cash, amount: Money(cents: 1450), tendered: Money(cents: 2000))
        #expect(!model.settings.isPaired)
        await api.setFailure(nil)

        #expect(await model.applyPairing(serverURL: serverURL, credentials: .demo))

        #expect(model.settings.isPaired)
        #expect(!model.ticket.lines.isEmpty)
        #expect(model.ticket.tableNumber == "T1")
        #expect(await api.calls.contains("setDeviceToken"))
    }
}

@MainActor
@Suite("Impression")
struct PrintingStoreTests {
    @Test func kitchenLanguageSaved() async {
        let (model, _) = await makeModel()
        await model.settingsStore.load()
        await model.settingsStore.setKitchenTicketLanguage("ar")
        #expect(model.settingsStore.settings?.kitchenTicketLanguage == "ar")
        #expect(model.settingsStore.settings?.receiptLanguage == "fr")
        await model.settingsStore.setReceiptLanguage("en")
        #expect(model.settingsStore.settings?.kitchenTicketLanguage == "ar")
    }

    @Test func retryFailedJobReloads() async throws {
        let (model, api) = await makeModel()
        let printer = try #require(try await api.printers().first)
        try await api.seedFailedPrintJob(printerId: printer.id)
        await model.printers.loadJobs(printerId: printer.id)
        let job = try #require(model.printers.jobs[printer.id]?.first)
        #expect(job.status == "Failed")
        await model.printers.retry(job)
        #expect(model.printers.jobs[printer.id]?.first?.status == "Pending")
        #expect(model.printers.statuses.first { $0.printerId == printer.id }?.pendingCount == 1)
    }

    @Test func cancelJobReloads() async throws {
        let (model, api) = await makeModel()
        let printer = try #require(try await api.printers().first)
        try await api.seedFailedPrintJob(printerId: printer.id)
        await model.printers.loadJobs(printerId: printer.id)
        let job = try #require(model.printers.jobs[printer.id]?.first)
        await model.printers.cancel(job)
        #expect(model.printers.jobs[printer.id]?.isEmpty == true)
    }

    @Test func tablePaymentSendsReceiptFlag() async {
        let (model, api) = await makeModel()
        await model.ticket.load(table: "T1")
        model.ticket.add(product(model, "Pizza 4 Fromages"))
        _ = await model.ticket.pay(method: .creditCard, amount: Money(cents: 1450), tendered: Money(cents: 1450), printReceipt: true)
        #expect(await api.lastPaymentRequest?.requestReceiptPrint == true)
        #expect(model.ticket.lastPrintQueued == true)
    }

    @Test func categoryStationSaved() async {
        let (model, _) = await makeModel()
        let cat = model.catalog.categories[0]
        #expect(await model.catalogAdmin.saveCategory(id: cat.id, name: cat.name, colorHex: "#111111", preparationStationId: "BAR"))
        #expect(model.catalog.categories.first { $0.id == cat.id }?.preparationStationId == "BAR")
    }

    @Test func printerStatusEventRaisesAlert() async {
        let (model, _) = await makeModel()
        await model.handle(.printerStatusChanged(printerId: nil, name: "Cuisine", isOnline: false, pendingCount: 2))
        #expect(model.printerAlert?.contains("Cuisine") == true)
    }
}

@MainActor
@Suite("Réglages restaurant")
struct SettingsStoreTests {
    @Test func loadsAndUpdatesEstablishmentSettings() async {
        let (model, _) = await makeModel()
        let store = model.settingsStore
        await store.load()
        #expect(store.settings != nil)

        let success = await store.updateEstablishment(
            companyName: "Bistro Parisien",
            addressLines: "10 Rue de Paris\n75001 Paris",
            siret: "98765432109876",
            vatNumber: "FR98765432109",
            certificateNumber: "NF525-TEST",
            fiscalYearStartMonth: 4,
            fiscalYearStartDay: 1
        )
        #expect(success)
        #expect(store.settings?.companyName == "Bistro Parisien")
        #expect(store.settings?.siret == "98765432109876")
        #expect(store.settings?.vatNumber == "FR98765432109")
        #expect(store.settings?.certificateNumber == "NF525-TEST")
        #expect(store.settings?.fiscalYearStartMonth == 4)
        #expect(store.settings?.fiscalYearStartDay == 1)
    }

    @Test func settingLanguagePreservesEstablishmentFields() async {
        let (model, _) = await makeModel()
        let store = model.settingsStore
        _ = await store.updateEstablishment(
            companyName: "Bistro Parisien",
            addressLines: "10 Rue de Paris",
            siret: "98765432109876",
            vatNumber: "FR98765432109",
            certificateNumber: "NF525-TEST",
            fiscalYearStartMonth: 1,
            fiscalYearStartDay: 1
        )
        await store.setReceiptLanguage("fr")
        #expect(store.settings?.receiptLanguage == "fr")
        #expect(store.settings?.companyName == "Bistro Parisien")
        #expect(store.settings?.siret == "98765432109876")
    }
}

@Suite("Noms de fichiers sûrs")
struct SafeFileNameTests {
    @Test func onlyTheLastSafeComponentIsKept() {
        #expect(SafeFileName.sanitized("../../evilFEC1.txt", fallback: "f") == "evilFEC1.txt")
        #expect(SafeFileName.sanitized("a\\b/archive-T01-M-2026-09.zip", fallback: "f") == "archive-T01-M-2026-09.zip")
        #expect(SafeFileName.sanitized("FEC du 1er été.txt", fallback: "f") == "FEC_du_1er__t_.txt")
        let long = SafeFileName.sanitized(String(repeating: "a", count: 300) + ".zip", fallback: "f")
        #expect(long.count == SafeFileName.maxLength && long.hasSuffix(".zip"))
        for unsafe in ["", "..", ".", "a/..", "/"] { #expect(SafeFileName.sanitized(unsafe, fallback: "f") == "f", Comment(rawValue: unsafe)) }
    }
}

/// Validation des imprimantes selon le transport (lot 4d). Mêmes cas que `PrinterAddressTests` de PosPrinters.
@MainActor @Suite struct PrinterTransportValidationTests {
    private func p(_ kind: PrinterTransportKind, _ id: String?, ip: String = "", name: String = "P") -> Printer {
        Printer(name: name, ipAddress: ip, transport: kind, deviceIdentifier: id)
    }

    @Test(arguments: ["bluetooth:00:11:62:AA:BB:CC", "bluetoothLE:ABC-123", "usb:SN42", "lan:192.168.1.50"])
    func starValid(id: String) { #expect(PrinterStore.isValidDeviceIdentifier(id, transport: .star)) }

    @Test(arguments: ["serial:123", "nocolon", "usb:", ""])
    func starInvalid(id: String) { #expect(!PrinterStore.isValidDeviceIdentifier(id, transport: .star)) }

    @Test(arguments: ["TM_M30;TCP:192.168.1.60", "TM_T20;BT:00:11:22", "USB:ABC", "TCP:1.2.3.4"])
    func epsonValid(id: String) { #expect(PrinterStore.isValidDeviceIdentifier(id, transport: .epson)) }

    @Test(arguments: ["192.168.1.60", "TM_M30;192.168.1.60", ";TCP:1.2.3.4", "TCP:", "XYZ:1", ""])
    func epsonInvalid(id: String) { #expect(!PrinterStore.isValidDeviceIdentifier(id, transport: .epson)) }

    @Test func validateKeys() {
        #expect(PrinterStore.validate(p(.lan, nil, ip: "10.0.0.1")) == nil)
        #expect(PrinterStore.validate(p(.lan, nil, ip: "")) == "admin.ip_invalid")
        #expect(PrinterStore.validate(p(.lan, nil, ip: "10.0.0.1", name: " ")) == "admin.name_required")
        #expect(PrinterStore.validate(p(.star, "bluetooth:AA")) == nil)
        #expect(PrinterStore.validate(p(.star, "bluetooth:")) == "admin.device_identifier_invalid")
        #expect(PrinterStore.validate(p(.epson, "TM_T88;TCP:1.2.3.4")) == nil)
        #expect(PrinterStore.validate(p(.epson, "XYZ:1")) == "admin.device_identifier_invalid")
        #expect(PrinterStore.validate(p(.star, nil, ip: "10.0.0.1")) == nil)
        #expect(PrinterStore.validate(p(.star, nil, ip: "")) == "admin.ip_invalid")
        #expect(PrinterStore.validate(p(.star, "bluetooth:AA", name: "")) == "admin.name_required")
    }

    @Test func spyApiAppliesSameRules() async throws {
        let api = try SpyPosAPI.demo()
        _ = try await api.login(pin: "1234")
        let ok = p(.star, "bluetooth:00:11:62:AA:BB:CC")
        try await api.savePrinter(ok, isNew: true)
        #expect(try await api.printers().contains { $0.id == ok.id })
        await #expect(throws: APIError.self) { try await api.savePrinter(p(.epson, "XYZ:1"), isNew: true) }
        await #expect(throws: APIError.self) { try await api.savePrinter(p(.lan, nil, ip: ""), isNew: true) }
        let msg = try await api.testPrinter(id: ok.id).message
        #expect(msg.contains("bluetooth:00:11:62:AA:BB:CC") && !msg.contains(":9100"))
    }
}
