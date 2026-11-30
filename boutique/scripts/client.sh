#!/bin/bash
# client.sh : cycle de vie d'une boutique cliente NexiCloud (hébergement mutualisé sur le CT 130).
#
#   nouveau-client                           assistant : pose les questions, récapitule, crée tout
#   lister-clients                           liste des boutiques
#   supprimer-client <identifiant>           fin de contrat (archive puis supprime)
#   (équivalents : client.sh ajouter [<identifiant> <email> ["Titre"]] | lister | supprimer <identifiant>)
#
# Un client = UN identifiant et UN mot de passe, valables pour :
#   - sa boutique WordPress  https://<id>.nexicloud.sio/wp-admin/  (rôle « Gestionnaire de boutique »)
#   - sa base de données     https://<id>.nexicloud.sio/base/      (Adminer, compte MariaDB limité à sa base)
#   - ses fichiers           SFTP 192.168.56.10 port 2222          (enfermé dans son dossier, pas de shell)
#
# Ce qui est créé : DNS (CT 103) ; base cli_<id> + deux comptes MariaDB (CT 131, répliqués sur le 132) :
# celui de WordPress (mot de passe aléatoire, seulement dans wp-config.php) et celui du client ; sur le CT 130 :
# utilisateur Linux <id> (groupe clients-sftp), pool PHP-FPM à son nom, WordPress + WooCommerce, Adminer,
# certificat, site nginx, cron. Le mot de passe du client est tapé caché, jamais affiché ni écrit dans un fichier.
#
# Prérequis posés une fois le 28/11 : groupe clients-sftp et /etc/ssh/sshd_config.d/20-clients-sftp.conf (CT 130),
# Adminer dans /usr/local/share/adminer/ (CT 130), redirection 192.168.56.10:2222 -> 192.168.1.30:22 (nœud).
set -o pipefail
export LC_ALL=C.UTF-8
DOMAINE=nexicloud.sio
IP_WEB=192.168.1.30
DB_MASTER=192.168.1.31
IP_PUBLIQUE=192.168.56.10
ADMINER=/usr/local/share/adminer/adminer-5.4.1.php
FICHES=/root/fiches-clients
ERR=0
ok(){ echo "  ✅ $1"; }
ko(){ echo "  ❌ ÉCHEC : $1"; ERR=$((ERR+1)); }
etape(){ echo; echo "▶ [$(date +%T)] $1"; }
fin(){ echo; echo "┌─ RÉSULTAT ─"; echo "│ $ERR problème(s)"; for l in "$@"; do echo "│ $l"; done; echo "└─ [$(date +%T)] fin"; }
arret(){ ko "$1"; fin "Arrêt. Pour nettoyer ce qui a déjà été créé : supprimer-client $NOM"; exit 1; }
usage(){ sed -n '4,7p' "$0" | sed 's/^# *//'; exit 1; }
sql_echap(){ local s=${1//\\/\\\\}; printf '%s' "${s//\'/\'\'}"; }   # pour une chaîne SQL entre apostrophes

verifier_nom(){
  NOM=$1
  [[ $NOM =~ ^[a-z][a-z0-9-]{1,18}[a-z0-9]$ ]] || { echo "Identifiant invalide : 3 à 20 caractères, minuscules, chiffres et tirets (ex. : vapeshop)."; return 1; }
  FQDN=$NOM.$DOMAINE
  BASE=cli_${NOM//-/_}           # base, et compte MariaDB de WordPress
  RACINE=/var/www/clients/$NOM   # racine SFTP (chroot) : site/ = WordPress, tmp/ = temporaires PHP
  SITE=$RACINE/site
  WP=(pct exec 130 -- /usr/local/bin/wp --allow-root --path=$SITE)
}

prerequis(){
  local m=""
  pct exec 130 -- getent group clients-sftp >/dev/null || m+=" groupe clients-sftp (CT 130) ;"
  pct exec 130 -- test -f /etc/ssh/sshd_config.d/20-clients-sftp.conf || m+=" règle SFTP (CT 130) ;"
  pct exec 130 -- test -f $ADMINER || m+=" Adminer (CT 130) ;"
  iptables -t nat -S PREROUTING | grep -q 'dport 2222' || m+=" redirection 2222 (nœud) ;"
  [ -z "$m" ] || { echo "Prérequis manquants :$m voir l'en-tête de $0."; exit 1; }
}

nom_libre(){   # le nom ne doit exister nulle part
  pct exec 103 -- grep -q "\"$FQDN\. " /etc/unbound/unbound.conf.d/nexicloud.conf && { echo "$FQDN existe déjà dans le DNS."; return 1; }
  pct exec 130 -- test -e /etc/nginx/sites-available/client-$NOM && { echo "Le site client-$NOM existe déjà."; return 1; }
  pct exec 130 -- id "$NOM" >/dev/null 2>&1 && { echo "Un compte Linux « $NOM » existe déjà sur le CT 130 (nom réservé)."; return 1; }
  [ -n "$(pct exec 131 -- mariadb -N -e "show databases like '$BASE'; select user from mysql.user where user='$NOM'")" ] && { echo "La base $BASE ou le compte MariaDB $NOM existe déjà."; return 1; }
  return 0
}

# ───────────────────────────── ajouter ─────────────────────────────
ajouter(){
  prerequis
  if [ -z "$1" ]; then                         # assistant
    [ -t 0 ] || { echo "Sans terminal : client.sh ajouter <identifiant> <email> [\"Titre\"]"; exit 1; }
    echo "═══ Nouveau client NexiCloud ═══  (Ctrl+C pour annuler)"
    until read -rp "Identifiant du client (sert aussi d'adresse : <identifiant>.$DOMAINE) : " n && verifier_nom "$n" && nom_libre; do :; done
    until read -rp "E-mail du client : " EMAIL && [[ $EMAIL =~ ^[^@[:space:]]+@[^@[:space:]]+\.[a-z]{2,}$ ]]; do echo "Adresse e-mail invalide."; done
    read -rp "Nom de la boutique [Boutique $NOM] : " TITRE; TITRE=${TITRE:-Boutique $NOM}
  else
    verifier_nom "$1" && nom_libre || exit 1; EMAIL=$2; TITRE=${3:-Boutique $NOM}
    [[ $EMAIL =~ ^[^@[:space:]]+@[^@[:space:]]+\.[a-z]{2,}$ ]] || { echo "Adresse e-mail invalide."; exit 1; }
  fi
  [[ $TITRE == *[\"\'\\\`\$]* ]] && { echo "Le nom de la boutique ne doit pas contenir de guillemets, \\, \` ou \$."; exit 1; }

  if [ -t 0 ]; then
    while :; do
      read -rsp "Mot de passe du client (12 caractères minimum, caché) : " MDP; echo
      [ ${#MDP} -ge 12 ] || { echo "Trop court."; continue; }
      read -rsp "Confirmation : " MDP2; echo
      [ "$MDP" = "$MDP2" ] && break || echo "Les deux saisies diffèrent."
    done; unset MDP2
    echo
    echo "  Identifiant : $NOM"
    echo "  E-mail      : $EMAIL"
    echo "  Boutique    : « $TITRE » sur https://$FQDN"
    echo "  Accès       : boutique (WordPress), base de données (Adminer), fichiers (SFTP), même mot de passe"
    read -rp "Créer ce client ? (o/N) " r; [[ $r == [oO]* ]] || { echo "Annulé, rien n'a été créé."; exit 1; }
  else
    IFS= read -r MDP; [ ${#MDP} -ge 12 ] || { echo "Mot de passe trop court (12 caractères minimum)."; exit 1; }
  fi

  # À partir d'ici, tout est aussi écrit dans un journal (le mot de passe n'est jamais affiché)
  exec > >(tee -a /root/client-$NOM.log) 2>&1
  echo "═══ Nouveau client « $NOM » ($EMAIL) : $(date '+%d/%m/%Y %T') ═══"
  DEBUT=$(date +%s)

  etape "1/8 Adresse : $FQDN → $IP_WEB (DNS, CT 103)"
  pct exec 103 -- sh -c "cp /etc/unbound/unbound.conf.d/nexicloud.conf /root/nexicloud.conf.avant-$NOM \
    && echo '    local-data: \"$FQDN. IN A $IP_WEB\"' >> /etc/unbound/unbound.conf.d/nexicloud.conf \
    && unbound-checkconf >/dev/null && unbound-control reload >/dev/null" \
    && ok "enregistrement ajouté, Unbound rechargé" \
    || { pct exec 103 -- cp /root/nexicloud.conf.avant-$NOM /etc/unbound/unbound.conf.d/nexicloud.conf; arret "DNS (fichier d'origine remis)"; }

  etape "2/8 Base de données $BASE (master CT 131, répliquée sur le CT 132)"
  DBPASS=$(openssl rand -base64 30 | tr -d '/+=\n' | cut -c1-32)
  { printf "CREATE DATABASE $BASE CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;\n"
    printf "CREATE USER '$BASE'@'$IP_WEB' IDENTIFIED BY '%s';\nGRANT ALL PRIVILEGES ON $BASE.* TO '$BASE'@'$IP_WEB';\n" "$DBPASS"
    printf "CREATE USER '$NOM'@'$IP_WEB' IDENTIFIED BY '%s';\nGRANT ALL PRIVILEGES ON $BASE.* TO '$NOM'@'$IP_WEB';\n" "$(sql_echap "$MDP")"
  } | pct exec 131 -- mariadb && ok "base $BASE ; comptes « $BASE » (WordPress) et « $NOM » (client), limités à cette base, depuis le CT 130" || arret "base de données"

  etape "3/8 Compte Linux (SFTP) et PHP isolé (CT 130)"
  pct exec 130 -- sh -c "useradd --no-create-home --home-dir $RACINE --shell /usr/sbin/nologin -G clients-sftp $NOM \
    && mkdir -p $SITE $RACINE/tmp && chown $NOM:$NOM $RACINE/tmp && chmod 700 $RACINE/tmp \
    && chown root:$NOM $RACINE && chmod 750 $RACINE && usermod -aG $NOM www-data" || arret "compte Linux"
  printf '%s:%s\n' "$NOM" "$MDP" | pct exec 130 -- chpasswd && ok "compte $NOM : SFTP seulement, enfermé dans son dossier (groupe clients-sftp), pas de shell" || arret "mot de passe du compte Linux"
  pct exec 130 -- sh -c "cat > /etc/php/8.4/fpm/pool.d/$NOM.conf" <<EOF
; Boutique cliente $NOM : créé par client.sh le $(date +%d/%m/%Y)
[$NOM]
user = $NOM
group = $NOM
listen = /run/php/$NOM.sock
listen.owner = www-data
listen.group = www-data
listen.mode = 0660
; ondemand : aucun processus tant que la boutique n'a pas de visite
pm = ondemand
pm.max_children = 3
pm.process_idle_timeout = 30s
pm.max_requests = 500
; le PHP du client ne voit que son dossier
php_admin_value[open_basedir] = $RACINE/
php_admin_value[upload_tmp_dir] = $RACINE/tmp
php_admin_value[sys_temp_dir] = $RACINE/tmp
php_admin_value[session.save_path] = $RACINE/tmp
php_admin_value[disable_functions] = exec,passthru,shell_exec,system,proc_open,popen
EOF
  pct exec 130 -- sh -c "php-fpm8.4 -t 2>/dev/null && systemctl reload php8.4-fpm" \
    && ok "pool PHP « $NOM » : tourne sous $NOM, limité à $RACINE, 3 processus au plus, à la demande" || arret "pool PHP-FPM"

  etape "4/8 Site : WordPress (français) et WooCommerce"
  "${WP[@]}" core download --locale=fr_FR >/dev/null 2>&1 && ok "WordPress $("${WP[@]}" core version) (depuis le cache de wp-cli)" || arret "téléchargement de WordPress"
  printf '%s' "$DBPASS" | "${WP[@]}" config create --dbname=$BASE --dbuser=$BASE --dbhost=$DB_MASTER --dbcharset=utf8mb4 --locale=fr_FR --prompt=dbpass >/dev/null 2>&1 \
    && ok "wp-config.php créé (mot de passe de la base de WordPress transmis par l'entrée standard)" || arret "wp-config"
  unset DBPASS
  "${WP[@]}" config set FORCE_SSL_ADMIN true --raw >/dev/null && "${WP[@]}" config set DISALLOW_FILE_EDIT true --raw >/dev/null \
    && "${WP[@]}" config set DISABLE_WP_CRON true --raw >/dev/null && ok "administration en HTTPS, éditeur de fichiers désactivé"
  "${WP[@]}" core install --url=https://$FQDN --title="$TITRE" --admin_user=admin --admin_email=admin@$DOMAINE --skip-email >/dev/null 2>&1 \
    && ok "installé : « $TITRE » (compte admin réservé à NexiCloud, mot de passe aléatoire jeté)" || arret "installation de WordPress"
  "${WP[@]}" option update timezone_string Europe/Paris >/dev/null; "${WP[@]}" rewrite structure '/%postname%/' >/dev/null
  "${WP[@]}" plugin delete akismet hello >/dev/null 2>&1
  echo "    (installation de WooCommerce : plusieurs minutes sur ce disque)"
  "${WP[@]}" plugin install woocommerce --activate >/dev/null 2>&1 && ok "WooCommerce $("${WP[@]}" plugin get woocommerce --field=version) activé" || arret "WooCommerce"
  for o in "woocommerce_currency EUR" "woocommerce_default_country FR" "woocommerce_calc_taxes yes" "woocommerce_coming_soon no" \
           "woocommerce_onboarding_opt_in no" "woocommerce_allow_tracking no"; do set -- $o; "${WP[@]}" option update "$1" "$2" >/dev/null 2>&1; done
  "${WP[@]}" option update woocommerce_cod_settings '{"enabled":"yes","title":"Paiement à la livraison"}' --format=json >/dev/null 2>&1
  ok "euros, France, paiement à la livraison actif, suivi WooCommerce désactivé (RGPD)"

  etape "5/8 Compte WordPress du client (rôle « Gestionnaire de boutique »)"
  printf '%s' "$MDP" | "${WP[@]}" user create "$NOM" "$EMAIL" --role=shop_manager --display_name="$TITRE" --prompt=user_pass >/dev/null 2>&1 \
    && ok "identifiant « $NOM » (ou $EMAIL) : produits, commandes, clients ; pas d'extensions ni de thèmes" || arret "compte WordPress du client"

  etape "6/8 Accès à la base : Adminer (https://$FQDN/base/)"
  pct exec 130 -- sh -c "mkdir -p $SITE/base && cp $ADMINER $SITE/base/adminer.php && cat > $SITE/base/index.php" <<EOF
<?php
// Adminer de la boutique $NOM (client.sh) : serveur et base imposés, le client ne saisit que son identifiant et son mot de passe.
function adminer_object() {
    class AdminerNexiCloud extends \\Adminer\\Adminer {
        function credentials() { return array('$DB_MASTER', \$_GET['username'], \\Adminer\\get_password()); }
        function database() { return '$BASE'; }
        function databases(\$flush = true) { return array('$BASE'); }
        function loginFormField(\$name, \$heading, \$value) {
            if (\$name == 'driver') return '<input type="hidden" name="auth[driver]" value="server">';
            return in_array(\$name, array('server', 'db')) ? '' : parent::loginFormField(\$name, \$heading, \$value);
        }
    }
    return new AdminerNexiCloud;
}
include __DIR__ . '/adminer.php';
EOF
  [ $? = 0 ] && ok "Adminer 5.4.1 : connexion à $DB_MASTER, base $BASE seulement (protection intégrée contre les essais répétés)" || ko "Adminer"

  etape "7/8 Droits des fichiers, tâches planifiées, HTTPS et nginx"
  pct exec 130 -- sh -c "cd $SITE && mkdir -p wp-content/uploads wp-content/upgrade && chown -R root:$NOM . \
    && find . -type d -exec chmod 750 {} + && find . -type f -exec chmod 640 {} + \
    && chown -R $NOM:$NOM wp-content/uploads wp-content/upgrade wp-content/themes" \
    && ok "le client écrit dans wp-content/themes et wp-content/uploads ; cœur et extensions en lecture seule (mis à jour par NexiCloud)"
  MIN=$(( $(cksum <<<"$NOM" | cut -d' ' -f1) % 4 + 1 ))   # minute 1 à 4 (la 0 est celle de la boutique principale)
  echo "$MIN-59/5 * * * * $NOM nice -n 10 /usr/local/bin/wp --path=$SITE cron event run --due-now >/dev/null 2>&1" \
    | pct exec 130 -- sh -c "cat > /etc/cron.d/wp-$NOM && chmod 644 /etc/cron.d/wp-$NOM" \
    && ok "tâches WordPress toutes les 5 min à partir de la minute $MIN, priorité basse"
  pct exec 130 -- runuser -u $NOM -- nice -n 10 /usr/local/bin/wp --path=$SITE cron event run --due-now >/dev/null 2>&1 \
    && ok "préchauffage : premières tâches WooCommerce exécutées (pas au premier visiteur)"
  pct exec 130 -- sh -c "cd /etc/ssl/nexicloud && openssl req -x509 -newkey rsa:2048 -nodes -days 825 -keyout $NOM.key -out $NOM.crt \
    -subj '/O=NexiCloud (PoC)/CN=$FQDN' -addext 'subjectAltName=DNS:$FQDN' 2>/dev/null && chmod 600 $NOM.key" \
    && ok "certificat auto-signé pour $FQDN (825 jours)" || arret "certificat"
  pct exec 130 -- sh -c "cat > /etc/nginx/sites-available/client-$NOM" <<EOF
# Boutique cliente $NOM : créé par client.sh le $(date +%d/%m/%Y)
server {
    listen 80;
    server_name $FQDN;
    return 301 https://$FQDN\$request_uri;
}
server {
    listen 443 ssl;
    http2 on;
    server_name $FQDN;
    ssl_certificate     /etc/ssl/nexicloud/$NOM.crt;
    ssl_certificate_key /etc/ssl/nexicloud/$NOM.key;
    ssl_protocols TLSv1.2 TLSv1.3;
    add_header X-Content-Type-Options nosniff always;
    add_header X-Frame-Options SAMEORIGIN always;
    add_header Referrer-Policy strict-origin-when-cross-origin always;
    root $SITE;
    index index.php;
    client_max_body_size 16m;
    access_log /var/log/nginx/client-$NOM.access.log;
    error_log  /var/log/nginx/client-$NOM.error.log;
    location / { try_files \$uri \$uri/ /index.php?\$args; }
    location = /xmlrpc.php { deny all; }
    location = /wp-config.php { deny all; }
    location = /base/adminer.php { deny all; }      # seulement via /base/ (serveur et base imposés)
    location ~ /\.            { deny all; }
    location ~* /uploads/.*\.php$ { deny all; }
    location ~ \.php$ {
        include snippets/fastcgi-php.conf;
        fastcgi_pass unix:/run/php/$NOM.sock;     # pool PHP du client, sous $NOM
    }
}
EOF
  pct exec 130 -- sh -c "ln -sf /etc/nginx/sites-available/client-$NOM /etc/nginx/sites-enabled/client-$NOM && nginx -t 2>/dev/null && systemctl reload nginx" \
    && ok "site nginx client-$NOM actif" || { pct exec 130 -- rm -f /etc/nginx/sites-enabled/client-$NOM; arret "nginx (site désactivé)"; }

  etape "8/8 Vérifications"
  sleep 1
  R="--resolve $FQDN:443:$IP_WEB --resolve $FQDN:80:$IP_WEB"
  [ "$(pct exec 103 -- unbound-control list_local_data 2>/dev/null | grep -c "^$FQDN\.")" -ge 1 ] && ok "adresse : le DNS répond pour $FQDN" || ko "DNS"
  c=$(curl -s $R -o /dev/null -w '%{http_code} %{redirect_url}' http://$FQDN/); [[ $c == "301 https://$FQDN/" ]] && ok "HTTP → $c" || ko "redirection HTTP ($c)"
  p=$(curl -sk $R -m 120 -w '\n%{http_code}' https://$FQDN/); code=${p##*$'\n'}; t=$(grep -o '<title>[^<]*' <<<"$p" | head -1 | sed 's/<title>//')
  [ "$code" = 200 ] && [[ $t == *"$TITRE"* ]] && ok "site : HTTPS $code, titre « $t »" || ko "page d'accueil ($code, titre : ${t:-aucun})"
  [ "$(pct exec 130 -- ps -o user= -C php-fpm8.4 | grep -c "^$NOM")" -ge 1 ] && ok "page servie par le PHP du client (utilisateur $NOM)" || ko "pool PHP du client"
  # Connexions réelles avec le mot de passe du client (transmis par l'entrée standard, jamais en argument)
  h=$(printf '%s' "$MDP" | curl -sk $R -m 120 -o /dev/null -D - -b 'wordpress_test_cookie=WP%20Cookie%20check' \
       --data-urlencode "log=$NOM" --data-urlencode "pwd@-" -d testcookie=1 -d "redirect_to=https://$FQDN/wp-admin/" https://$FQDN/wp-login.php)
  grep -qi '^set-cookie: wordpress_logged_in' <<<"$h" && ok "boutique : connexion du client sur /wp-login.php réussie" || ko "connexion WordPress du client"
  J=$(mktemp); a=$(curl -sk $R -m 60 -c $J -b $J https://$FQDN/base/ -o /dev/null -w '%{http_code}')
  b=$(printf '%s' "$MDP" | curl -sk $R -m 60 -c $J -b $J --data-urlencode "auth[username]=$NOM" --data-urlencode "auth[password]@-" \
       -d 'auth[driver]=server' -o /dev/null -w '%{http_code}' https://$FQDN/base/)
  b=$(curl -sk $R -m 60 -c $J -b $J "https://$FQDN/base/?server=&username=$NOM&db=$BASE" | grep -c 'wp_posts'); rm -f $J
  [ "$a" = 200 ] && [ "$b" -ge 1 ] && ok "base : connexion Adminer réussie, tables de $BASE visibles" || ko "Adminer (page $a, tables vues : $b)"
  A=$(mktemp -p /root .askpass-XXXX); printf '#!/bin/sh\nprintf "%%s\\n" "$NEXI_MDP"\n' > $A; chmod 700 $A
  s=$(echo "ls" | NEXI_MDP=$MDP SSH_ASKPASS=$A SSH_ASKPASS_REQUIRE=force setsid -w sftp -q -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
       -o PubkeyAuthentication=no -o ConnectTimeout=15 $NOM@$IP_WEB 2>&1); rm -f $A
  grep -q 'wp-config.php' <<<"$s" && ok "fichiers : connexion SFTP réussie, dossier du site visible" || ko "SFTP ($(tail -1 <<<"$s"))"
  unset MDP
  caps=$("${WP[@]}" user list-caps "$NOM" 2>/dev/null)
  grep -qx edit_shop_orders <<<"$caps" && ! grep -qx install_plugins <<<"$caps" && ok "droits WordPress : commandes oui, extensions non" || ko "droits du client"
  [ "$(pct exec 130 -- runuser -u $NOM -- cat /var/www/boutique/wp-config.php 2>&1 >/dev/null | grep -c 'Permission denied')" = 1 ] \
    && ok "isolation : $NOM ne peut pas lire les fichiers de la boutique principale" || ko "isolation entre clients"
  m=$(pct exec 131 -- mariadb -N -e "select count(*) from information_schema.tables where table_schema='$BASE'")
  s=$(pct exec 132 -- mariadb -N -e "select count(*) from information_schema.tables where table_schema='$BASE'")
  [ "$m" = "$s" ] && [ "${m:-0}" -gt 0 ] && ok "réplication : $m tables sur le master, $s sur le slave" || ko "réplication ($m / $s)"

  # Fiche à transmettre au client (sans le mot de passe)
  mkdir -p $FICHES && chmod 700 $FICHES
  cat > $FICHES/$NOM.txt <<EOF
NexiCloud : vos accès (boutique « $TITRE », créée le $(date +%d/%m/%Y))
Identifiant : $NOM      Mot de passe : celui communiqué séparément (le même pour les trois accès)

  Votre boutique    https://$FQDN/
  Administration    https://$FQDN/wp-admin/          (identifiant ou $EMAIL)
  Base de données   https://$FQDN/base/              (Adminer, base $BASE)
  Fichiers (SFTP)   serveur $IP_PUBLIQUE, port 2222   (FileZilla, WinSCP, MobaXterm)

PoC : ajouter dans C:\\Windows\\System32\\drivers\\etc\\hosts la ligne
  $IP_PUBLIQUE  $FQDN
Certificat auto-signé : accepter l'avertissement du navigateur.
EOF
  mapfile -t L < <(sed -n '4,7p' $FICHES/$NOM.txt | sed 's/^  //')
  fin "Client « $NOM » créé en $(( ($(date +%s)-DEBUT)/60 )) min. Fiche à transmettre : $FICHES/$NOM.txt" "" "${L[@]}" "" \
      "Identifiant : $NOM, même mot de passe pour les trois accès" "Windows : $IP_PUBLIQUE  $FQDN  (fichier hosts)"
}

# ───────────────────────────── lister ─────────────────────────────
lister(){
  printf '%-14s %-32s %-28s %s\n' IDENTIFIANT URL E-MAIL "BASE (Mo)"
  for n in $(pct exec 130 -- sh -c 'ls /etc/nginx/sites-available/ | sed -n "s/^client-//p"'); do
    verifier_nom "$n" || continue
    g=$("${WP[@]}" user get "$NOM" --field=user_email 2>/dev/null)
    t=$(pct exec 131 -- mariadb -N -e "select round(sum(data_length+index_length)/1048576,1) from information_schema.tables where table_schema='$BASE'")
    printf '%-14s %-32s %-28s %s\n' "$n" "https://$FQDN" "${g:--}" "${t:-?}"
  done
  echo "(boutique principale historique : https://boutique.$DOMAINE, hors de ce script)"
}

# ───────────────────────────── supprimer ─────────────────────────────
# Fin de contrat : archive la base et les envois du client (restitution, RGPD art. 20), puis supprime tout.
supprimer(){
  verifier_nom "$1" || exit 1
  [ "$NOM" = boutique ] && { echo "La boutique principale n'est pas gérée par ce script."; exit 1; }
  pct exec 130 -- test -e /etc/nginx/sites-available/client-$NOM || pct exec 130 -- id "$NOM" >/dev/null 2>&1 \
    || [ -n "$(pct exec 131 -- mariadb -N -e "show databases like '$BASE'")" ] || { echo "Aucun client « $NOM »."; exit 1; }
  pct exec 130 -- getent group clients-sftp | grep -qE "[:,]$NOM(,|$)" || ! pct exec 130 -- id "$NOM" >/dev/null 2>&1 \
    || { echo "« $NOM » est un compte Linux qui n'appartient pas à un client : refus."; exit 1; }
  if [ "$2" != --confirme ]; then
    [ -t 0 ] || { echo "Ajouter --confirme pour supprimer sans terminal."; exit 1; }
    read -rp "Supprimer DÉFINITIVEMENT la boutique $FQDN et les accès de $NOM ? Retapez « $NOM » pour confirmer : " r
    [ "$r" = "$NOM" ] || { echo "Annulé."; exit 1; }
  fi
  exec > >(tee -a /root/client-$NOM.log) 2>&1
  echo "═══ Suppression du client « $NOM » : $(date '+%d/%m/%Y %T') ═══"
  D=$(date +%F-%H%M)

  etape "Archives avant suppression"
  if [ -n "$(pct exec 131 -- mariadb -N -e "show databases like '$BASE'")" ]; then
    pct exec 131 -- sh -c "mkdir -p /root/archives-clients && chmod 700 /root/archives-clients && mariadb-dump --single-transaction $BASE | gzip > /root/archives-clients/$BASE-$D.sql.gz" \
      && ok "base archivée : CT 131 /root/archives-clients/$BASE-$D.sql.gz" || { ko "archive de la base : suppression annulée"; fin; exit 1; }
  fi
  if pct exec 130 -- test -d $SITE/wp-content; then
    pct exec 130 -- sh -c "mkdir -p /root/archives-clients && chmod 700 /root/archives-clients && tar -czf /root/archives-clients/$NOM-fichiers-$D.tar.gz -C $SITE wp-content/uploads wp-content/themes" \
      && ok "envois et thèmes du client archivés : CT 130 /root/archives-clients/$NOM-fichiers-$D.tar.gz" || { ko "archive des fichiers : suppression annulée"; fin; exit 1; }
  fi

  etape "Suppression (chaque élément absent est ignoré)"
  pct exec 130 -- sh -c "rm -f /etc/nginx/sites-enabled/client-$NOM /etc/nginx/sites-available/client-$NOM && nginx -t 2>/dev/null && systemctl reload nginx" && ok "site nginx retiré"
  pct exec 130 -- sh -c "pkill -KILL -u $NOM 2>/dev/null; rm -f /etc/php/8.4/fpm/pool.d/$NOM.conf /etc/cron.d/wp-$NOM /etc/ssl/nexicloud/$NOM.key /etc/ssl/nexicloud/$NOM.crt && systemctl reload php8.4-fpm" \
    && ok "pool PHP, cron et certificat retirés, sessions SFTP fermées"
  pct exec 130 -- sh -c "rm -rf $RACINE; gpasswd -d www-data $NOM >/dev/null 2>&1; userdel $NOM 2>/dev/null; getent group $NOM >/dev/null && groupdel $NOM; ! id $NOM >/dev/null 2>&1" \
    && ok "fichiers et compte Linux $NOM supprimés"
  printf "DROP DATABASE IF EXISTS $BASE;\nDROP USER IF EXISTS '$BASE'@'$IP_WEB';\nDROP USER IF EXISTS '$NOM'@'$IP_WEB';\n" | pct exec 131 -- mariadb \
    && ok "base $BASE et comptes MariaDB supprimés (aussi sur le slave)"
  pct exec 103 -- sh -c "sed -i '/\"$FQDN\. IN A/d' /etc/unbound/unbound.conf.d/nexicloud.conf && unbound-checkconf >/dev/null && unbound-control reload >/dev/null" && ok "adresse DNS retirée"
  rm -f $FICHES/$NOM.txt

  etape "Vérifications"
  t=$(curl -sk --resolve $FQDN:443:$IP_WEB https://$FQDN/ | grep -o '<title>[^<]*' | head -1)
  [[ $t != *"$NOM"* ]] && ok "$FQDN ne sert plus la boutique" || ko "le site répond encore"
  [ -z "$(pct exec 132 -- mariadb -N -e "show databases like '$BASE'")" ] && ok "base absente du slave" || ko "base encore sur le slave"
  fin "client $NOM supprimé, archives à restituer puis à effacer (durée de conservation à fixer au contrat)"
}

case "$(basename "$0")" in
  nouveau-client)   ajouter "$@"; exit ;;
  lister-clients)   lister; exit ;;
  supprimer-client) [ $# -ge 1 ] || usage; supprimer "$1" "$2"; exit ;;
esac
case $1 in
  ajouter)   shift; ajouter "$@" ;;
  lister)    lister ;;
  supprimer) [ $# -ge 2 ] || usage; supprimer "$2" "$3" ;;
  *) usage ;;
esac
