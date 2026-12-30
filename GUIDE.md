# Nuit Mafia : guide

## A. Fabriquer l'APK (Android), sans installer d'outils
Un ordinateur est plus confortable pour cette étape.
1. Créez un compte sur github.com, puis un dépôt (« New repository »).
2. Ajoutez les fichiers en gardant exactement les dossiers : pubspec.yaml, lib/main.dart, lib/game.dart, assets/index.html, .github/workflows/apk.yml.
   Astuce : « Add file > Create new file », tapez le chemin complet (ex. lib/main.dart) et collez le contenu.
3. Onglet « Actions » > « APK » : attendez la coche verte (lancez « Run workflow » si besoin).
4. Ouvrez l'exécution et téléchargez « nuit-mafia-apk » (un fichier zip contenant l'APK).

## B. Installer sur le téléphone hôte
1. Ouvrez le zip, touchez app-release.apk.
2. Autorisez l'installation depuis cette source si Android le demande.

## C. Lancer une partie (4 joueurs minimum, vous compris)
1. Mettez tous les téléphones sur le même Wi-Fi, ou activez votre partage de connexion et faites-les s'y connecter.
2. Ouvrez Nuit Mafia. Si vous venez d'activer le réseau, touchez « Actualiser l'adresse ».
3. Les autres scannent le QR code, entrent leur prénom et touchent « Rejoindre ».
4. Vous : « Jouer sur ce téléphone », entrez votre prénom, puis revenez avec la flèche.
5. Touchez « Distribuer les rôles », puis retournez sur « Jouer sur ce téléphone » pour voir votre rôle.

## D. Déroulement
- Nuit : la mafia choisit une victime, le médecin protège quelqu'un (lui-même possible).
- Jour : discussion, puis chacun vote. En cas d'égalité, personne n'est éliminé.
- La phase change quand tous les choix sont faits. Si quelqu'un est bloqué : « Forcer la suite ».
- Civils gagnants s'il n'y a plus de mafia ; mafia gagnante si elle est aussi nombreuse que les autres.
- Mafia : 1 joueur jusqu'à 7, 2 à partir de 8. Un seul médecin.

## E. En cas de problème
- La page ne s'ouvre pas : même réseau ? essayez « Essayer une autre adresse » ; désactivez VPN et données mobiles sur les invités.
- Le navigateur prévient « non sécurisé » : la connexion est en HTTP local ; continuez.
- Gardez l'application hôte ouverte à l'écran.

## F. iPhone comme hôte
Il faut un Mac avec Flutter et Xcode :
1. Dans le dossier : flutter create --platforms=ios --project-name nuit_mafia .
2. Dans ios/Runner/Info.plist, ajoutez NSLocalNetworkUsageDescription (texte explicatif) et NSAppTransportSecurity > NSAllowsLocalNetworking = true.
3. Branchez l'iPhone, puis : flutter run --release
Les invités sur iPhone, eux, n'ont rien à installer.
