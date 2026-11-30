#!/bin/bash
# Bloc D : boutique WordPress + WooCommerce en HTTPS sur le CT 130, base sur le master (CT 131), répliquée sur le slave (CT 132).
# - Le mot de passe de la base est généré au hasard, transmis par l'entrée standard (jamais affiché ni dans une ligne de commande),
#   et n'existe que dans wp-config.php (lisible par root et www-data seulement).
# - Le mot de passe de l'administrateur WordPress est généré au hasard et jeté : l'utilisateur choisit le sien ensuite avec
#   pct exec 130 -- /usr/local/bin/wp --allow-root --path=/var/www/boutique user update admin --prompt=user_pass
set -o pipefail
WP="pct exec 130 -- /usr/local/bin/wp --allow-root --path=/var/www/boutique"
ERR=0
ok(){ echo "  ✅ $1"; }
ko(){ echo "  ❌ ÉCHEC : $1"; ERR=$((ERR+1)); }
etape(){ echo; echo "▶ [$(date +%T)] $1"; }
fin(){ echo; echo "┌─ RÉSULTAT ─"; echo "│ $ERR problème(s)"; for l in "$@"; do echo "│ $l"; done; echo "└─ [$(date +%T)] fin"; }

etape "Extensions PHP pour WordPress et WooCommerce (CT 130)"
pct exec 130 -- env DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends \
  php8.4-curl php8.4-mbstring php8.4-xml php8.4-zip php8.4-intl php8.4-gd >/tmp/blocD-apt.log 2>&1 \
  && ok "6 extensions installées" || { ko "apt (voir /tmp/blocD-apt.log)"; fin; exit 1; }
pct exec 130 -- sh -c 'printf "%s\n" "; NexiCloud : réglages pour WooCommerce" "memory_limit = 256M" "upload_max_filesize = 16M" "post_max_size = 16M" "expose_php = Off" > /etc/php/8.4/fpm/conf.d/99-nexicloud.ini && systemctl restart php8.4-fpm' \
  && ok "PHP-FPM : 256 Mo, envoi de 16 Mo, version cachée" || ko "réglages PHP"

etape "wp-cli (outil en ligne de commande de WordPress)"
pct exec 130 -- sh -c 'cd /tmp && curl -sfLO https://raw.githubusercontent.com/wp-cli/builds/gh-pages/phar/wp-cli.phar && curl -sfL https://raw.githubusercontent.com/wp-cli/builds/gh-pages/phar/wp-cli.phar.sha512 -o wp.sha512 && echo "$(cat wp.sha512)  wp-cli.phar" | sha512sum -c --quiet && install -m 755 wp-cli.phar /usr/local/bin/wp && rm -f wp-cli.phar wp.sha512' \
  && ok "wp-cli installé (empreinte SHA-512 vérifiée) : $(pct exec 130 -- /usr/local/bin/wp --allow-root --version)" || { ko "wp-cli"; fin; exit 1; }

etape "Compte MariaDB « wordpress » sur le master (limité à la base boutique et à l'IP du CT 130)"
DBPASS=$(openssl rand -base64 30 | tr -d '/+=\n' | cut -c1-32)
printf "CREATE USER IF NOT EXISTS 'wordpress'@'192.168.1.30' IDENTIFIED BY '%s';\nALTER USER 'wordpress'@'192.168.1.30' IDENTIFIED BY '%s';\nGRANT ALL PRIVILEGES ON boutique.* TO 'wordpress'@'192.168.1.30';\n" "$DBPASS" "$DBPASS" \
  | pct exec 131 -- mariadb && ok "compte créé" || ko "compte MariaDB"

etape "Téléchargement de WordPress (français) et configuration"
pct exec 130 -- mkdir -p /var/www/boutique
$WP core download --locale=fr_FR >/dev/null 2>&1 || $WP core is-installed >/dev/null 2>&1; \
  pct exec 130 -- test -f /var/www/boutique/wp-load.php && ok "WordPress téléchargé : $($WP core version)" || ko "téléchargement"
pct exec 130 -- rm -f /var/www/boutique/wp-config.php
printf '%s' "$DBPASS" | $WP config create --dbname=boutique --dbuser=wordpress --dbhost=192.168.1.31 --dbcharset=utf8mb4 --locale=fr_FR --prompt=dbpass >/dev/null 2>&1 \
  && ok "wp-config.php créé (mot de passe transmis par l'entrée standard)" || ko "wp-config"
