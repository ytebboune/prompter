# Prompteur Cam

Application iPhone pour filmer face caméra avec un prompteur, et avec les réglages d’une caméra cinéma : obturation, ISO, balance des blancs, mise au point, cadence, couleur, HEVC, H.264 ou ProRes.

Le texte défile sur l’écran. Il n’est pas incrusté dans la vidéo.

## Installer depuis Windows, sans Mac

L’iPhone n’accepte qu’une application compilée par les outils d’Apple. Ce PC ne peut pas la compiler. GitHub prête un Mac quelques minutes, gratuitement si le dépôt est public. Windows se charge ensuite de la signature et de l’installation.

1. Créer un compte GitHub, puis un dépôt **public** vide.
2. Envoyer ce dossier sur ce dépôt (la branche `main`).
3. Ouvrir l’onglet Actions, lancer « Compiler pour iPhone », attendre la fin.
4. Télécharger l’artefact `PrompteurCam-iphone`. Dedans : `PrompteurCam-non-signe.ipa`.
5. Sur le PC, installer [iTunes depuis apple.com](https://www.apple.com/itunes/) (le Microsoft Store ne fournit pas le pilote qu’il faut) et [Sideloadly](https://sideloadly.io/).
6. Brancher l’iPhone, choisir « Faire confiance » à cet ordinateur.
7. Sur l’iPhone, activer le mode développeur : Réglages → Confidentialité et sécurité → Mode développeur, puis redémarrer.
8. Dans Sideloadly, choisir l’iPhone, déposer le fichier `.ipa`, et entrer l’identifiant Apple. Avec la double authentification, utiliser un mot de passe pour app créé sur [appleid.apple.com](https://appleid.apple.com), pas le mot de passe du compte.
9. Si l’identifiant d’app est déjà pris, le changer dans Sideloadly, par exemple `fr.prenom.prompteurcam`.
10. Start. Puis sur l’iPhone : Réglages → Général → VPN et gestion de l’appareil → faire confiance.

Un identifiant Apple gratuit signe l’app pour **7 jours** et pour **3 apps** au maximum. Avant l’échéance, rebrancher l’iPhone et relancer Sideloadly. Rien de tout ça n’envoie les vidéos : seule l’installation parle aux serveurs d’Apple.

## Installer avec un Mac

1. Ouvrir `PrompteurCam.xcodeproj` dans Xcode.
2. Brancher l’iPhone et le choisir comme destination.
3. Dans Signing & Capabilities, choisir une Team (un compte Apple gratuit suffit).
4. Si l’identifiant est pris, le changer, par exemple `fr.prenom.prompteurcam`.
5. Lancer. Sur l’iPhone, faire confiance au certificat comme ci-dessus.

## À savoir

- ProRes et Apple Log n’existent pas sur tous les iPhone, et souvent pas sur la caméra avant. L’app ne les propose que si l’appareil les a.
- La première ouverture mesure la lumière puis verrouille l’exposition et la balance, pour que l’image arrête de pomper. Le bouton Verrouiller refait cette mesure.
- Les prises sont dans Fichiers → Prompteur Cam → Prises, et peuvent être copiées dans Photos.
- Rien n’est envoyé sur Internet.
