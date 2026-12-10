# Paiement par TPE

Le serveur envoie le montant au terminal de paiement, attend la décision du client, et ne solde le ticket qu'après l'accord.

## Flux

1. L'opérateur choisit « Carte » : le client (web ou iPad) appelle `POST /api/checkout/pay` ou `POST /api/orders/counter/checkout`, comme avant.
2. Pour chaque règlement `CreditCard`, le serveur envoie le montant (pourboire inclus) au TPE **avant toute écriture** (`CardTerminalCharger`).
3. Refus, délai dépassé ou terminal injoignable : réponse `402 {code, message}`, aucun reçu écrit, commande et pourboire intacts. L'opérateur relance en appuyant à nouveau sur « Payer ».
4. Accord : le reçu fiscal NF525 est écrit et le ticket est soldé, comme pour un paiement classique.

Codes de refus : `card_declined`, `card_timeout` (rien n'est débité, le terminal est annulé), `card_terminal_unavailable`, `card_terminal_busy` (un autre paiement est en cours : jamais de double débit).

Sans fournisseur configuré, rien ne change : la carte reste saisie à la main (TPE autonome).

## Configuration

| Clé (variable d'environnement) | Rôle |
|---|---|
| `CardTerminal:Provider` (`CardTerminal__Provider`) | `Simulator` ou `Stripe`. Absent = pas de TPE piloté. |
| `CardTerminal:TimeoutSeconds` | Attente maximale de la décision, 60 par défaut. L'iPad coupe à 90 s. |
| `CardTerminal:Stripe:SecretKey` | Clé secrète Stripe (`sk_…`). |
| `CardTerminal:Stripe:ReaderId` | Identifiant du lecteur (`tmr_…`). |

`Simulator` : accepte tout montant, refuse ceux dont les centimes valent 13 (ex. 10,13 €). Tout reçu payé par carte avec le simulateur porte « SIMULATION — TICKET FACTICE » (champ `simulation` du contexte signé), annulation et duplicata compris. Même mention avec Stripe en mode test (clé `sk_test_…` ou `rk_test_…`), sur le serveur comme sur l'iPad autonome. Ces ventes restent dans les totaux X et Z, qui les signalent à part (« Dont ventes simulées »), et n'entrent pas dans le FEC.

## Mode autonome de l'iPad

Même flux, mais c'est l'iPad qui parle à Stripe (`StripeCardTerminal.swift`, `LocalPosAPI+CardPayment.swift`) : Administration → section « Terminal de paiement (TPE) ».
Saisir une **clé restreinte** Stripe (`rk_…`, droits PaymentIntents et Terminal seulement) et l'identifiant du lecteur (`tmr_…`). Une clé secrète complète (`sk_…`) est refusée : la clé est stockée dans le Trousseau de l'iPad (propre à l'appareil, hors sauvegarde et iCloud).
Mêmes refus que le serveur (402 : carte refusée, terminal injoignable ou occupé, délai de 60 s dépassé), même relance.

## Marques

| Marque | Statut | Voie d'intégration |
|---|---|---|
| Simulateur | fait | essais, démonstration |
| Stripe Terminal (BBPOS WisePOS E, Stripe S700) | fait, testé contre un faux serveur HTTP, **pas contre un vrai lecteur** | API REST « server-driven » |
| SumUp (Solo) | à faire | API cloud REST, un adaptateur de la même taille |
| Adyen, Mollie | à faire | API cloud REST |
| Ingenico, Verifone, PAX (Worldline, Crédit Agricole…) | à faire | protocole Concert/Nexo sur le réseau local : adaptateur plus long, certification de la banque |

Ajouter une marque = une classe `ICardTerminal` dans `Infrastructure/Payments/` et un `case` dans `Program.cs`.

## Limites connues

- Un seul lecteur pour tout le restaurant, un encaissement à la fois.
- Mode autonome de l'iPad : Stripe seulement (voir ci-dessous). Les terminaux en réseau local (Concert/Nexo) ne sont pas faits, ni en mode serveur ni en mode autonome.
- Mode autonome : l'iPad parle directement à Stripe. Une carte ne peut pas dépasser le dû, sinon le TPE débiterait un règlement que l'encaissement refuserait ensuite (même contrôle côté .NET : à faire).
- Si la carte est débitée mais que le reçu ne peut pas être écrit (conflit rare), une erreur est journalisée avec la référence du TPE : le remboursement se fait à la main depuis le tableau de bord du fournisseur.
- Remboursement automatique lors de l'annulation d'un reçu (`/void`) : non fait.
