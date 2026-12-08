# Avancement : sièges par ligne et suite active

| Tâche | Statut | Tests .NET | PosKit | Web | Revue |
|-------|--------|------------|--------|-----|-------|
| 1. .NET : siège sur la ligne de commande | faite | 1295 OK (Domain 109, Infrastructure 584, Api 602) | non lancé (fixtures seatNumber ajoutées, décodage en tâche 4) | n/a | en attente |
| 2. .NET : changer le siège d'une ligne non envoyée | faite | 1303 OK (Domain 109, Infrastructure 584, Api 610) | n/a | n/a | en attente |
| 3. .NET : siège sur le ticket et l'écran cuisine | faite | 1305 OK (Domain 109, Infrastructure 584, Api 612) | 5 échecs attendus, miroir Swift en tâche 5 (TicketTextsTests clé `kitchen_ticket.seat`, TicketBuilderReferenceTests 2 scénarios `kitchen_seat_*`) | n/a | en attente |
| 4. PosKit : modèles, API HTTP et en mémoire | faite | n/a | 929 tests, 924 OK + 5 échecs attendus (tâche 5) ; 3 tests ajoutés (LineSeatTests, NetworkingTests, assertions ContractDecodingTests) ; `LocalPosAPI.setLineSeat` lève `unsupported` jusqu à la tâche 5 | n/a | en attente |
| 5. PosKit autonome : V21 et parité | faite | 1305 OK (Domain 109, Infrastructure 584, Api 612) | 938 OK, 0 échec (+7 LocalSeatTests, +2 LineSeatTests InMemory) | n/a | en attente |
| 6. PosKit : siège et suite actifs dans `TicketStore` | faite | n/a | 944 OK, 0 échec (+6 TicketStoreSeatTests) | n/a | en attente |
| 7. iPad : interface (sièges, suite active, « Envoyer – N articles », paiement par siège, « S2 » cuisine) | faite | n/a | 944 OK (LocalizationTests accepte les pluriels) ; UI : testSeatSplitPayment OK, suite complète voir rapport | n/a | en attente |
| 8. Web : interface (porté depuis `feat/sieges-suite-active`) | faite | 1305 OK (Domain 109, Infrastructure 584, Api 612) | 944, 943 OK (`LANPrinterTransport` instable sous charge, 4/4 relancé seul) ; contrat 8 OK | 175 OK | revue finale en attente |
