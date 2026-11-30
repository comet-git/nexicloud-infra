#!/bin/bash
# Bloc F : montée en charge mesurée par Prometheus (métriques HAProxy + node_exporter), en deux parties.
#   A. paliers : 10, 50 puis 100 utilisateurs, 60 s chacun (3 serveurs web)
#   B. scénario sous 30 utilisateurs (160 s) : ajout de web-corp4, panne de web-corp2, retour, retrait de web-corp4
# L'attaquant/testeur est le CT 130 : il est mis en liste blanche fail2ban pendant l'essai, puis retiré.
# Résultats : /root/mesures/ (bilans siege, événements horodatés, séries Prometheus en JSON)
M=/root/mesures; mkdir -p $M; cd /root
ERR=0; ok(){ echo "  ✅ $1"; }; ko(){ echo "  ❌ ÉCHEC : $1"; ERR=$((ERR+1)); }
etape(){ echo; echo "▶ [$(date +%T)] $1"; }
ev(){ echo "$(date +%s),$1,$2" >> $M/evenements.csv; echo "  • [$(date +%T)] $2"; }
SIEGE(){ pct exec 130 -- siege -c $1 -t $2 http://192.168.1.20/ 2>&1 | grep -E "Transactions|Availability|Transaction rate|Failed|Response time|Longest" > $M/siege-$3.txt; }
bilan(){ awk -F: '{gsub(/^[ \t]+|[ \t]+$/,"",$2); printf "%s=%s  ", $1, $2}' $M/siege-$1.txt | sed 's/Transaction rate/débit/;s/Transactions/requêtes/;s/Availability/dispo/;s/Failed transactions/échecs/;s/Response time/temps moyen/;s/Longest transaction/max/'; echo; }

: > $M/evenements.csv
pct exec 120 -- fail2ban-client set haproxy-flood addignoreip 192.168.1.30 >/dev/null && ok "CT 130 en liste blanche fail2ban pendant l'essai"
pct status 123 | grep -q stopped || ko "web-corp4 devrait être arrêté au départ"

etape "A. Paliers de charge (3 serveurs web)"
ev debutA "début partie A (repos 30 s)"; sleep 30
for c in 10 50 100; do
  ev palier$c "palier $c utilisateurs (60 s)"; SIEGE $c 60S A$c; echo "    $(bilan A$c)"; sleep 20
done
ev finA "fin partie A"; sleep 15

etape "B. Scénario d'exploitation sous charge (30 utilisateurs, 160 s)"
ev debutB "début partie B : 30 utilisateurs"
SIEGE 30 160S B & S=$!
sleep 30; ev scaleout "scale-out : ajout de web-corp4"; ./scale-out.sh ajouter >/dev/null 2>&1
sleep 30; ev panne "panne : nginx arrêté sur web-corp2"; pct exec 121 -- systemctl stop nginx
sleep 30; ev retour "retour : nginx redémarré sur web-corp2"; pct exec 121 -- systemctl start nginx
sleep 30; ev scalein "scale-in : retrait de web-corp4"; ./scale-out.sh retirer >/dev/null 2>&1
wait $S; ev finB "fin partie B"; echo "    $(bilan B)"
sleep 20

pct exec 120 -- fail2ban-client set haproxy-flood delignoreip 192.168.1.30 >/dev/null && ok "CT 130 retiré de la liste blanche"
pct exec 121 -- systemctl is-active nginx >/dev/null && ok "nginx de web-corp2 actif" || ko "nginx web-corp2"
pct status 123 | grep -q stopped && ok "web-corp4 de nouveau en réserve (arrêté)" || ko "web-corp4 encore démarré"

etape "Export des séries Prometheus (pas de 5 s)"
DEB=$(head -1 $M/evenements.csv | cut -d, -f1); FIN=$(date +%s)
q(){ pct exec 140 -- curl -s -G http://localhost:9090/api/v1/query_range --data-urlencode "query=$2" -d start=$((DEB-30)) -d end=$FIN -d step=5 > $M/serie-$1.json
     grep -q '"status":"success"' $M/serie-$1.json && ok "$1" || ko "série $1"; }
q requetes   'sum(rate(haproxy_frontend_http_requests_total{proxy="corp_front"}[15s]))'
q serveurs   'sum by (server) (rate(haproxy_server_http_responses_total{proxy="corp_back",code="2xx"}[15s]))'
q erreurs    'sum(rate(haproxy_frontend_http_responses_total{proxy="corp_front",code="5xx"}[15s]))'
q actifs     'haproxy_backend_active_servers{proxy="corp_back"}'
q sessions   'haproxy_frontend_current_sessions{proxy="corp_front"}'
q reseau     'sum by (instance) (rate(node_network_transmit_bytes_total{device="eth0",instance=~"192.168.1.(11|21|22):9100"}[15s]))'
q cpu_lb     'sum(rate(node_cpu_seconds_total{instance="192.168.1.20:9100",mode!="idle"}[15s]))'

echo; echo "┌─ RÉSULTAT ─"; echo "│ $ERR problème(s)"
for f in A10 A50 A100 B; do echo "│ $f : $(bilan $f)"; done
echo "│ fichiers : $M"; echo "└─ [$(date +%T)] fin"