unset DBPASS
for c in "FORCE_SSL_ADMIN true" "DISALLOW_FILE_EDIT true" "DISABLE_WP_CRON true" "WP_ENVIRONMENT_TYPE staging"; do
  set -- $c; [ "$2" = true ] && $WP config set "$1" true --raw >/dev/null || $WP config set "$1" "$2" >/dev/null
done && ok "administration forcée en HTTPS, éditeur de fichiers désactivé, tâches planifiées par cron"

etape "Installation de WordPress"
$WP core install --url=https://boutique.nexicloud.sio --title="Boutique NexiCloud (démo)" --admin_user=admin \
  --admin_email=admin@nexicloud.sio --skip-email >/dev/null 2>&1 && ok "installé (mot de passe admin aléatoire, non affiché)" || ko "installation"
$WP option update timezone_string Europe/Paris >/dev/null && $WP rewrite structure '/%postname%/' >/dev/null && ok "fuseau Europe/Paris, permaliens propres"

etape "WooCommerce"
$WP plugin install woocommerce --activate >/tmp/blocD-wc.log 2>&1 && ok "WooCommerce $($WP plugin get woocommerce --field=version) activé" || ko "WooCommerce (voir /tmp/blocD-wc.log)"
for o in "woocommerce_currency EUR" "woocommerce_default_country FR" "woocommerce_store_city Lille" "woocommerce_calc_taxes yes" "woocommerce_coming_soon no" "woocommerce_onboarding_opt_in no" "woocommerce_allow_tracking no"; do
  set -- $o; $WP option update "$1" "$2" >/dev/null 2>&1
done; ok "boutique en euros, France, suivi WooCommerce désactivé (RGPD)"

etape "Données de démonstration (fictives)"
CAT=$($WP wc product_cat create --name="Coques de smartphone" --user=admin --porcelain 2>/dev/null)
n=0
while IFS='|' read -r nom prix; do
  $WP wc product create --name="$nom" --regular_price="$prix" --status=publish --categories="[{\"id\":${CAT:-0}}]" \
    --manage_stock=true --stock_quantity=50 --user=admin --porcelain >/dev/null 2>&1 && n=$((n+1))
done <<'EOF'
Coque silicone transparente|9.90
Coque cuir noir|19.90
Coque antichoc renforcée|14.90
Verre trempé (lot de 2)|7.90
Coque personnalisable|24.90
EOF
[ "$n" = 5 ] && ok "5 produits créés" || ko "produits ($n sur 5)"
CUST=$($WP wc customer create --email=client.test@example.org --first_name=Client --last_name=Test --username=client-test \
  --billing='{"first_name":"Client","last_name":"Test","address_1":"1 rue de l exemple","city":"Lille","postcode":"59000","country":"FR","email":"client.test@example.org"}' \
  --user=admin --porcelain 2>/dev/null)
P1=$($WP wc product list --user=admin --field=id --per_page=1 2>/dev/null | head -1)
$WP wc shop_order create --customer_id="$CUST" --status=processing --line_items="[{\"product_id\":$P1,\"quantity\":2}]" \
  --billing='{"first_name":"Client","last_name":"Test","address_1":"1 rue de l exemple","city":"Lille","postcode":"59000","country":"FR","email":"client.test@example.org"}' \
  --user=admin --porcelain >/dev/null 2>&1 && ok "1 client fictif et 1 commande (données personnelles de test, domaine example.org)" || ko "client ou commande"

etape "Droits des fichiers"
pct exec 130 -- sh -c 'cd /var/www/boutique && mkdir -p wp-content/uploads && chown -R root:www-data . && find . -type d -exec chmod 750 {} + && find . -type f -exec chmod 640 {} + && chown -R www-data:www-data wp-content/uploads && chmod 640 wp-config.php' \
  && ok "code en lecture seule pour www-data, seul wp-content/uploads est modifiable"
echo '*/5 * * * * www-data /usr/local/bin/wp --path=/var/www/boutique cron event run --due-now >/dev/null 2>&1' | pct exec 130 -- sh -c 'cat > /etc/cron.d/wp-cron && chmod 644 /etc/cron.d/wp-cron' && ok "tâches WordPress toutes les 5 min (/etc/cron.d/wp-cron)"

