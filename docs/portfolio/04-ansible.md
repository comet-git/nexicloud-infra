# Gestion des configurations avec Ansible

*Portfolio BTS SIO SISR : projet Fil Rouge NexiCloud (PoC Proxmox), novembre 2026.*

## Contexte
Chez NexiCloud, chaque serveur est configuré à la main : aucune trace, aucune cohérence. Ansible permet de décrire la configuration voulue dans des fichiers texte (des **playbooks**) et de l'appliquer à tout le parc, par SSH, sans agent sur les serveurs.

## Mise en œuvre
- CT 141 `ansible` (`.41`), clé SSH ed25519 déposée sur les CT gérés (9, plus web-corp4 en réserve).
- Inventaire `/root/inventaire.ini` par groupes : `corporate` (4 web, dont web-corp4 en réserve), `boutique` (web + 2 bases), `infra` (LB, DNS, supervision).
- Locale : `LC_ALL=C.UTF-8` (sinon erreur « unsupported locale »).

## Playbooks écrits
| Playbook | Rôle | Particularité |
|---|---|---|
| `corporate.yml` | page d'accueil et page de documentation des serveurs web (web-corp4 compris) | 1er lancement `changed=1`, 2e `changed=0` : **idempotent** ; module `template` (le pied de page indique le serveur) |
| `durcissement-ssh.yml` | SSH root par clé uniquement sur tous les CT | `serial: 1` (un CT à la fois), `sshd -t` avant de redémarrer SSH |
| `maj-securite.yml` | mises à jour de sécurité de tous les CT | un CT à la fois (disque lent), contrôle de `dpkg` et des services en échec après coup |
| `pare-feu-ct.yml` | pare-feu iptables propre à chaque CT | un seul modèle Jinja2, règles par hôte, `iptables-restore --test` avant de poser les règles |
| `journald.yml` | conservation des journaux limitée (6 mois, 200 Mo) | exigence RGPD (limitation de la conservation) |

## Méthode sûre (exemple du durcissement SSH)
```
ansible-playbook -i inventaire.ini durcissement-ssh.yml --limit web-corp1.nexicloud.sio --check --diff   # à blanc
ansible-playbook -i inventaire.ini durcissement-ssh.yml --limit web-corp1.nexicloud.sio                  # un seul CT
ansible-playbook -i inventaire.ini durcissement-ssh.yml                                                  # tout le parc
```
Puis vérification : connexion par mot de passe refusée (`Permission denied (publickey)`), par clé acceptée, `ansible all -m ping` OK.

## Ce que j'en retiens
- **Idempotence** : relancer un playbook ne casse rien et ne change que ce qui doit changer.
- Toujours tester sur un seul hôte, à blanc puis pour de vrai, avant tout le parc.
- Garder un accès de secours qui ne dépend pas de ce qu'on modifie (ici `pct enter` depuis le nœud Proxmox).
