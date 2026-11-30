#!/bin/bash
# Sauvegarde de toutes les bases MariaDB du master (CT 131 db-master)
# Connexion root par socket local (unix_socket) : aucun mot de passe stocké.
# Lancé chaque nuit par /etc/cron.d/backup-mysql. Journal : /var/log/backup-mysql.log
set -o pipefail
DEST=/var/backups/mysql      # dossier des dumps
KEEP=7                       # nombre de jours conservés
F="$DEST/mysql-$(date +%F_%H%M).sql.gz"
mkdir -p "$DEST" && chmod 700 "$DEST"
echo "[$(date '+%F %T')] début -> $F"
# --single-transaction : copie cohérente sans bloquer les tables InnoDB
# --master-data=2 : note la position du binlog (utile pour reconstruire un slave)
if mariadb-dump --all-databases --single-transaction --routines --triggers --events --master-data=2 \
   | gzip > "$F.part" && gzip -t "$F.part"; then
  mv "$F.part" "$F"; chmod 600 "$F"
  echo "[$(date '+%F %T')] OK $(du -h "$F" | cut -f1)"
else
  rm -f "$F.part"; echo "[$(date '+%F %T')] ÉCHEC"; exit 1
fi
# rotation : suppression des dumps de plus de $KEEP jours
find "$DEST" -name 'mysql-*.sql.gz' -mtime +$KEEP -print -delete
