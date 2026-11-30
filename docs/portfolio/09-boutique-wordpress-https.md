# Boutique WordPress + WooCommerce en HTTPS sur une pile LEMP

*Portfolio BTS SIO SISR : projet Fil Rouge NexiCloud (PoC Proxmox), novembre 2026.*

## Contexte
Le cœur de métier de NexiCloud est l'hébergement de micro-boutiques WooCommerce. Le PoC devait montrer une vraie boutique sur la nouvelle architecture : serveur web séparé de la base, base répliquée, échanges chiffrés.

## Mise en œuvre
- CT 130 `boutique-web` : nginx et PHP-FPM 8.4. Extensions nécessaires (curl, mbstring, xml, zip, intl, gd), `memory_limit` à 256 Mo, version de PHP cachée.
- `wp-cli` installé après vérification de son empreinte SHA-512, puis WordPress 7.1.5 (français) et WooCommerce 11.3.1, tout en ligne de commande (script `bloc-D-boutique.sh`, rejouable).
- Base sur le master (CT 131) avec un compte `wordpress` limité à la base `boutique` et à l'IP du CT 130. Son mot de passe est tiré au hasard, transmis par l'entrée standard (jamais affiché, jamais dans une ligne de commande) et n'existe que dans `wp-config.php` (droits 640).
- Données de démonstration **fictives** : 5 produits, 1 client et 1 commande sur le domaine réservé `example.org`.

## Sécurité
- HTTP redirigé vers HTTPS (301), certificat auto-signé avec l'IP et le nom dans le champ `subjectAltName`, TLS 1.2 et 1.3 seulement.
- En-têtes `X-Content-Type-Options`, `X-Frame-Options`, `Referrer-Policy`.
- `xmlrpc.php` refusé (403), aucun PHP exécuté depuis `uploads`, fichiers cachés refusés.
- Code en lecture seule pour `www-data` (seul `wp-content/uploads` est modifiable), éditeur de fichiers de WordPress désactivé, administration forcée en HTTPS.
- Tâches WordPress lancées par `cron` toutes les 5 minutes plutôt qu'à chaque visite.
- RGPD : suivi WooCommerce désactivé.

## Vérifications
HTTP → 301 → HTTPS 200, page des produits 200, `xmlrpc.php` 403, 48 tables sur le master et 48 sur le slave, réplication à 0 s de retard. Depuis le réseau d'administration : `https://boutique.nexicloud.sio` par la redirection de port 443 du nœud.

## Incident
Premier lancement : `wp` introuvable alors qu'il était installé. Le `PATH` transmis par `pct exec` ne contient pas `/usr/local/bin`. Solution : chemin complet (`/usr/local/bin/wp`).

## Ce que j'en retiens
- Un secret ne doit apparaître ni à l'écran, ni dans l'historique, ni dans la liste des processus : l'entrée standard est la bonne voie.
- Un script rejouable (idempotent) permet de corriger une erreur et de relancer sans tout casser.
- En production : certificat Let's Encrypt et en-tête HSTS.
