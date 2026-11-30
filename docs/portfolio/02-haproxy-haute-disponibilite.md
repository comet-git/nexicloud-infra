# Répartition de charge et haute disponibilité avec HAProxy

*Portfolio BTS SIO SISR : projet Fil Rouge NexiCloud (PoC Proxmox), novembre 2026.*

## Contexte
Le site Corporate de NexiCloud reçoit plus de 600 000 visites par jour et tombe souvent. Le sujet demande « 3 CT derrière un load-balancer » : si un serveur web tombe, le site doit rester en ligne.

## Architecture
```
visiteurs ──► CT 120 lb-corp (HAProxy, .20) ──┬─► CT 102 web-corp1 (.11)
                                              ├─► CT 121 web-corp2 (.21)
                                              └─► CT 122 web-corp3 (.22)
```
Les trois serveurs web (nginx) ont été clonés depuis un modèle Debian, et leur page est déployée par Ansible.

## Configuration (extrait de `/etc/haproxy/haproxy.cfg`)
```
defaults
    option redispatch          # en cas d'échec, renvoyer la requête vers un autre serveur
    retries 3
frontend corp_front
    bind *:80
    default_backend corp_back
backend corp_back
    balance roundrobin         # chacun son tour
    option httpchk GET /       # vérifie que chaque serveur répond vraiment
    server web-corp1 192.168.1.11:80 check inter 1s fall 2 rise 2
    server web-corp2 192.168.1.21:80 check inter 1s fall 2 rise 2
    server web-corp3 192.168.1.22:80 check inter 1s fall 2 rise 2
```
`check inter 1s fall 2 rise 2` : un contrôle par seconde ; 2 échecs pour retirer un serveur, 2 succès pour le remettre.

## Tests
1. **Répartition** : 6 requêtes successives font défiler web-corp1, 2 et 3.
2. **Panne sous charge** : `siege` simule 25 utilisateurs pendant 30 s ; au bout de 10 s, j'arrête nginx sur web-corp2.

| Configuration | Détection de la panne | Requêtes en échec |
|---|---|---|
| d'origine (contrôle toutes les 2 s, 3 échecs) | 7 s | 50 sur 15 170 (0,33 %) |
| `retries 3`, `option redispatch`, `inter 1s fall 2 rise 2` | 3,4 s | **0 sur 20 200** |

3. **Montée en charge** : environ 700 à 1 000 requêtes par seconde via HAProxy, de 10 à 100 utilisateurs simultanés, 100 % de disponibilité.

## Limites (honnêtes)
- Les mesures sont faites depuis la même machine que les serveurs (un seul portable) : elles prouvent la disponibilité, pas la capacité réelle.
- HAProxy est unique : c'est un point de défaillance. En production : deux HAProxy et une IP virtuelle (keepalived).

## Ce que j'en retiens
Le load-balancer seul ne suffit pas : sans `option redispatch`, les requêtes en cours vers le serveur en panne échouent pendant les secondes de détection. Mesurer avant et après chaque réglage.
