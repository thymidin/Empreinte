# Empreinte

Déverrouille un Hackintosh (Intel/AMD, macOS 15 ou plus récent) avec un lecteur d'empreintes USB.

- Écran verrouillé
- Fenêtres de mot de passe de macOS : réglages, installations, mots de passe des navigateurs
- `sudo` dans le Terminal, avec une fenêtre qui attend le doigt

Fait pour les lecteurs Blestech/Betterlife `347d:0304`. Les autres lecteurs reconnus par libfprint devraient fonctionner, mais n'ont pas été testés.

## Installer

Il faut les outils de développement d'Apple (`xcode-select --install`).

```bash
bash installer.sh
```

## Sécurité

- Le mot de passe du Mac est gardé dans le trousseau. L'app le lit une fois à son ouverture et le garde en mémoire tant qu'elle est ouverte. Il est tapé seulement dans l'écran verrouillé, ou dans une fenêtre qui appartient à macOS lui-même.
- Les empreintes restent sur le Mac, sous forme de points caractéristiques et non d'images.
- Le mot de passe est redemandé après un redémarrage, après 5 doigts refusés, et s'il n'a pas été tapé depuis 48 heures.
- `sudo` n'utilise que des copies appartenant à root.

Un lecteur USB de ce type n'a pas la protection matérielle de Touch ID : c'est un confort, pas une sécurité de plus.

## Origine

Empreinte reprend une partie de [Hackintosh-Windows-Hello-Support](https://github.com/SukrutMannari/Hackintosh-Windows-Hello-Support) et de [Glance](https://github.com/jonnyoo/glance). Voir [LICENSE](LICENSE) et [THIRD-PARTY.md](THIRD-PARTY.md). Développé avec l'aide de Claude.
