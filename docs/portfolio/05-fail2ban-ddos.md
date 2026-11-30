# Simuler une attaque DDoS et bannir l'attaquant avec fail2ban

*Portfolio BTS SIO SISR : projet Fil Rouge NexiCloud (PoC Proxmox), novembre 2026.*

## Contexte
Le sujet demande de simuler en direct une attaque contre le site Corporate avec `siege`, et de bloquer les IP attaquantes avec iptables ou fail2ban.

## Principe
fail2ban lit les journaux. Quand une même IP dépasse un seuil, il ajoute une règle iptables qui la rejette pendant un temps donné.

## Mise en œuvre (CT 120 lb-corp)
- Pare-feu iptables « tout bloqué sauf » : port 80 pour tous, SSH et 9100 seulement depuis les machines d'administration.
- fail2ban lit le journal systemd de HAProxy (une ligne par requête).

`/etc/fail2ban/jail.d/nexicloud.local` :
```
[DEFAULT]
ignoreip = 127.0.0.1/8 192.168.1.1 192.168.1.40 192.168.1.41 192.168.56.0/24   # jamais bannis
backend  = systemd
banaction = iptables-multiport
[haproxy-flood]
enabled  = true
port     = http
filter   = haproxy-flood
maxretry = 100        # plus de 100 requêtes…
findtime = 10         # … en 10 secondes
bantime  = 5m         # → 5 minutes de bannissement
```
Filtre `/etc/fail2ban/filter.d/haproxy-flood.conf` :
```
[INCLUDES]
before = common.conf
[Definition]
failregex = ^%(__prefix_line)s<HOST>:\d+ \[[^\]]+\] corp_front
journalmatch = _SYSTEMD_UNIT=haproxy.service
```

## Démonstration
```
pct exec 130 -- siege -c 25 -t 20S http://192.168.1.20/              # l'attaque (CT 130 = attaquant)
pct exec 120 -- fail2ban-client status haproxy-flood                 # 192.168.1.30 bannie
pct exec 120 -- iptables -L f2b-haproxy-flood -n -v                  # paquets rejetés
curl -s -o /dev/null -w '%{http_code}\n' http://192.168.1.20/        # depuis le nœud : 200, le site reste en ligne
pct exec 120 -- fail2ban-client set haproxy-flood unbanip 192.168.1.30
```
Résultat du 27/11 : un visiteur normal (5 requêtes) n'est pas banni ; l'attaquant est banni, 605 paquets rejetés ; le site reste accessible aux autres.

## Difficulté
fail2ban ne détectait rien : il ajoute `machine programme[pid]:` devant chaque ligne du journal systemd, alors que mon filtre attendait l'IP en début de ligne. Solution : `^%(__prefix_line)s` (défini dans `common.conf`), vérifié avec `fail2ban-regex` avant la mise en service.

## Limites
fail2ban protège d'une attaque venant de quelques IP. Une vraie attaque distribuée (des milliers d'IP) se traite en amont : CDN, protection anti-DDoS de l'hébergeur.
