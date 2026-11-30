#!/bin/bash
# Démo : restauration d'un dump SQL de la boutique (CT 131 db-master), sans toucher à la base en service.
#  1. lance une sauvegarde maintenant (même script que la tâche de 01:30 UTC)
#  2. extrait la base « boutique » du dump (le dump contient toutes les bases)
#  3. la restaure sous le nom « boutique_restau », sans l'écrire dans le binlog (le slave ne la reçoit pas)
#  4. compare la copie et l'original (tables, produits, commandes, sommes de contrôle)
#  5. supprime la copie
# Usage : ./demo-restauration-sql.sh [fichier.sql.gz]   (par défaut : le dump le plus récent)
set -o pipefail
DB="pct exec 131 --"
ok(){ echo "  ✅ $1"; }; ko(){ echo "  ❌ ÉCHEC : $1"; ERR=$((ERR+1)); }; ERR=0
etape(){ echo; echo "▶ [$(date +%T)] $1"; }

etape "1. Sauvegarde de toutes les bases (script de la nuit)"
if [ -n "$1" ]; then F="$1"; ok "dump imposé : $F"
else
  $DB /usr/local/sbin/backup-mysql.sh | tail -1 | sed 's/^/  /'
  F=$($DB sh -c 'ls -1t /var/backups/mysql/mysql-*.sql.gz | head -1')
  ok "dump le plus récent : $F ($($DB du -h "$F" | cut -f1))"
fi

etape "2. Extraction de la base boutique du dump"
$DB sh -c "zcat '$F' | awk '/^-- Current Database: \`boutique\`/{p=1} /^-- Current Database: /&&!/\`boutique\`/{p=0} p' \
  | sed -e 's/^CREATE DATABASE \(.*\)\`boutique\`/CREATE DATABASE \1\`boutique_restau\`/' -e 's/^USE \`boutique\`;/USE \`boutique_restau\`;/' > /root/boutique-extrait.sql"
n=$($DB grep -c '^CREATE TABLE' /root/boutique-extrait.sql)
[ "$n" -gt 0 ] && ok "$n tables trouvées dans le dump" || { ko "base boutique absente du dump"; exit 1; }

etape "3. Restauration dans boutique_restau (hors réplication)"
$DB mariadb -e "DROP DATABASE IF EXISTS boutique_restau"
$DB sh -c '( echo "SET SESSION sql_log_bin=0;"; cat /root/boutique-extrait.sql ) | mariadb' && ok "restauration terminée" || ko "restauration"

etape "4. Comparaison avec la base en service"
q(){ $DB mariadb -N -e "$1" 2>/dev/null; }
for base in boutique boutique_restau; do
  t=$(q "select count(*) from information_schema.tables where table_schema='$base'")
  p=$(q "select count(*) from $base.wp_posts where post_type='product' and post_status='publish'")
  c=$(q "select count(*) from $base.wp_users")
  o=$(q "select count(*) from $base.wp_posts where post_type='shop_order'")
  k=$(q "checksum table $base.wp_posts, $base.wp_users, $base.wp_woocommerce_order_items" | awk '{printf "%s ", $2}')
  printf "  %-16s tables=%s produits=%s comptes=%s commandes=%s\n" "$base" "$t" "$p" "$c" "$o"
  eval "R_$base=\"$t $p $c $o $k\""
done
[ "$R_boutique" = "$R_boutique_restau" ] && ok "copie identique à l'original (mêmes nombres et mêmes sommes de contrôle)" \
  || ko "différences (normal si la boutique a changé depuis le dump)"
$DB mariadb -N -e "select concat('    • ', post_title) from boutique_restau.wp_posts where post_type='product' and post_status='publish' order by ID"
echo "  slave : boutique_restau $(pct exec 132 -- mariadb -N -e "select if(count(*)=0,'absente (non répliquée, voulu)','PRÉSENTE') from information_schema.schemata where schema_name='boutique_restau'")"

etape "5. Ménage"
$DB sh -c 'mariadb -e "SET SESSION sql_log_bin=0; DROP DATABASE boutique_restau" && rm -f /root/boutique-extrait.sql' && ok "copie supprimée"

echo; echo "┌─ RÉSULTAT ─"; echo "│ $ERR problème(s)"; echo "│ dump utilisé : $F"; echo "└─ [$(date +%T)] fin"
