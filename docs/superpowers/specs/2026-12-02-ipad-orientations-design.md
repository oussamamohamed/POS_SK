# Client web : paysage et portrait sur iPad (conception)

Statut : en attente d'approbation. Aperçu : https://claude.ai/artifact/EfLNEApE8xpcQfpriijZQE

## Intention

Le client web (`wwwroot/`) doit être utilisable sur iPad dans les deux orientations. Constat : sous 1100 px de large la page passe en colonne et le panneau du panier déborde de l'écran, ce qui coupe « Encaisser » (la 2ᵉ rangée de boutons). Un correctif `100dvh` règle le cas de Safari avec ses barres, pas la disposition étroite.

## Objectifs

- Paysage : inchangé (menu, panier, catalogue côte à côte).
- Portrait : menu en barre du haut, catalogue pleine largeur sur 3 colonnes, panier en tiroir.
- « Encaisser » et le total toujours visibles sans ouvrir le tiroir.
- Aucun contenu coupé, sur 4 tailles d'iPad dans les deux orientations.

## Hors périmètre

- Téléphone (iPhone) : pas de refonte.
- Les 8 autres vues (salle, cuisine, réservations, encaissements, etc.) : leurs règles ≤ 900 px restent. On vérifie seulement que rien n'est coupé.
- Application iPad native : non concernée.

## Contraintes

- Le panier n'existe qu'une fois dans le DOM (`.pos-cart-panel`, dans `#posView`). Les ids existants (`btnPayModal`, `btnSendKitchen`, `summaryTtc`…) et les tests Playwright en paysage ne doivent pas changer.
- Le portrait est choisi par `orientation: portrait`, pas par la largeur : un iPad 10,2" en paysage (1080 px) garde la disposition large. Sous 900 px de large, la disposition portrait s'applique aussi (fenêtre étroite).
- FR / EN / AR (RTL) : le tiroir et la barre doivent suivre `dir`.

## Approches

- A. Réparer la disposition « colonne » actuelle. Plus rapide, mais le portrait reste un paysage serré.
- B. Disposition propre au portrait, panier en tiroir. **Choisie par l'utilisateur.**

## Conception (B)

Portrait (`orientation: portrait` ou largeur < 900 px) :
- `.app-shell` en colonne, `.side` en barre horizontale défilante.
- `.pos-layout` : le catalogue occupe toute la largeur, `--grid-cols` = 3.
- Barre fixe en bas : nombre d'articles, total TTC, bouton « Encaisser ». Un appui sur le nombre d'articles ouvre le tiroir. « Encaisser » ouvre directement la fenêtre de paiement existante.
- `.pos-cart-panel` devient un tiroir `position: fixed` en bas (hauteur ≈ 68 % de l'écran), avec un voile. Fermeture : voile, glissement vers le bas, touche Échap. Les 6 boutons et « Encaisser » y restent.
- `data-hand` (gaucher / droitier) sans effet en portrait.

Paysage : aucune règle ne change, hors correctif `dvh` déjà fait. Exception décidée à la tâche 4 : sous 1340 px de large, la vue Paramétrage s'empile sur une colonne (elle débordait de 146 à 260 px, masqués par `body`).

## Reste au constructeur

- Mécanique du tiroir : état JS (`state.cartDrawerOpen`) ou classe CSS seule ; animation ; gestion du geste.
- Mise à jour du total et du nombre d'articles dans la barre (même point que `summaryTtc`).
- Accessibilité : `role="dialog"`, focus, Échap, libellés.
- Hauteur du tiroir quand le clavier ou la table est affichée.

## Vérification

- Nouveau projet Playwright « iPad Pro 11 portrait » (834×1194) et spec `orientation.spec.ts`.
- Tailles : mini 744×1133, 10,9" 820×1180, 11" 834×1194, 13" 1032×1376, et paysage 1080×810, 1194×834.
- Contrôles : en portrait, barre visible et « Encaisser » dans l'écran ; tiroir ouvert, les 6 boutons dans l'écran ; en paysage, pas de barre, panier et « Encaisser » visibles ; aucun produit en double dans la grille.
- Suite Playwright complète en paysage inchangée.

## Risques

- Les tests existants ciblent `#btnPayModal` en paysage : ils ne doivent pas être touchés.
- La cause exacte du débordement en colonne (`.main-col` plus haut que son conteneur) est inconnue : à confirmer, car le tiroir sort le panier du flux.