etape "HTTPS : certificat auto-signé et site nginx"
pct exec 130 -- sh -c 'mkdir -p /etc/ssl/nexicloud && chmod 700 /etc/ssl/nexicloud && cd /etc/ssl/nexicloud && [ -f boutique.key ] || openssl req -x509 -newkey rsa:2048 -nodes -days 825 -keyout boutique.key -out boutique.crt -subj "/O=NexiCloud (PoC)/CN=boutique.nexicloud.sio" -addext "subjectAltName=DNS:boutique.nexicloud.sio,IP:192.168.1.30" 2>/dev/null; chmod 600 boutique.key' \
  && ok "certificat valable 825 jours : $(pct exec 130 -- openssl x509 -in /etc/ssl/nexicloud/boutique.crt -noout -subject | sed 's/.*CN *= *//')"
pct exec 130 -- sh -c 'cat > /etc/nginx/sites-available/boutique' <<'EOF'
# Boutique NexiCloud : HTTP redirigé vers HTTPS (bloc D)
server {
    listen 80 default_server;
    server_name _;
    return 301 https://boutique.nexicloud.sio$request_uri;
}
server {
    listen 443 ssl default_server;
    http2 on;
    server_name boutique.nexicloud.sio;
    ssl_certificate     /etc/ssl/nexicloud/boutique.crt;
    ssl_certificate_key /etc/ssl/nexicloud/boutique.key;
    ssl_protocols TLSv1.2 TLSv1.3;
    # En production (certificat Let's Encrypt) : ajouter Strict-Transport-Security
    add_header X-Content-Type-Options nosniff always;
    add_header X-Frame-Options SAMEORIGIN always;
    add_header Referrer-Policy strict-origin-when-cross-origin always;
    root /var/www/boutique;
    index index.php;
    client_max_body_size 16m;
    location / { try_files $uri $uri/ /index.php?$args; }
    location = /xmlrpc.php { deny all; }                      # vieille interface souvent attaquée
    location ~ /\.            { deny all; }                    # fichiers cachés (.htaccess, .git)
    location ~* /uploads/.*\.php$ { deny all; }                # aucun PHP exécuté depuis les envois
    location ~ \.php$ {
        include snippets/fastcgi-php.conf;
        fastcgi_pass unix:/run/php/php8.4-fpm.sock;
    }
}
EOF
pct exec 130 -- sh -c 'cp -n /etc/nginx/sites-available/default /root/nginx-default.avant-boutique; ln -sf /etc/nginx/sites-available/boutique /etc/nginx/sites-enabled/boutique && rm -f /etc/nginx/sites-enabled/default && nginx -t 2>&1 | tail -1 && systemctl reload nginx' \
  && ok "site nginx « boutique » actif (ancien site par défaut désactivé, copie : /root/nginx-default.avant-boutique)" || ko "nginx"

etape "Vérifications"
R="--resolve boutique.nexicloud.sio:443:192.168.1.30"
c=$(curl -s -o /dev/null -w '%{http_code} %{redirect_url}' http://192.168.1.30/); [[ $c == 301\ https://boutique.nexicloud.sio/* ]] && ok "HTTP → $c" || ko "redirection HTTP ($c)"
t=$(curl -sk $R https://boutique.nexicloud.sio/ | grep -o '<title>[^<]*' | head -1 | sed 's/<title>//'); [ -n "$t" ] && ok "HTTPS 200, titre : $t" || ko "page d'accueil HTTPS"
s=$(curl -skL $R -o /dev/null -w '%{http_code}' "https://boutique.nexicloud.sio/?post_type=product"); [ "$s" = 200 ] && ok "page des produits : $s" || ko "produits ($s)"
x=$(curl -sk $R -o /dev/null -w '%{http_code}' https://boutique.nexicloud.sio/xmlrpc.php); [ "$x" = 403 ] && ok "xmlrpc.php bloqué ($x)" || ko "xmlrpc ($x)"
m=$(pct exec 131 -- mariadb -N -e "select count(*) from information_schema.tables where table_schema='boutique'")
s2=$(pct exec 132 -- mariadb -N -e "select count(*) from information_schema.tables where table_schema='boutique'")
[ "$m" = "$s2" ] && [ "$m" -gt 0 ] && ok "tables : $m sur le master, $s2 sur le slave (réplication)" || ko "réplication ($m / $s2)"
rs=$(pct exec 132 -- mariadb -e "show slave status\G" | grep -E "Running:|Behind" | awk '{print $2}' | tr '\n' ' ')
[[ $rs == "Yes Yes 0 " ]] && ok "slave : IO Yes, SQL Yes, retard 0 s" || ko "état du slave : $rs"
fin "boutique : https://boutique.nexicloud.sio (CT 130)" "admin : choisir le mot de passe avec : pct exec 130 -- /usr/local/bin/wp --allow-root --path=/var/www/boutique user update admin --prompt=user_pass"
