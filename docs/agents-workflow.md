# Travail des agents IA

Règles pour faire travailler des agents (Claude Code ou autres) sur ce dépôt sans casser le fiscal ni se marcher dessus. Elles complètent `CLAUDE.md` (règles d'or) et `.github/CODEOWNERS` (revue humaine selon le risque).

## File de travail

- La file de travail, ce sont les **issues GitHub**. Une feature passe par spec-kit (`specs/NNN-*/spec.md`, `plan.md`, `tasks.md`), puis le skill `speckit-taskstoissues` (`.agents/skills/`) transforme `tasks.md` en issues, une par tâche.
- Une issue = une tâche = **une PR**. La PR cite l'issue (`Closes #N`) et remplit le modèle (`.github/pull_request_template.md`).
- Un agent prend une issue en s'assignant (ou en posant le label `en-cours`) avant de commencer, pour que deux agents ne prennent pas la même.

## Un agent = un worktree = une zone

- Chaque agent travaille dans **son propre `git worktree`**, sur sa propre branche (`agent/<issue>-<sujet>`), jamais dans le checkout principal ni sur `main`.
- Chaque tâche appartient à **une seule zone** :

| Zone | Chemins |
|---|---|
| Fiscal | `Infrastructure/Services/Fiscal*`, `CheckoutPaymentService`, `NF525FiscalAuditService`, `FecExportService`, `ArchiveNotice`, `ReceiptContextBuilder`, `LineSelectionQuoting`, `Domain/ValueObjects/Receipt*`, `Money` |
| Autonome iPad | `ios/Packages/PosKit/Sources/PosKit/Local/` |
| Impression | `Infrastructure/Printing/`, `PosKit/Printing/`, `ios/Packages/PosPrinters/` |
| Schéma et démarrage | `Program.cs`, `AppDbContext.cs` |
| Sécurité | `Security/`, appairage, `IdempotencyFilter`, `BackupCrypto` |
| Web | `src/RestaurantPos.Api/wwwroot/` (`app.js`, `styles.css`, `i18n/`) |
| iPad (UI) | `ios/RestaurantPOS/`, `ios/Packages/PosKit/Sources/PosKit/{Stores,Models,Networking}` |
| Backend (autre) | le reste de `src/` |
| Docs et CI | `docs/`, `specs/`, `.github/` |

- Une tâche qui touche deux zones se découpe en deux issues, dans l'ordre (souvent .NET d'abord, puis le miroir Swift avec la fixture régénérée).

## Parallélisme

- **Deux agents en parallèle au maximum.**
- **Jamais deux agents sur `app.js`** en même temps (fichier unique de 8 471 lignes : conflits garantis) tant qu'il n'est pas découpé (voir plus bas).
- **Jamais deux agents sur le fiscal** (zone Fiscal ou Autonome iPad) en même temps : les chaînes, les fixtures `*_reference.json` et les migrations `Local/` doivent avancer dans un ordre unique.
- Deux agents ne touchent jamais le même fichier. En cas de doute, sérialiser.

## Tentatives et échec

- Un agent fait **au plus 2 tentatives** pour faire passer la suite de tests après une correction.
- Après le 2ᵉ échec, il s'arrête, ne pousse rien de cassé sur la branche partagée et **ouvre (ou commente) une issue avec le diagnostic** : commande lancée, sortie d'erreur utile, hypothèses écartées, prochaine piste. Pas de boucle.
- Un test connu comme instable (`docs/lessons.md`) se relance seul une fois avant de compter comme échec.

## Avant de pousser

- Suite complète : `dotnet build` + `dotnet test RestaurantPos.slnx`, `ios/scripts/test.sh unit`, Playwright si le web change.
- Avancement dans `docs/plans/<plan>-progress.md` (statut, nombres de tests .NET / PosKit / web, constats ouverts).
- La CI pose `revue-humaine` ou `auto-merge-ok` (`risk-label.yml`). Une PR `revue-humaine` attend la revue du propriétaire (CODEOWNERS) ; aucun agent ne fusionne lui-même.

## Plan de découpage de `wwwroot/app.js` (à faire plus tard)

État : `app.js` fait 8 471 lignes, une seule fermeture `DOMContentLoaded` avec un objet `state` partagé et 256 fonctions internes ; chargé par `index.html` en `<script>` classique après `i18n.js` et SignalR (CDN).

Principe : modules ES natifs (`<script type="module">`), sans bundler ni dépendance, extraits **un par PR**, chaque PR gardant la suite Playwright verte. Comportement inchangé : on déplace, on ne réécrit pas.

1. **Socle** : `index.html` charge `app.js` en `type="module"` ; extraire `state.js` (l'objet `state` exporté) et `api.js` (wrapper `fetch`, jetons, `X-Device-Token`, `intentKey`/`Idempotency-Key`, `showToast`). Le reste de `app.js` les importe.
2. **Modules feuilles** (peu de dépendances entrantes), un par PR, dans cet ordre : `bookings.js` (réservations, ~l. 540–950), `kitchen-hub.js` et `happy-hour.js` (SignalR, bandeau, ~l. 8177–8460), `devices.js` (appairage, ~l. 7115–7375), `printers.js`, `grid-admin.js` (grilles, ~l. 7739–8100).
3. **Back-office** : `admin.js` (opérateurs, établissement, ~l. 5136–5900), `stock.js` (~l. 4449–4830), `cash-alerts.js` (~l. 4834–5130), `fiscal-view.js` (X/Z, vérification, clôtures, ~l. 6537–7110). Ce dernier touche à l'affichage fiscal : revue humaine.
4. **Cœur de caisse** en dernier : `cart.js` (panier, sièges, remises, ~l. 1861–2540), `payment.js` (paiement, partage, chambre, ~l. 2540–3650), `floor.js` (salle, ~l. 4111–4450), `menu.js` (catégories, produits, allergènes, ~l. 1114–1860).
5. Quand `app.js` n'est plus qu'un point d'entrée, lever la règle « un seul agent sur `app.js` » : la règle devient « un seul agent par module ».

Garde-fous à chaque étape : test Playwright `xss.spec.ts` vert (l'échappement doit suivre le code déplacé), aucun nouveau global `window.*`, cache-busting `?v=` mis à jour dans `index.html`.
