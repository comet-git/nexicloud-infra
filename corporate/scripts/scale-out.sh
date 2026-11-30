#!/bin/bash
# Démonstration de scalabilité horizontale (scale-out / scale-in) du site Corporate.
# Un 4e serveur web, web-corp4 (CT 123, 192.168.1.23), est préparé une fois puis gardé en réserve (arrêté).
#   ./scale-out.sh preparer   : crée et configure le CT 123 (une seule fois, quelques minutes : disque lent)
#   ./scale-out.sh ajouter    : démarre le CT 123 et l'ajoute au load-balancer   (scale-out, ~20 s)
#   ./scale-out.sh retirer    : le retire du load-balancer et l'arrête            (scale-in)
#   ./scale-out.sh etat       : serveurs vus par HAProxy
# HAProxy est rechargé en douceur (reload) : les connexions en cours ne sont pas coupées.
ID=123; NOM=web-corp4; IP=192.168.1.23
ok(){ echo "  ✅ $1"; }; ko(){ echo "  ❌ ÉCHEC : $1"; exit 1; }

etat(){
  echo "▶ Serveurs du backend corp_back (vu par HAProxy)"
  pct exec 120 -- python3 -c "import socket;s=socket.socket(socket.AF_UNIX);s.connect('/run/haproxy/admin.sock');s.sendall(b'show servers state corp_back\\n');print(s.makefile().read())" \
    | awk 'NR>2 && NF>7{st=($6==2?"en service":($6==0?"arrêté ou en panne":"en démarrage")); adm=($7!=0?" (désactivé)":""); print "   "$4" "$5" : "st adm}'
}

case "$1" in
preparer)
  echo "▶ [$(date +%T)] Préparation de $NOM (CT $ID)"
  pct status $ID >/dev/null 2>&1 && ko "le CT $ID existe déjà"
  pct clone 200 $ID --hostname $NOM --full >/dev/null 2>&1 && ok "clone complet du modèle 200" || ko "clone"
  pct set $ID -net0 name=eth0,bridge=vmbr1,gw=192.168.1.1,ip=$IP/24,type=veth -onboot 0 -memory 256 \
    -description "Serveur web de réserve pour la démo de scalabilité (scale-out.sh)" && ok "IP $IP, 256 Mo, pas de démarrage automatique"
  pct start $ID && sleep 5 && ok "démarré"
  pct exec $ID -- sh -c 'dpkg --clear-avail; echo force-unsafe-io > /etc/dpkg/dpkg.cfg.d/force-unsafe-io; DEBIAN_FRONTEND=noninteractive apt-get purge -y -q man-db >/dev/null 2>&1; apt-get update -q >/dev/null' && ok "dpkg allégé, man-db retiré, listes apt à jour (comme les autres CT)"
  pct exec $ID -- env DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends nginx prometheus-node-exporter >/tmp/scale-out-apt.log 2>&1 \
    && ok "nginx et node_exporter installés" || ko "apt (voir /tmp/scale-out-apt.log)"
  pct exec 102 -- cat /root/.ssh/authorized_keys | pct exec $ID -- sh -c 'mkdir -p /root/.ssh && chmod 700 /root/.ssh && cat > /root/.ssh/authorized_keys && chmod 600 /root/.ssh/authorized_keys' && ok "clés d'ansible et du nœud déposées"
  pct exec 103 -- sh -c "grep -q '$NOM' /etc/unbound/unbound.conf.d/nexicloud.conf || sed -i '/web-corp3.nexicloud.sio/a\    local-data: \"$NOM.nexicloud.sio. IN A $IP\"' /etc/unbound/unbound.conf.d/nexicloud.conf; unbound-checkconf >/dev/null && systemctl reload unbound" \
    && ok "DNS : $NOM.nexicloud.sio → $(pct exec 103 -- dig +short @127.0.0.1 $NOM.nexicloud.sio)"
  pct exec 141 -- sh -c "grep -q '$NOM' /root/inventaire.ini || sed -i '/^web-corp3.nexicloud.sio/a $NOM.nexicloud.sio' /root/inventaire.ini" && ok "ajouté au groupe corporate de l'inventaire Ansible"
  for pb in durcissement-ssh.yml corporate.yml journald.yml pare-feu-ct.yml; do
    pct exec 141 -- sh -c "cd /root && LC_ALL=C.UTF-8 ansible-playbook -i inventaire.ini $pb --limit $NOM.nexicloud.sio" >/tmp/scale-out-$pb.log 2>&1 \
      && ok "playbook $pb" || ko "playbook $pb (voir /tmp/scale-out-$pb.log)"
  done
  curl -s http://$IP/ | grep -q "$NOM" && ok "page servie : $(curl -s http://$IP/)" || ko "page web"
  pct exec 120 -- sh -c "grep -q 'server $NOM ' /etc/haproxy/haproxy.cfg || sed -i '/server web-corp3 /a\\    server $NOM $IP:80 check inter 1s fall 2 rise 2 disabled' /etc/haproxy/haproxy.cfg; haproxy -c -f /etc/haproxy/haproxy.cfg >/dev/null && systemctl reload haproxy" \
    && ok "ligne ajoutée dans HAProxy, désactivée (réserve)" || ko "HAProxy"
  pct shutdown $ID && ok "CT $ID arrêté : en réserve"
  ;;
ajouter)
  echo "▶ [$(date +%T)] Scale-out : ajout de $NOM"
  pct start $ID 2>/dev/null; for i in $(seq 30); do curl -s -m 1 -o /dev/null http://$IP/ && break; sleep 1; done
  curl -s -m 2 -o /dev/null http://$IP/ && ok "$NOM démarré et répond ($(($i))s)" || ko "$NOM ne répond pas"
  pct exec 120 -- sh -c "sed -i 's/^\(\s*server $NOM .*\) disabled$/\1/' /etc/haproxy/haproxy.cfg && haproxy -c -f /etc/haproxy/haproxy.cfg >/dev/null && systemctl reload haproxy" \
    && ok "activé dans HAProxy (rechargement en douceur)"
  sleep 3; etat ;;
retirer)
  echo "▶ [$(date +%T)] Scale-in : retrait de $NOM"
  pct exec 120 -- sh -c "sed -i 's/^\(\s*server $NOM .*[0-9]\)$/\1 disabled/' /etc/haproxy/haproxy.cfg && haproxy -c -f /etc/haproxy/haproxy.cfg >/dev/null && systemctl reload haproxy" \
    && ok "désactivé dans HAProxy (plus aucune nouvelle requête)"
  sleep 2; pct shutdown $ID && ok "CT $ID arrêté"
  etat ;;
etat) etat ;;
*) sed -n '2,8p' "$0" | sed 's/^# //' ;;
esac
