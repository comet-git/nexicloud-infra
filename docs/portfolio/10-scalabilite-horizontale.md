# Scalabilité horizontale : ajouter un serveur web à chaud

*Portfolio BTS SIO SISR : projet Fil Rouge NexiCloud (PoC Proxmox), novembre 2026.*

## Contexte
Le site vitrine de NexiCloud reçoit plus de 600 000 visites par jour, avec des pics. Plutôt qu'un serveur plus gros (scale-up), on ajoute des serveurs identiques derrière le load-balancer (**scale-out**), et on les retire quand le pic est passé (**scale-in**), sans coupure.

## Mise en œuvre
- web-corp4 (CT 123, `192.168.1.23`) cloné depuis le modèle 200, puis configuré par les **mêmes playbooks Ansible** que les autres serveurs web (SSH par clé, page, journaux, pare-feu) et ajouté au DNS et à l'inventaire. Il est donc identique aux trois autres.
- Gardé **arrêté**, sans démarrage automatique ; sa ligne dans HAProxy reste marquée `disabled`.
- Script `scale-out.sh` :
```
./scale-out.sh ajouter   # démarre le CT (≈ 8 s), retire « disabled », rechargement doux d'HAProxy
./scale-out.sh retirer   # remet « disabled » (plus de nouvelles requêtes), puis arrête le CT
./scale-out.sh etat      # serveurs vus par HAProxy (socket d'administration)
```
- `systemctl reload haproxy` lance un nouveau processus et laisse l'ancien finir ses connexions : rien n'est coupé.

## Résultats
- Sous 20 utilisateurs pendant 90 s, ajout puis retrait : **71 853 requêtes, 0 échec**. Répartition 6 407 / 6 407 / 6 406 / 6 406 avec 4 serveurs, puis 5 453 × 3.
- Scénario complet mesuré par Prometheus (ajout, panne d'un autre serveur, retour, retrait) : 177 937 requêtes, 0 échec.

## Erreurs évitées
- Le playbook pare-feu ne connaissait pas web-corp4 : il lui aurait fermé le port 80, et HAProxy ne l'aurait jamais utilisé. Repéré en relisant le script avant de le lancer.
- Le modèle 200 datait d'avant les nettoyages : `apt-get update` et retrait de `man-db` ajoutés à la préparation.
- Une page déployée pendant que web-corp4 est arrêté lui manquerait : le CT est démarré le temps du déploiement.

## Ce que j'en retiens
- La scalabilité horizontale suppose des serveurs **identiques et sans état** : c'est Ansible qui le garantit.
- Évolution : déclencher l'ajout automatiquement à partir d'une métrique (débit ou CPU relevé par Prometheus).
