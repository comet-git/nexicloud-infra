# Réplication MariaDB master/slave

*Portfolio BTS SIO SISR : projet Fil Rouge NexiCloud (PoC Proxmox), novembre 2026.*

## Contexte
Les données des boutiques NexiCloud (commandes, clients) ne sont pas sauvegardées en temps réel. Le sujet demande une boutique LEMP avec une base **master/slave** : chaque écriture sur le master est recopiée immédiatement sur le slave.

## Architecture
```
CT 130 boutique-web (.30) ──3306──► CT 131 db-master (.31) ══ réplication ══► CT 132 db-slave (.32, lecture seule)
```

## Mise en œuvre
**Master** (`/etc/mysql/mariadb.conf.d/99-replication.cnf`) :
```
[mysqld]
server-id    = 1
log_bin      = /var/log/mysql/mysql-bin.log   # journal binaire : la liste des écritures à rejouer
```
**Slave** :
```
[mysqld]
server-id = 2
read_only = 1        # les comptes applicatifs ne peuvent pas écrire
```
Comptes, chacun limité à une seule adresse IP :
- `repl@192.168.1.32` : réplication seulement ;
- `shop@192.168.1.30` : application, base `boutique` seulement ;
- `root@localhost` : par socket, sans mot de passe stocké.

Démarrage de la réplication sur le slave : `CHANGE MASTER TO MASTER_HOST='192.168.1.31', MASTER_USER='repl', …` puis `START SLAVE`.

## Tests
```
SHOW SLAVE STATUS\G      # Slave_IO_Running: Yes, Slave_SQL_Running: Yes, Seconds_Behind_Master: 0
```
- Une ligne insérée sur le master est lue aussitôt sur le slave.
- Avec le compte `shop` : écriture acceptée sur le master, **refusée** sur le slave.

## Difficultés rencontrées
| Problème | Cause | Solution |
|---|---|---|
| Le master ne redémarrait pas | dossier `/var/log/mysql` absent pour le journal binaire | dossier créé, propriétaire `mysql` |
| Connexion au slave refusée | `bind-address = 127.0.0.1` | écoute sur le réseau |
| `read_only` n'empêchait pas d'écrire | j'ai testé avec `root`, qui contourne ce mode | test refait avec le compte applicatif |

## Sauvegarde, en complément
La réplication protège d'une panne, **pas d'une erreur** (un `DROP TABLE` est répliqué aussi). D'où un dump chaque nuit : `mariadb-dump --all-databases --single-transaction --master-data=2`, compressé, vérifié par `gzip -t`, gardé 7 jours.

## Ce que j'en retiens
Toujours tester un droit avec le compte qui l'utilisera vraiment, pas avec `root`.
