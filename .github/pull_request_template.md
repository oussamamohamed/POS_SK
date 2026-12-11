## Quoi et pourquoi

<!-- Une phrase : ce que change la PR et pour quel besoin. Lien vers l'issue ou la spec. -->

## Zone

<!-- Une seule zone par PR (voir docs/agents-workflow.md) : fiscal, argent, Local/, impression, schéma, sécurité, web (app.js), iPad, docs, CI. -->

## Checklist

- [ ] Parité .NET/Swift reportée (`docs/parite-dotnet-swift.md`), ou sans objet
- [ ] Fixtures `*_reference.json` régénérées par le .NET (`WRITE_*_FIXTURE=1`) si la logique couverte a changé, ou sans objet
- [ ] Migration `Local/` **ajoutée** (nouvelle version), aucune migration publiée modifiée, ou sans objet
- [ ] Colonne ou table nouvelle côté serveur : `ApplySchema` ajouté dans `Program.cs`, ou sans objet
- [ ] Textes i18n en FR, EN et AR (web `i18n/*.json`, serveur `.resx`, iOS `Localizable.xcstrings`), ou sans objet
- [ ] Tests lancés : `dotnet test RestaurantPos.slnx`, `ios/scripts/test.sh unit`, Playwright si le web change

## Tests

<!-- Nombres de tests .NET / PosKit / web, et ce qui n'a pas été vérifié. -->
