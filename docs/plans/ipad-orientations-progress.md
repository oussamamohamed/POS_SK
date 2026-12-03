# Avancement : paysage / portrait iPad (client web)

Plan : `docs/superpowers/plans/2026-12-02-ipad-orientations.md`. Branche : `feat/orientations-ipad`.

| Tâche | État | Commits | Tests |
|---|---|---|---|
| 0 Branche et correctifs | faite | `3a53dee`, `00d5bb5` | |
| 1 Points de rupture | faite, relue | `a904529` | orientation 14/14 ; web 269 réussis, 1 instable (insights, Chromium, 3/3 en relance) |
| 2 Barre et tiroir | faite, relue (1 tour de correction) | `fa69806`, `89fbf4d` | orientation + i18n 48/48 |
| 3 Fermeture, rotation | faite, relue (1 tour de correction) | `0295040`, `e62c41a` | orientation + i18n 66/66 |
| 4 Non-régression | faite, relue | `f9aa0c8` | web 314/314 ; .NET 85 + 530 + 555, 0 échec ; PosKit non lancé (aucun code Swift touché) |
| Relecture finale | à faire | | |

## Constats ouverts (mineurs)

- Fenêtre étroite et basse (899×600, 800×500) : « Encaisser » hors écran dans le tiroir.
- Tiroir `aria-modal` sans confinement du focus.
- Poignée du tiroir : `pointerup` accepté sans `pointerdown` sur elle (souris).
- En portrait, les toasts (en haut) masquent visuellement la navigation et le haut des fenêtres pendant 3,2 s.
- Paramétrage : `tabPrinters` déborde de 27 px à 1366 (préexistant), `tabLayout` de 25 px à 744 ; défilement possible.
- Tests : attentes fixes de 1 s ; test « 20 lignes » sans assertion de défilement ; test « panier vide » accepte tout toast.

## Reste à l'utilisateur

Contrôle sur iPad réel (barres de Safari, glissement au doigt).
