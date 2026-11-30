# Un DNS interne avec Unbound

*Portfolio BTS SIO SISR : projet Fil Rouge NexiCloud (PoC Proxmox), novembre 2026.*

## Contexte
Dans le PoC NexiCloud, une dizaine de conteneurs LXC doivent se trouver par leur nom (`www.nexicloud.sio`, `db-master.nexicloud.sio`…) et non par leur adresse IP. Le sujet le résume : « sans DNS, on va pleurer ». J'ai choisi **Unbound**, un serveur DNS récursif léger, qui sait aussi servir une zone locale.

## Mise en œuvre
- CT 103 (Debian 13, 256 Mo de RAM), adresse `192.168.1.12`.
- Configuration découpée dans `/etc/unbound/unbound.conf.d/` :
  - `local.conf` : écoute sur `192.168.1.12` et `127.0.0.1`, requêtes acceptées seulement depuis le réseau des CT (`access-control: 192.168.1.0/24 allow`, tout le reste `refuse`), version et identité cachées, durcissements (`qname-minimisation`, `harden-glue`, `harden-dnssec-stripped`).
  - `nexicloud.conf` : zone `nexicloud.sio` de type `static`, un enregistrement A par CT. `www` pointe sur le load-balancer (`.20`), `boutique` sur le serveur de la boutique (`.30`).
  - `freebind.conf` : `ip-freebind: yes`.
- Les autres CT utilisent `nameserver 192.168.1.12`.

```
local-zone: "nexicloud.sio." static
local-data: "www.nexicloud.sio. IN A 192.168.1.20"
local-data: "boutique.nexicloud.sio. IN A 192.168.1.30"
```

## Tests
```
dig @192.168.1.12 www.nexicloud.sio +short      # 192.168.1.20
dig @192.168.1.12 debian.org +short             # résolution récursive vers Internet
unbound-checkconf                               # syntaxe valide
```

## Difficultés rencontrées
| Problème | Cause trouvée dans les journaux | Solution |
|---|---|---|
| Unbound ne démarrait pas | même `interface` déclarée dans trois fichiers, mauvaise IP (`.10`), ancre DNSSEC en double, `root.hints` remplacé par une page HTML | un seul fichier actif par rôle, ancre et `root-hints` en double commentés |
| Unbound hors service après un redémarrage du CT | il s'attache à `192.168.1.12` avant que le réseau du CT soit prêt | `ip-freebind: yes` (redémarrage du CT testé) |
| Deux serveurs DNS sur le même CT | un conteneur Docker oublié d'un ancien TP | Docker supprimé : RAM utilisée passée de 104 à 29 Mo |

## Ce que j'en retiens
Lire le journal (`journalctl -u unbound`) avant de corriger : les trois premières causes n'étaient visibles qu'ainsi. Et un fichier de configuration par rôle, sans doublons.
