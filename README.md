# MindFlow Studio

Application macOS de cartes mentales (AppKit + WKWebView, Mac mini 2014 / macOS ≤ 12 compatible), par Lahbib.AI.

- Schéma (étoile, arbre, organigramme), Suivi / Roadmap (Tableau, Kanban, Chronologie), import GitHub, mise à jour automatique.
- Build : `./build.sh` (cross-compilation depuis Linux, produit `out/MindFlow_Studio.dmg`).
- Mise à jour automatique : publier une release avec un tag `vX.Y.Z` et le fichier `.dmg` en pièce jointe ; l'app interroge `Lahbib-colab/MindFlowStudio`.
