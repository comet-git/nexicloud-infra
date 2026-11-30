# nexicloud-infra

Infrastructure du PoC **NexiCloud** (Fil rouge BTS SIO 2 – SISR) : hébergement haute disponibilité sur un nœud Proxmox VE 9.1 avec des conteneurs LXC Debian 13.

Ce dépôt contient les **fichiers de configuration réellement en service**, récupérés dans les CT, et les **scripts** qui ont servi à monter et à démontrer la maquette. **Aucun mot de passe n'y figure** (voir [Secrets](#secrets)).

## Architecture

```
Poste Windows ── 192.168.56.10 (vmbr0) ── [ PMX1 ] ── vmbr1 192.168.1.0/24 ── NAT ── enp0s8 ── Internet
  :80   → 192.168.1.20:80   (HAProxy, site Corporate)
  :443  → 192.168.1.30:443  (boutique HTTPS)
  :2222 → 192.168.1.30:22   (SFTP des clients)
```

| CT | Nom | IP | Rôle | Dossier |
|---|---|---|---|---|
| 103 | UNBOUND | .12 | DNS, zone `nexicloud.sio` | [`dns/`](dns/) |
| 120 | lb-corp | .20 | HAProxy + fail2ban | [`corporate/`](corporate/) |
| 102, 121, 122 | web-corp1..3 | .11, .21, .22 | nginx | [`corporate/`](corporate/) |
| 123 | web-corp4 | .23 | nginx en réserve (scale-out) | [`corporate/`](corporate/) |
| 130 | boutique-web | .30 | nginx + PHP 8.4, WordPress/WooCommerce | [`boutique/`](boutique/) |
| 131, 132 | db-master, db-slave | .31, .32 | MariaDB master/slave | [`boutique/`](boutique/) |
| 140 | supervision | .40 | Prometheus | [`supervision/`](supervision/) |
| 141 | ansible | .41 | Ansible | [`ansible/`](ansible/) |

Schéma détaillé : [`socle/schema-reseau.drawio`](socle/schema-reseau.drawio). Articles de documentation : [`docs/portfolio/`](docs/portfolio/).

## Arborescence

```
socle/        réseau du nœud (vmbr1, NAT, redirections), pare-feu Proxmox, schéma
dns/          configuration Unbound (/etc/unbound/unbound.conf.d/)
corporate/    HAProxy, nginx, fail2ban, script de scale-out
boutique/     nginx boutique, MariaDB master/slave, SFTP clients, scripts d'installation et d'ajout de client
supervision/  prometheus.yml, script de mesures sous charge
ansible/      inventaire, playbooks, modèles (pare-feu des CT, durcissement SSH, mises à jour)
sauvegardes/  tâche vzdump, sauvegarde SQL quotidienne, démo de restauration
scripts/      vérification complète après redémarrage du nœud
docs/         articles du portfolio (un par service)
```

## Redéployer

