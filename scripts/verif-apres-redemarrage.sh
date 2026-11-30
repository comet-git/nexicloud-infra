#!/bin/bash
# Vérification après un redémarrage complet du nœud PMX1 (lecture seule, ne modifie rien).
# Usage : /root/verif-apres-redemarrage.sh   (attendre ~3 min après le démarrage)
ok(){ echo "  ✅ $1"; }
ko(){ echo "  ❌ ÉCHEC $1"; ECHECS=$((ECHECS+1)); }
ECHECS=0
CTS="102 103 120 121 122 130 131 132 140 141"
echo "▶ [$(date +%T)] Vérification après redémarrage (nœud allumé depuis $(uptime -p))"

# 1. Les 10 CT du projet ont démarré seuls (onboot: 1)
for c in $CTS; do pct status $c | grep -q running && ok "CT $c démarré" || ko "CT $c pas démarré"; done
for c in 100 123 200; do pct status $c | grep -q stopped && ok "CT $c reste arrêté (normal)" || ko "CT $c démarré alors qu'il devrait être arrêté"; done

# 2. Aucun service en échec (nœud + CT)
f=$(systemctl --failed --no-legend --plain | wc -l); [ $f = 0 ] && ok "nœud : aucun service en échec" || ko "nœud : $f service(s) en échec"
for c in $CTS; do f=$(pct exec $c -- systemctl --failed --no-legend --plain | wc -l); [ $f = 0 ] || ko "CT $c : $f service(s) en échec"; done
ok "contrôle des services dans les CT terminé"

# 3. Pare-feu Proxmox et redirection de ports (DNAT)
pve-firewall status | grep -q "enabled/running" && ok "pve-firewall actif" || ko "pve-firewall inactif"
n=$(iptables -t nat -S PREROUTING | grep -c "DNAT.*192.168.1.\(20:80\|30:443\)"); [ $n = 2 ] && ok "DNAT :80 → HAProxy et :443 → boutique présents" || ko "DNAT : $n règle(s) sur 2"

# 4. DNS
[ "$(dig +short @192.168.1.12 boutique.nexicloud.sio)" = 192.168.1.30 ] && ok "DNS interne (boutique.nexicloud.sio)" || ko "DNS interne"
[ -n "$(dig +short @192.168.1.12 debian.org)" ] && ok "DNS Internet (debian.org)" || ko "DNS Internet"

# 5. Site corporate : rotation sur les 3 serveurs, page /doc/
r=$(for i in $(seq 6); do curl -s -m5 http://192.168.1.20/ | grep -o -i 'web-corp[0-9]' | head -1; done | sort -u | wc -l)
[ $r = 3 ] && ok "HAProxy : rotation sur 3 serveurs" || ko "HAProxy : $r serveur(s) vu(s) sur 3"
[ "$(curl -s -m5 -o /dev/null -w %{http_code} http://192.168.1.20/doc/)" = 200 ] && ok "page /doc/ : 200" || ko "page /doc/"

# 6. Boutique HTTPS
c=$(curl -sk -m10 -o /dev/null -w %{http_code} --resolve boutique.nexicloud.sio:443:192.168.1.30 https://boutique.nexicloud.sio/)
[ "$c" = 200 ] && ok "boutique HTTPS : 200" || ko "boutique HTTPS : $c"

# 7. Réplication MariaDB
s=$(pct exec 132 -- mariadb -e "SHOW SLAVE STATUS\G")
echo "$s" | grep -q "Slave_IO_Running: Yes" && echo "$s" | grep -q "Slave_SQL_Running: Yes" && ok "réplication : IO et SQL en marche ($(echo "$s" | awk '/Seconds_Behind/{print $2}') s de retard)" || ko "réplication : $(echo "$s" | grep -E 'Last_(IO_|SQL_)?Error:' | xargs)"

# 8. Supervision
u=$(pct exec 140 -- curl -s http://127.0.0.1:9090/api/v1/targets | grep -o '"health":"up"' | wc -l)
[ $u = 10 ] && ok "Prometheus : 10 cibles up sur 10" || ko "Prometheus : $u cibles up sur 10 (attendre 1 min et relancer)"

# 9. fail2ban
pct exec 120 -- fail2ban-client status | grep -q "haproxy-flood, sshd" && ok "fail2ban : haproxy-flood et sshd actifs" || ko "fail2ban"

echo "┌─ RÉSULTAT"
[ $ECHECS = 0 ] && echo "│  ✅ tout est revenu seul après le redémarrage" || echo "│  ❌ $ECHECS échec(s) : voir les lignes ❌ ci-dessus"
echo "└─ [$(date +%T)]"
