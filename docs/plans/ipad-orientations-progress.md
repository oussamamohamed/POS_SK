# Avancement : paysage / portrait iPad (client web)

Plan : `docs/superpowers/plans/2026-12-02-ipad-orientations.md`. Branche : `feat/orientations-ipad`.

| Tâche | État | Commits | Tests |
|---|---|---|---|
| 0 Branche et correctifs | faite | `3a53dee`, `00d5bb5` | |
| 1 Points de rupture | faite, relue | `a904529` | orientation 14/14 ; web 269 réussis, 1 instable (insights, Chromium, 3/3 en relance) |
| 2 Barre et tiroir | faite, relue (1 tour de correction) | `fa69806`, `89fbf4d` | orientation + i18n 48/48 |
| 3 Fermeture, rotation | faite, relue (1 tour de correction) | `0295040`, `e62c41a` | orientation + i18n 66/66 |
| 4 Non-régression | faite, relue | `f9aa0c8` | web 314/314 ; .NET 85 + 530 + 555, 0 échec ; PosKit non lancé (aucun code Swift touché) |
| Relecture finale | faite, 2 constats corrigés | `fix(web): le tiroir se ferme quand le ticket est soldé` | web 322/322 ; .NET 85 + 530 + 555, 0 échec ; PosKit non lancé (aucun code Swift touché) |

Vérification du 04/12 sur `8b7fb99` (binaires déjà compilés, cache NuGet externe non monté) : web 321/322 ; .NET 85 + 530 + 555, 0 échec. L'échec (`insights.spec.ts`, Chromium, seuil de tendance 20 attendu, 15 reçu) se reproduit 3/3 avec le `wwwroot` de la base `5340d2a` : antérieur à la branche.

## Constats de la relecture finale (corrigés)

- Tiroir resté ouvert et vide après une vente au comptoir ou une mise en attente ; même cas après une facturation chambre et l'annulation de la dernière ligne enregistrée. Il se ferme désormais (4 tests, rouges avant correction).
- Test « 20 lignes » : assertions ajoutées sur le nombre de lignes et le défilement de `.cart-items-list` (20 articles ; moins de lignes, une par produit sans options).

## Constats ouverts (mineurs)

- « Vider le panier » ou « − » sur le dernier brouillon : le tiroir reste ouvert et vide (saisie locale, laissé tel quel). Idem si la commande est vidée depuis un autre poste.

- Fenêtre étroite et basse (899×600, 800×500) : « Encaisser » hors écran dans le tiroir.
- Tiroir `aria-modal` sans confinement du focus.
- Paiement depuis le tiroir : le focus revient sur le bouton du ticket sous l'écran de rendu monnaie (au clavier, Entrée pourrait rouvrir le tiroir).
- Poignée du tiroir : `pointerup` accepté sans `pointerdown` sur elle (souris).
- En portrait, les toasts (en haut) masquent visuellement la navigation et le haut des fenêtres pendant 3,2 s.
- Paramétrage : `tabPrinters` déborde de 27 px à 1366 (préexistant), `tabLayout` de 25 px à 744 ; défilement possible.
- Tests : attentes fixes de 1 s  ; test « panier vide » accepte tout toast.

## Reste à l'utilisateur

Contrôle sur iPad réel (barres de Safari, glissement au doigt).