Prérequis : un nœud Proxmox, un modèle Debian 13 et des CT créés avec les IP du tableau (convention : ID = 100 + dernier octet de l'IP). Les commandes se lancent **sur le nœud**, depuis la racine du dépôt. Ne jamais mettre `firewall=1` sur la carte d'un CT : avec le pare-feu Proxmox actif, le CT perd Internet.

Pour installer un paquet dans un CT : `DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends <paquet>`, un seul CT à la fois si le disque est lent.

### 1. Socle : réseau privé, NAT et redirections

```bash
# reprendre le bloc vmbr1 (post-up/post-down) de socle/interfaces dans /etc/network/interfaces
ifreload -a
cp socle/proxmox-firewall/cluster.fw /etc/pve/firewall/cluster.fw
cp socle/proxmox-firewall/host.fw    /etc/pve/nodes/$(hostname)/host.fw
pve-firewall restart
```
Vérifier : `iptables -t nat -S | grep -E 'DNAT|MASQ'` et, depuis Windows, `http://192.168.56.10/`.

### 2. DNS (CT 103)

```bash
pct exec 103 -- apt-get install -y --no-install-recommends unbound
for f in dns/unbound.conf.d/*.conf; do pct push 103 $f /etc/unbound/unbound.conf.d/$(basename $f); done
pct exec 103 -- unbound-checkconf && pct exec 103 -- systemctl restart unbound
```
Vérifier : `pct exec 102 -- getent hosts www.nexicloud.sio` → `192.168.1.20`.

### 3. Site Corporate (CT 120 + 102/121/122)

```bash
for ct in 102 121 122; do pct exec $ct -- apt-get install -y --no-install-recommends nginx; done   # un CT après l'autre
pct exec 120 -- apt-get install -y --no-install-recommends haproxy fail2ban
pct push 120 corporate/haproxy/haproxy.cfg /etc/haproxy/haproxy.cfg
pct exec 120 -- haproxy -c -f /etc/haproxy/haproxy.cfg && pct exec 120 -- systemctl reload haproxy
pct push 120 corporate/fail2ban/nexicloud.local   /etc/fail2ban/jail.d/nexicloud.local
pct push 120 corporate/fail2ban/haproxy-flood.conf /etc/fail2ban/filter.d/haproxy-flood.conf
pct exec 120 -- systemctl restart fail2ban
```
La page de chaque serveur web est déployée par Ansible (`ansible/corporate.yml`).
Vérifier : `for i in 1 2 3; do curl -s http://192.168.1.20/ | grep -o 'web-corp[0-9]'; done` fait défiler les trois serveurs, et le site reste en ligne après `pct stop 121`.
Montée en charge : `corporate/scripts/scale-out.sh preparer | ajouter | retirer | etat`.

### 4. Boutique : MariaDB master/slave (CT 131, 132) puis LEMP (CT 130)

```bash
pct push 131 boutique/mariadb/master/99-replication.cnf /etc/mysql/mariadb.conf.d/99-replication.cnf
pct push 132 boutique/mariadb/slave/99-replication.cnf  /etc/mysql/mariadb.conf.d/99-replication.cnf
pct exec 131 -- systemctl restart mariadb; pct exec 132 -- systemctl restart mariadb
```
Créer le compte de réplication et brancher le slave, avec le mot de passe lu dans `.env` (jamais écrit dans le dépôt) : voir [`boutique/README.md`](boutique/README.md).

Puis installer WordPress + WooCommerce en HTTPS : `boutique/scripts/bloc-D-boutique.sh`. Ajouter une boutique client : `boutique/scripts/client.sh` (`nouveau-client`, `lister-clients`, `supprimer-client`).
Vérifier : une écriture sur le master apparaît sur le slave ; `pct exec 132 -- mariadb -e 'show slave status\G' | grep Running` → deux `Yes`.

### 5. Supervision (CT 140)

```bash
pct exec 140 -- apt-get install -y --no-install-recommends prometheus
pct push 140 supervision/prometheus.yml /etc/prometheus/prometheus.yml
pct exec 140 -- promtool check config /etc/prometheus/prometheus.yml && pct exec 140 -- systemctl restart prometheus
```
Sur chaque CT supervisé : `prometheus-node-exporter`. Vérifier : `http://192.168.1.40:9090/targets`, toutes les cibles `up`.

### 6. Ansible (CT 141)

```bash
pct push 141 ansible/inventaire.ini /root/inventaire.ini
for f in ansible/*.yml; do pct push 141 $f /root/$(basename $f); done
pct exec 141 -- mkdir -p /root/templates
for f in ansible/templates/*; do pct push 141 $f /root/templates/$(basename $f); done
pct exec 141 -- sh -c "cd /root && LC_ALL=C.UTF-8 ansible-playbook -i inventaire.ini pare-feu-ct.yml --limit '!web-corp4.nexicloud.sio'"
```
web-corp4 est arrêté (réserve) : l'exclure avec `--limit`, ou le démarrer d'abord.

### 7. Sauvegardes

- CT entiers : copier le bloc de `sauvegardes/jobs.cfg` dans `/etc/pve/jobs.cfg` (vzdump chaque nuit à 03:00, 2 copies conservées).
- Base SQL : `pct push 131 sauvegardes/backup-mysql.sh /usr/local/sbin/backup-mysql.sh --perms 755` et `pct push 131 sauvegardes/cron-backup-mysql /etc/cron.d/backup-mysql`.
- Démo de restauration sans toucher la base en service : `sauvegardes/demo-restauration-sql.sh`.

### 8. Vérification globale

`scripts/verif-apres-redemarrage.sh` : contrôle tous les services après un redémarrage du nœud.

## Secrets

- Aucun mot de passe en clair dans ce dépôt. Le fichier `.env` (modèle : `.env.example`) est exclu par `.gitignore`.
- Les mots de passe applicatifs sont générés (`openssl rand`) ou tapés en mode caché (`read -s`), puis transmis par l'entrée standard (`--prompt`).
- root MariaDB se connecte par socket local, les CT sont administrés par clé SSH.
- La clé présente dans `ansible/durcissement-ssh.yml` est une clé **publique** (non secrète).
