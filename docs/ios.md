# Client iPad natif (SwiftUI)

Extrait de `CLAUDE.md` (déplacé pour alléger le contexte). Présentation et installation : `ios/README.md`. Mode autonome : `docs/historique-migrations.md`.

## Architecture

- App SwiftUI native (Swift 6, iPadOS 17+) dans `ios/`, à parité de fonctions avec le client web. C'est **l'app iPad canonique** (pas MAUI ni Flutter) : lors d'une fusion de branches, garder son design existant ; demander avant de choisir entre deux versions concurrentes de l'app.
- Toute la logique est dans le paquet Swift `PosKit` (calculs `Core`, modèles Codable, protocole `PosAPI` + `HTTPPosAPI`, client SignalR minimal, stores `@Observable`). Les vues SwiftUI de `RestaurantPOS/` ne parlent qu'aux stores, jamais au réseau.
- Pas de backend en mémoire : `-UITestMode` tourne sur `LocalPosAPI` (SQLite `:memory:` avec données de démo, aussi comme « serveur » en mode serveur ; appairage et sauvegarde serveur sont propres au serveur et non pris en charge là). Les tests de stores utilisent `SpyPosAPI` (cible de test : un vrai `LocalPosAPI` derrière une couche qui enregistre les appels et les clés d'idempotence, injecte latence, erreurs et réponses perdues, et rejoue une clé connue comme `IdempotencyFilter`).
- L'API serveur ne fait qu'**ajouter** des lignes de commande : l'iPad garde un ticket brouillon local et ne l'envoie qu'à l'envoi cuisine, au paiement, à la remise, à la mise en attente, au transfert ou au changement de table.
- Éviter les noms de types qui entrent en collision avec SwiftUI ou Foundation (ex. `Category`, `GridLayout`). Découper les gros `body` SwiftUI pour éviter les dépassements de temps du vérificateur de types.

## Commandes

```bash
cd ios && xcodegen generate      # le .xcodeproj est généré depuis project.yml : modifier project.yml, jamais le .xcodeproj
./scripts/test.sh unit           # PosKit (Swift Testing) + PosPrinters
./scripts/test.sh ui             # XCUITest sur simulateur iPad, ~8 min
POS_SERVER_URL=http://localhost:5080 ./scripts/test.sh ui   # + PairingUITests contre la vraie API .NET (ignorés sans)
POS_API_URL=http://localhost:5080 ./scripts/test.sh contract   # parcours en direct contre la vraie API .NET
cd Packages/PosKit && swift test --filter <NomDuTest>          # un seul test unitaire
```

Arguments de lancement réservés aux tests : `-UITestMode` (base SQLite de démo en mémoire, sans serveur), `-UITestPaired` (démarre déjà appairé), `-UITestPin 1234`, `-UITestSection <Router.Section>` (ex. `floor`, `kitchen`, `fiscal`, `admin`, `bookings`, `menu`, `takings`), `-UITestHappyHour`, `-UITestLocal` (mode autonome, base SQLite en mémoire avec données de démonstration), `-UITestLocalBlank` (mode autonome vierge : première configuration), `-UITestModeChoice` (écran « Serveur / Autonome »).

## Simulateur

Depuis `ios/` (le skill `/sim` fait tout) :

```bash
xcodegen generate && xcodebuild -project RestaurantPOS.xcodeproj -scheme RestaurantPOS \
  -destination 'platform=iOS Simulator,id=<udid de « iPad Pro 13-inch (M5) »>' \
  -derivedDataPath build/DerivedData CODE_SIGNING_ALLOWED=NO build
xcrun simctl install <udid> build/DerivedData/Build/Products/Debug-iphonesimulator/RestaurantPOS.app
xcrun simctl launch <udid> com.restaurantpos.ipad [-UITestMode -UITestPaired -UITestPin 1234 -UITestSection bookings]
```

`xcrun simctl list devices available` donne l'UDID ; une capture : `xcrun simctl io <udid> screenshot out.png`. Les réglages d'apparence mémorisés survivent à une réinstallation sans `xcrun simctl uninstall`.

**L'appairage exige une app signée** : ne jamais compiler avec `CODE_SIGNING_ALLOWED=NO` pour tester l'appairage ou la découverte.
