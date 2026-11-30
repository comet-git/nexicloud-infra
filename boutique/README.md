# Boutique : LEMP + MariaDB master/slave

| CT | Rôle | Fichier |
|---|---|---|
| 130 boutique-web | nginx + PHP-FPM 8.4, WordPress/WooCommerce, SFTP clients | `nginx/boutique`, `ssh/20-clients-sftp.conf` |
| 131 db-master | MariaDB, journal binaire (`server-id=1`, `sync_binlog=1`) | `mariadb/master/99-replication.cnf` |
| 132 db-slave | MariaDB, réplique en lecture seule (`server-id=2`, `read_only`) | `mariadb/slave/99-replication.cnf` |

## Mettre en place la réplication

Le mot de passe du compte `repl` est lu dans `.env`, il n'apparaît jamais dans le dépôt :

```bash
cp .env.example .env && chmod 600 .env && nano .env      # remplir REPL_PASSWORD
set -a; . ./.env; set +a

# 1. compte de réplication sur le master, limité à l'IP du slave
printf "CREATE USER '%s'@'192.168.1.32' IDENTIFIED BY '%s';\nGRANT REPLICATION SLAVE ON *.* TO '%s'@'192.168.1.32';\n" \
  "$REPL_USER" "$REPL_PASSWORD" "$REPL_USER" | pct exec 131 -- mariadb

# 2. copie initiale avec la position du binlog, chargée sur le slave
pct exec 131 -- mariadb-dump --all-databases --single-transaction --master-data=1 > /root/init-slave.sql
pct push 132 /root/init-slave.sql /root/init-slave.sql && rm /root/init-slave.sql
printf "CHANGE MASTER TO MASTER_HOST='192.168.1.31', MASTER_USER='%s', MASTER_PASSWORD='%s';\n" \
  "$REPL_USER" "$REPL_PASSWORD" | pct exec 132 -- mariadb
pct exec 132 -- sh -c 'mariadb < /root/init-slave.sql && rm /root/init-slave.sql'
pct exec 132 -- mariadb -e 'START SLAVE'
```

## Vérifier

```bash
pct exec 132 -- mariadb -e 'show slave status\G' | grep -E 'Running|Behind'   # Yes / Yes / 0
pct exec 131 -- mariadb -e "CREATE DATABASE IF NOT EXISTS test_repl; CREATE TABLE IF NOT EXISTS test_repl.t(x INT); INSERT INTO test_repl.t VALUES (1);"
pct exec 132 -- mariadb -e "SELECT * FROM test_repl.t"                       # la ligne est présente
pct exec 131 -- mariadb -e "DROP DATABASE test_repl"
```

`read_only` ne bloque pas root : tester l'interdiction d'écriture sur le slave avec le compte applicatif.

## Scripts

- `scripts/bloc-D-boutique.sh` : WordPress + WooCommerce en HTTPS (wp-cli, empreinte vérifiée, mot de passe de la base généré).
- `scripts/client.sh` : hébergement mutualisé d'une boutique client (DNS, base répliquée, pool PHP-FPM isolé, certificat, SFTP enfermé, Adminer).
