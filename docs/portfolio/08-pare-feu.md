# Pare-feu en profondeur : nœud Proxmox, conteneurs et redirection de ports

*Portfolio BTS SIO SISR : projet Fil Rouge NexiCloud (PoC Proxmox), novembre 2026.*

## Contexte
L'audit d'intrusion du PoC a montré que tous les services étaient joignables depuis tous les conteneurs : un seul CT compromis pouvait attaquer les bases de données, ou même l'hyperviseur. Principe appliqué : **tout est bloqué, sauf ce qui est explicitement autorisé**, et à plusieurs niveaux.

## Niveau 1 : le nœud Proxmox
- Pare-feu intégré à Proxmox (`pve-firewall`, visible dans l'interface web).
- `cluster.fw` : activé, politique d'entrée `ACCEPT`, pour ne jamais risquer de perdre l'accès à l'interface web.
- `host.fw` du nœud : tout ce qui arrive par `vmbr1` (les CT) est rejeté, sauf le ping.
- Résultat : depuis un CT, les ports 22, 111, 3128 et 8006 du nœud sont `filtered`.

## Niveau 2 : chaque conteneur (Ansible)
- Playbook `pare-feu-ct.yml` : un seul modèle Jinja2 de règles, et une liste d'ouvertures par hôte. Les règles sont validées par `iptables-restore --test` avant d'être posées, et rechargées au démarrage par `iptables-persistent`.
- Base commune : SSH depuis le nœud, ansible et le réseau d'administration ; port 9100 depuis la supervision ; ping limité à 5 par seconde.
- Ouvertures propres à chaque rôle : 80 des serveurs web pour le load-balancer seulement, 3306 du master pour la boutique et le slave seulement, 53 du DNS pour le réseau, etc.
- Déploiement un CT à la fois (`serial: 1`), d'abord sur un seul CT de test. 2e passage : `changed=0`. Le redémarrage du nœud en plein déploiement a prouvé la persistance : les CT déjà faits ont rechargé leurs règles seuls.

## Niveau 3 : fail2ban sur le load-balancer
Bannissement automatique d'une IP qui envoie plus de 100 requêtes en 10 s (voir l'article fail2ban).

## Redirection de ports (DNAT)
- Sur le nœud : `192.168.56.10:80` → HAProxy et `:443` → boutique (règles `post-up` dans `/etc/network/interfaces`).
- HAProxy renvoie `http://boutique...` vers HTTPS.
- Test depuis un client simulé sur le réseau d'administration (espace réseau Linux temporaire) : site, boutique et interface web OK, MariaDB non exposée, et HAProxy voit la vraie IP du visiteur.

## Incident et diagnostic
Juste après l'activation du pare-feu du nœud, le DNS (CT 103) n'atteignait plus Internet. J'ai désactivé le pare-feu (retour arrière), mais la panne continuait : la cause était ailleurs. `conntrack` montrait des connexions du 103 sortant **sans traduction d'adresse** (`[UNREPLIED]`). La carte du 103 avait l'option `firewall=1` : son trafic traversait un pont filtré, avant le NAT. L'option, inutile ici, a été retirée. Panne d'environ 5 minutes, tous les services revérifiés ensuite.

## Ce que j'en retiens
- Toujours tester ce qui doit passer **et** ce qui doit être bloqué.
- Prévoir le retour arrière avant d'appliquer (ici : `enable: 0`).
- Un retour arrière qui ne règle rien est une information : la cause est ailleurs, il faut la chercher dans les faits (ici `conntrack`).
