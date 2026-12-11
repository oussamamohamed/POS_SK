# CLAUDE.md

POS de restaurant pour iPad, conforme NF525 (fiscalité française). Le code fait foi sur les docs (`PLAN.md` parle encore de MAUI, MediatR, PostgreSQL : rien de cela n'existe).

- `src/` : backend .NET 10 (`RestaurantPos.slnx`), Domain ← Application ← Infrastructure ← Api, Minimal API, SQLite, sans MediatR.
- `src/RestaurantPos.Api/wwwroot/` : client web tactile (`app.js`), même origine que l'API (pas de CORS).
- `ios/` : app iPad SwiftUI canonique, logique dans le paquet `PosKit`, mode autonome dans `Local/`.

## Commandes

```bash
dotnet build RestaurantPos.slnx && dotnet test RestaurantPos.slnx    # avertissements = erreurs ; dotnet format si doute
cd ios && ./scripts/test.sh unit                                    # PosKit + PosPrinters ; ui = XCUITest (~8 min)
cd tests/RestaurantPos.Web.E2ETests && POS_WEB_URL=http://localhost:5080 npm test   # API lancée
ASPNETCORE_ENVIRONMENT=Development ASPNETCORE_URLS=http://0.0.0.0:5080 \
  Jwt__Secret="<32 octets ou plus>" dotnet run --project src/RestaurantPos.Api
```

PIN de démo (Development seulement) : `1234` manager, `2468` serveur, `5678` cuisine, `9999` admin.

## Règles d'or

1. **Argent en centimes entiers** (`Money`), jamais `float`/`double` ; arrondi identique .NET et Swift.
2. **NF525 en ajout seul** : reçus, clôtures, JET, archives jamais modifiés ni supprimés ; une annulation est un nouveau reçu négatif (`VoidedReceiptId`). Ne jamais changer l'ordre ou le format des champs signés.
3. **Parité .NET/Swift** : toute règle, erreur, arrondi ou schéma .NET se reporte dans `ios/.../Local/` par une **nouvelle** migration (jamais modifier une migration publiée). Fixtures `*_reference.json` générées par le .NET (`WRITE_*_FIXTURE=1`), jamais à la main.
4. **`ApplySchema`** : toute nouvelle colonne ou table serveur ajoute son SQL idempotent dans `Program.cs`.
5. **`Idempotency-Key`** sur toute mutation à dédoublonner (`IdempotencyFilter<T>`, après le filtre d'appareil).
6. **Appareil appairé** (`X-Device-Token`) pour écrire un reçu ; le serveur prend le terminal de l'appareil, jamais du corps.
7. Noms d'événements SignalR = contrat des deux clients : ne pas renommer.
8. Textes en FR, EN et AR ; une fonction existe sur le web **et** l'iPad.

## Où lire quoi

| Zone | Fichier |
|---|---|
| Backend, schéma, temps réel, impression, sauvegarde, auth, contrat, idempotence, appairage | `docs/architecture-backend.md` |
| Fiscal (formules, chaînes) | `docs/fiscal.md` |
| Parité .NET/Swift par domaine | `docs/parite-dotnet-swift.md` |
| iPad : architecture, tests, simulateur, arguments `-UITest*` | `docs/ios.md` |
| Mode autonome, migrations V1–V22, sous-projets | `docs/historique-migrations.md` |
| Caisse, alertes / impression / stock / i18n / TPE | `docs/caisse-alertes.md`, `impression.md`, `stock.md`, `i18n.md`, `tpe.md` |
| Installation et déploiement | `docs/installation.md` |
| Leçons vérifiées | `docs/lessons.md` |
| Travail des agents (issues, worktrees, parallélisme, 2 essais) | `docs/agents-workflow.md` |
| Specs | `specs/NNN-*/` (spec-kit `.specify/`, skills dans `.agents/skills/`), `docs/superpowers/specs/` |

## Mémoire

Une leçon n'est ajoutée à `docs/lessons.md` que si elle est vérifiée par un test ou un commit ; revue mensuelle.

## Git et PR

- Vérifier une fois `which gh` (et le connecteur GitHub) avant d'ouvrir une PR ; sinon pousser et donner titre, description et URL de comparaison. Ne pas réessayer en boucle.
- Committer sur la branche que l'utilisateur nomme ; « commit sur main » = pas de nouvelle branche. Après fusion dans main, demander s'il faut supprimer les branches fusionnées.
- iPad : garder le design existant lors d'une fusion, demander avant de choisir entre deux versions de l'app. Appairage = build signé (jamais `CODE_SIGNING_ALLOWED=NO`).

## Exécution d'un plan

- Après chaque tâche, mettre à jour `docs/plans/<plan>-progress.md` : statut, nombres de tests (.NET / PosKit / web), constats de revue ouverts. Plans terminés : `docs/plans/archive/`.
- Suite complète avant de marquer une tâche faite. Vérifier soi-même : échappement XSS du web, jetons sur les hubs SignalR, durée de vie du `DbContext`, clés i18n cohérentes (FR/EN/AR, chiffres arabes).
