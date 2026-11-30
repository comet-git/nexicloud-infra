# Sauvegardes : dumps MariaDB et sauvegarde des conteneurs Proxmox

*Portfolio BTS SIO SISR : projet Fil Rouge NexiCloud (PoC Proxmox), novembre 2026.*

## Contexte
Chez NexiCloud, les données des clients ne sont pas sauvegardées en temps réel. La réplication master/slave protège d'une panne de serveur, mais pas d'une erreur humaine ni d'un rançongiciel : il faut aussi des sauvegardes, et **tester la restauration**.

## Deux niveaux
| Niveau | Outil | Fréquence | Conservation |
|---|---|---|---|
| Base de données | script `/usr/local/sbin/backup-mysql.sh` (CT 131) | chaque nuit, 01:30 UTC (`/etc/cron.d/backup-mysql`) | 7 jours |
| Conteneurs entiers | tâche Proxmox `sauvegarde-ct` (`vzdump`, mode `snapshot`, zstd) | chaque nuit, 03:00 | 2 sauvegardes |

## Le script de dump (points clés)
```
mariadb-dump --all-databases --single-transaction --routines --triggers --events --master-data=2 \
  | gzip > "$F.part" && gzip -t "$F.part" && mv "$F.part" "$F"
find "$DEST" -name 'mysql-*.sql.gz' -mtime +7 -delete
```
- `--single-transaction` : copie cohérente sans bloquer les tables.
- `--master-data=2` : note la position du journal binaire (pour reconstruire un slave).
- `gzip -t` : le fichier est vérifié avant d'être gardé ; un dump raté ne remplace jamais un bon.
- Connexion root par socket : **aucun mot de passe dans le script**.
- Dossier en 700, fichiers en 600 (données personnelles).

## Test de restauration (27/11)
- `vzdump` du CT 131 : 3 min 13 s, 312 Mo.
- Restauration dans un nouveau CT 931, **non démarré** (il aurait la même IP que l'original), contrôle des bases, du dump et du script, puis suppression.
- Restauration d'un **dump SQL** (`demo-restauration-sql.sh`, environ 30 s) : la base `boutique` (WooCommerce, 48 tables) est extraite du dump de toutes les bases, restaurée sous un autre nom sans passer par le binlog (le slave ne la reçoit pas), puis comparée à l'original : mêmes nombres de produits, de comptes et de commandes, mêmes sommes de contrôle (`CHECKSUM TABLE`). La base en service n'est jamais touchée.

## Limites et évolution
- Les sauvegardes sont sur le même disque que les CT. En production : règle **3-2-1** (3 copies, 2 supports, 1 hors site), avec Proxmox Backup Server sur un autre site et des sauvegardes chiffrées.
- `repeat-missed` : si l'ordinateur était éteint à 03:00, la sauvegarde est rattrapée au démarrage.

## Ce que j'en retiens
Une sauvegarde qui n'a jamais été restaurée n'est qu'une hypothèse.
